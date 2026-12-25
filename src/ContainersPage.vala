/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

public enum Containers.StateFilter {
    ALL,
    RUNNING,
    STOPPED
}

public class Containers.ContainersPage : Containers.ListPage {
    public signal void open (Podman.Container container, string tab);

    public StateFilter state_filter { get; set; default = StateFilter.ALL; }

    private HashTable<string, bool> collapsed = new HashTable<string, bool> (str_hash, str_equal);
    private HashTable<string, Gtk.Label> cpu_labels = new HashTable<string, Gtk.Label> (str_hash, str_equal);
    private Gtk.SizeGroup image_group = new Gtk.SizeGroup (HORIZONTAL);
    private Gtk.SizeGroup ports_group = new Gtk.SizeGroup (HORIZONTAL);
    private Gtk.SizeGroup cpu_group = new Gtk.SizeGroup (HORIZONTAL);

    public ContainersPage (Containers.Store store) {
        Object (store: store);
    }

    construct {
        var run = placeholder.append_button (new ThemedIcon ("system-run"), _("Run Image…"),
                                             _("Start a container from an image."));
        run.clicked.connect (() => activate_action ("win.run-image", null));
        list.row_activated.connect ((row) => {
            var container_row = row as ContainerRow;
            if (container_row != null) {
                open (container_row.container, "logs");
            } else if (row is GroupRow) {
                ((GroupRow) row).activated_group ();
            }
        });
        store.changed_samples.connect (update_samples);
        notify["state-filter"].connect (() => refresh ());
    }

    private bool wanted (Podman.Container container) {
        if (container.is_infra) {
            return false;
        }
        if (state_filter == StateFilter.RUNNING && !container.running) {
            return false;
        }
        if (state_filter == StateFilter.STOPPED && container.running) {
            return false;
        }
        return matches (container.name + " " + container.image + " " + container.pod_name + " " +
                        (container.compose_project ?? ""));
    }

    /* The key and title of the group a container belongs to, or null */
    private static string? group_of (Podman.Container container) {
        if (container.pod_name != "") {
            return "pod:" + container.pod_name;
        }
        if (container.is_aspire) {
            return "aspire:" + container.aspire_app;
        }
        var project = container.compose_project;
        return project != null && project != "" ? "compose:" + project : null;
    }

    public override void refresh () {
        clear ();
        cpu_labels.remove_all ();
        var singles = new GenericArray<Podman.Container> ();
        var groups = new HashTable<string, GenericArray<Podman.Container>> (str_hash, str_equal);
        var order = new GenericArray<string> ();
        var shown = 0;
        foreach (var container in store.containers) {
            if (!wanted (container)) {
                continue;
            }
            shown++;
            var key = group_of (container);
            if (key == null) {
                singles.add (container);
            } else {
                if (!groups.contains (key)) {
                    groups[key] = new GenericArray<Podman.Container> ();
                    order.add (key);
                }
                groups[key].add (container);
            }
        }
        order.sort ((a, b) => strcmp (a, b));
        singles.sort ((a, b) => strcmp (a.name, b.name));

        foreach (var key in order) {
            var members = groups[key];
            members.sort ((a, b) => strcmp (a.name, b.name));
            list.append (make_group (key, members));
            if (!collapsed.contains (key) || !collapsed[key]) {
                foreach (var member in members) {
                    list.append (make_row (member, true));
                }
            }
        }
        foreach (var container in singles) {
            list.append (make_row (container, false));
        }

        if (store.containers.length == 0) {
            show_empty (_("No Containers"), _("Run an image to start your first container."), "system-run");
        } else {
            show_empty (_("No Containers Found"), _("Try another name, or change the filter."), "edit-find");
        }
        placeholder_button_visible (store.containers.length == 0);
        done (shown > 0);
        update_samples ();
    }

    private void placeholder_button_visible (bool visible) {
        // Granite.Placeholder keeps its buttons in a box after the description
        var child = placeholder.get_first_child ();
        while (child != null) {
            if (child is Gtk.Button) {
                child.visible = visible;
            }
            child = child.get_next_sibling ();
        }
    }

    private void update_samples () {
        cpu_labels.foreach ((id, label) => {
            var sample = store.samples.lookup (id);
            label.label = sample != null ? "%.1f%%".printf (sample.cpu_percent) : "—";
        });
    }

    /* ---- Rows ---- */

    /* The run of an app host whose containers were started last; older stopped ones are what it left behind */
    private static string latest_run (GenericArray<Podman.Container> members) {
        Podman.Container? newest = null;
        foreach (var member in members) {
            if (member.aspire_run != "" && (newest == null || member.created > newest.created)) {
                newest = member;
            }
        }
        return newest != null ? newest.aspire_run : "";
    }

    private static bool is_leftover (Podman.Container container, string latest) {
        return container.is_aspire && !container.aspire_persistent && !container.running
               && container.aspire_run != latest;
    }

    private Row make_group (string key, GenericArray<Podman.Container> members) {
        var is_pod = key.has_prefix ("pod:");
        var is_aspire = key.has_prefix ("aspire:");
        Gtk.Widget? group_more = null;
        var name = key.substring (key.index_of_char (':') + 1);
        if (is_aspire && name == "") {
            name = _("Aspire");
        }
        var latest = is_aspire ? latest_run (members) : "";
        var leftovers = new GenericArray<Podman.Container> ();
        foreach (var member in members) {
            if (is_leftover (member, latest)) {
                leftovers.add (member);
            }
        }
        var running = 0;
        foreach (var member in members) {
            if (member.running) {
                running++;
            }
        }
        var folded = collapsed.contains (key) && collapsed[key];
        var chevron = new Gtk.Image.from_icon_name (folded ? "pan-end-symbolic" : "pan-down-symbolic");
        var summary = ngettext ("%d container · %d running", "%d containers · %d running",
                                members.length).printf (members.length, running);
        if (is_aspire) {
            summary = _("Aspire app · ") + summary;
            if (leftovers.length > 0) {
                summary += " · " + ngettext ("%d left over from an earlier run", "%d left over from earlier runs",
                                             leftovers.length).printf (leftovers.length);
            }
        }
        var row = new GroupRow (name, summary, chevron, key);
        row.title_label.add_css_class ("heading");
        row.activatable = true;

        if (running < members.length) {
            var start = Util.icon_button ("media-playback-start-symbolic",
                                          is_pod ? _("Start Pod") : _("Start All"));
            start.clicked.connect (() => group_action (key, members, "start"));
            row.actions.append (start);
        }
        if (running > 0) {
            var stop = Util.icon_button ("media-playback-stop-symbolic", is_pod ? _("Stop Pod") : _("Stop All"));
            stop.clicked.connect (() => group_action (key, members, "stop"));
            row.actions.append (stop);
        }
        if (is_aspire) {
            var dashboard = Util.icon_button ("web-browser-symbolic", _("Open Dashboard"));
            dashboard.clicked.connect (() => open_dashboard (name, false));
            row.actions.prepend (dashboard);
            var more = new Gtk.MenuButton () {
                icon_name = "view-more-symbolic", has_frame = false, valign = CENTER, tooltip_text = _("More")
            };
            more.update_property (Gtk.AccessibleProperty.LABEL, _("More"), -1);
            var menu = new GLib.Menu ();
            menu.append (_("Set Dashboard Address…"), "group.dashboard");
            if (leftovers.length > 0) {
                menu.append (_("Remove Leftovers…"), "group.leftovers");
            }
            more.menu_model = menu;
            var actions = new SimpleActionGroup ();
            var set_address = new SimpleAction ("dashboard", null);
            set_address.activate.connect (() => open_dashboard (name, true));
            actions.add_action (set_address);
            var clean = new SimpleAction ("leftovers", null);
            clean.activate.connect (() => {
                Util.confirm (window (), ngettext ("Remove %d leftover container?", "Remove %d leftover containers?",
                                                   leftovers.length).printf (leftovers.length),
                              _("These stopped containers belong to earlier runs of “%s”. Containers it keeps on purpose, and volumes, stay.").printf (name),
                              _("Remove"), () => {
                    group_action (key, leftovers, "remove-members");
                });
            });
            actions.add_action (clean);
            row.insert_action_group ("group", actions);
            group_more = more;
        }
        var restart = Util.icon_button ("view-refresh-symbolic", is_pod ? _("Restart Pod") : _("Restart All"));
        restart.clicked.connect (() => group_action (key, members, "restart"));
        row.actions.append (restart);
        var remove = Util.icon_button ("edit-delete-symbolic", is_pod ? _("Remove Pod…") : _("Remove All…"));
        remove.clicked.connect (() => {
            Util.confirm (window (),
                          is_pod ? _("Remove pod “%s”?").printf (name) : _("Remove all containers of “%s”?").printf (name),
                          _("Containers are stopped and deleted. Images and volumes stay."), _("Remove"), () => {
                group_action (key, members, "remove");
            });
        });
        row.actions.append (remove);
        if (group_more != null) {
            row.actions.append (group_more);
        }

        row.activated_group.connect (() => {
            collapsed[key] = !folded;
            refresh ();
        });
        if (!is_pod) {
            row.subtitle_label.tooltip_text = _("Created by Compose. Run “podman compose up” in a terminal to change it.");
        }
        return row;
    }

    private void open_dashboard (string app, bool ask) {
        var url = ask ? null : Aspire.lookup (app);
        if (url != null) {
            Util.open_uri (this, url);
            return;
        }
        var dialog = new DashboardDialog (window (), app);
        dialog.chosen.connect ((address) => Util.open_uri (this, address));
        dialog.present ();
    }

    private void group_action (string key, GenericArray<Podman.Container> members, string action) {
        group_action_async.begin (key, members, action);
    }

    private async void group_action_async (string key, GenericArray<Podman.Container> members, string action) {
        var failure = _("The group could not be changed");
        if (key.has_prefix ("pod:")) {
            yield store.perform (action == "remove" ? "pod-remove" : "pod:" + action, key.substring (4), failure);
            return;
        }
        foreach (var member in members) {
            if (action == "remove" || action == "remove-members") {
                yield store.perform ("container-remove", member.id, failure);
            } else if (action == "start" && !member.running) {
                yield store.perform ("container:start", member.id, failure);
            } else if ((action == "stop" || action == "restart") && member.running) {
                yield store.perform ("container:" + action, member.id, failure);
            } else if (action == "restart") {
                yield store.perform ("container:start", member.id, failure);
            }
        }
    }

    private Row make_row (Podman.Container container, bool indented) {
        var row = new ContainerRow (container);
        if (indented) {
            row.box.margin_start = 36;
        }
        row.column (image_group, Util.short_image (container.image), 170).tooltip_text = container.image;
        row.add_column (ports_group, make_ports (container), 170);
        var cpu = row.column (cpu_group, container.running ? "…" : "—", 56);
        if (container.running) {
            cpu_labels[container.id] = cpu;
        }

        if (container.running) {
            var stop = Util.icon_button ("media-playback-stop-symbolic", _("Stop"));
            stop.clicked.connect (() => act (container, "stop"));
            row.actions.append (stop);
        } else {
            var start = Util.icon_button ("media-playback-start-symbolic", _("Start"));
            start.clicked.connect (() => act (container, "start"));
            row.actions.append (start);
        }
        var restart = Util.icon_button ("view-refresh-symbolic", _("Restart"));
        restart.clicked.connect (() => act (container, container.running ? "restart" : "start"));
        row.actions.append (restart);
        var more = new Gtk.MenuButton () {
            icon_name = "view-more-symbolic", has_frame = false, valign = CENTER, tooltip_text = _("More"),
            menu_model = build_menu (container)
        };
        more.update_property (Gtk.AccessibleProperty.LABEL, _("More"), -1);
        row.actions.append (more);
        var remove = Util.icon_button ("edit-delete-symbolic", _("Remove…"));
        remove.clicked.connect (() => confirm_remove (container));
        row.actions.append (remove);
        row.insert_action_group ("row", row_actions (container));
        return row;
    }

    private Gtk.Widget make_ports (Podman.Container container) {
        var box = new Gtk.Box (HORIZONTAL, 4) { valign = CENTER };
        var shown = 0;
        foreach (var port in container.ports) {
            if (shown == 2) {
                box.append (Util.dim ("+%d".printf (container.ports.length - 2)));
                break;
            }
            shown++;
            if (port.is_web_reachable ()) {
                var link = new Gtk.Button.with_label (port.to_label ()) {
                    has_frame = false, tooltip_text = _("Open http://localhost:%u").printf (port.host_port)
                };
                link.add_css_class ("link");
                var uri = "http://localhost:%u".printf (port.host_port);
                link.clicked.connect (() => Util.open_uri (this, uri));
                box.append (link);
            } else {
                box.append (Util.dim (port.to_label ()));
            }
        }
        if (container.ports.length == 0) {
            box.append (Util.dim ("—"));
        }
        return box;
    }

    private GLib.MenuModel build_menu (Podman.Container container) {
        var menu = new GLib.Menu ();
        var section = new GLib.Menu ();
        if (container.running) {
            section.append (_("Open Shell"), "row.shell");
            section.append (_("Logs"), "row.logs");
            section.append (_("Pause"), "row.pause");
            section.append (_("Kill"), "row.kill");
        } else {
            section.append (_("Logs"), "row.logs");
            // A paused container is not "running", and only resuming it brings it back
            if (container.paused) {
                section.append (_("Resume"), "row.pause");
            }
        }
        menu.append_section (null, section);
        var copy = new GLib.Menu ();
        copy.append (_("Copy ID"), "row.copy-id");
        menu.append_section (null, copy);
        return menu;
    }

    private SimpleActionGroup row_actions (Podman.Container container) {
        var group = new SimpleActionGroup ();
        var shell = new SimpleAction ("shell", null);
        shell.activate.connect (() => open (container, "console"));
        group.add_action (shell);
        var logs = new SimpleAction ("logs", null);
        logs.activate.connect (() => open (container, "logs"));
        group.add_action (logs);
        var pause = new SimpleAction ("pause", null);
        pause.activate.connect (() => act (container, container.paused ? "unpause" : "pause"));
        group.add_action (pause);
        var kill = new SimpleAction ("kill", null);
        kill.activate.connect (() => act (container, "kill"));
        group.add_action (kill);
        var copy = new SimpleAction ("copy-id", null);
        copy.activate.connect (() => get_clipboard ().set_text (container.id));
        group.add_action (copy);
        return group;
    }

    private void confirm_remove (Podman.Container container) {
        Util.confirm (window (), _("Remove “%s”?").printf (container.name),
                      container.running ? _("It is running and will be stopped first. Its own data that is not in a volume is lost.") :
                                          _("Its own data that is not in a volume is lost."),
                      _("Remove"), () => {
            store.perform.begin ("container-remove", container.id,
                                 _("“%s” could not be removed").printf (container.name));
        });
    }

    private void act (Podman.Container container, string action) {
        store.perform.begin ("container:" + action, container.id,
                             _("“%s” could not be changed").printf (container.name));
    }
}

public class Containers.ContainerRow : Containers.Row {
    public Podman.Container container { get; private set; }

    public ContainerRow (Podman.Container container) {
        base (container.name, Containers.Util.status_text (container),
              Containers.Util.dot (Containers.Util.state_class (container)));
        this.container = container;
        tooltip_text = container.short_id;
    }
}

public class Containers.GroupRow : Containers.Row {
    public string key { get; private set; }
    public signal void activated_group ();

    public GroupRow (string title, string subtitle, Gtk.Widget chevron, string key) {
        base (title, subtitle, chevron);
        this.key = key;
    }
}
