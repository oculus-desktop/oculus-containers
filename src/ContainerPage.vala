/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

public class Containers.ContainerPage : Gtk.Box {
    public Containers.Store store { get; construct; }
    public signal void gone ();

    private Podman.Container? container;
    private Gtk.Widget dot_holder;
    private Gtk.Label name_label;
    private Gtk.Label status_label;
    private Gtk.Box actions;
    private Gtk.Stack tabs;
    private LogView logs;
    private Gtk.Box inspect_box;
    private StatsView stats;
    private ConsoleView console;
    private Json.Object? inspected;
    private string current_id = "";
    private bool was_running = false;

    public ContainerPage (Containers.Store store) {
        Object (store: store);
    }

    construct {
        orientation = VERTICAL;
        dot_holder = new Gtk.Box (HORIZONTAL, 0) { valign = CENTER };
        name_label = new Gtk.Label ("") { xalign = 0, ellipsize = END };
        name_label.add_css_class ("title-2");
        status_label = Util.dim ("");
        var text = new Gtk.Box (VERTICAL, 0) { hexpand = true, valign = CENTER };
        text.append (name_label);
        text.append (status_label);
        actions = new Gtk.Box (HORIZONTAL, 0) { valign = CENTER };

        var summary = new Gtk.Box (HORIZONTAL, 12) {
            margin_top = 12, margin_bottom = 6, margin_start = 12, margin_end = 12
        };
        summary.append (dot_holder);
        summary.append (text);
        summary.append (actions);
        append (summary);

        logs = new LogView (store);
        inspect_box = new Gtk.Box (VERTICAL, 12) { margin_top = 12, margin_bottom = 12, margin_start = 12, margin_end = 12 };
        stats = new StatsView (store);
        console = new ConsoleView (store);

        tabs = new Gtk.Stack () { vexpand = true };
        tabs.add_titled (logs, "logs", _("Logs"));
        tabs.add_titled (new Gtk.ScrolledWindow () { child = inspect_box }, "inspect", _("Inspect"));
        tabs.add_titled (stats, "stats", _("Stats"));
        tabs.add_titled (console, "console", _("Console"));
        tabs.notify["visible-child-name"].connect (on_tab);

        var switcher = new Gtk.StackSwitcher () { stack = tabs, halign = CENTER, margin_bottom = 6 };
        append (switcher);
        append (new Gtk.Separator (HORIZONTAL));
        append (tabs);

        store.changed.connect (on_store_changed);
    }

    public void show_container (Podman.Container target, string tab) {
        close ();
        container = target;
        current_id = target.id;
        was_running = target.running;
        inspected = null;
        update_summary ();
        load.begin (target.id, tab);
    }

    private async void load (string id, string tab) {
        try {
            inspected = yield store.client.inspect_container (id);
        } catch (GLib.Error e) {
            store.report (_("The container could not be read"), e);
            return;
        }
        if (id != current_id || container == null) {
            return;
        }
        fill_inspect ();
        tabs.visible_child_name = tab;
        on_tab ();
    }

    private bool has_tty () {
        if (inspected == null) {
            return false;
        }
        var config = Podman.Jx.obj (inspected, "Config");
        return config != null && config.get_boolean_member_with_default ("Tty", false);
    }

    private void on_tab () {
        if (container == null || inspected == null) {
            return;
        }
        switch (tabs.visible_child_name) {
            case "logs":
                stats.stop ();
                logs.show_container (container, has_tty ());
                break;
            case "stats":
                logs.stop ();
                stats.show_container (container);
                break;
            case "console":
                logs.stop ();
                stats.stop ();
                console.show_container (container);
                break;
            default:
                logs.stop ();
                stats.stop ();
                break;
        }
    }

    public void close () {
        logs.stop ();
        stats.stop ();
        console.close ();
        container = null;
        current_id = "";
    }

    private void on_store_changed () {
        if (current_id == "") {
            return;
        }
        var fresh = store.find_container (current_id);
        if (fresh == null) {
            if (store.available) {
                gone ();
            }
            return;
        }
        container = fresh;
        update_summary ();
        if (fresh.running != was_running) {
            was_running = fresh.running;
            on_tab ();
        }
    }

    private void update_summary () {
        var target = container;
        if (target == null) {
            return;
        }
        name_label.label = target.name;
        status_label.label = "%s · %s".printf (Util.status_text (target), Util.short_image (target.image));
        Gtk.Widget? old = dot_holder.get_first_child ();
        if (old != null) {
            ((Gtk.Box) dot_holder).remove (old);
        }
        ((Gtk.Box) dot_holder).append (Util.dot (Util.state_class (target)));

        Gtk.Widget? child;
        while ((child = actions.get_first_child ()) != null) {
            actions.remove (child);
        }
        if (target.running) {
            var stop = Util.icon_button ("media-playback-stop-symbolic", _("Stop"));
            stop.clicked.connect (() => store.perform.begin ("container:stop", target.id, _("The container could not be stopped")));
            actions.append (stop);
        } else {
            var start = Util.icon_button ("media-playback-start-symbolic", _("Start"));
            start.clicked.connect (() => store.perform.begin ("container:start", target.id, _("The container could not be started")));
            actions.append (start);
        }
        var restart = Util.icon_button ("view-refresh-symbolic", _("Restart"));
        restart.clicked.connect (() => store.perform.begin (target.running ? "container:restart" : "container:start", target.id,
                                                            _("The container could not be restarted")));
        actions.append (restart);
        var remove = Util.icon_button ("edit-delete-symbolic", _("Remove…"));
        remove.clicked.connect (() => {
            Util.confirm (get_root () as Gtk.Window, _("Remove “%s”?").printf (target.name),
                          _("Its own data that is not in a volume is lost."), _("Remove"), () => {
                store.perform.begin ("container-remove", target.id, _("The container could not be removed"));
            });
        });
        actions.append (remove);
    }

    /* ---- Inspect ---- */

    private void fill_inspect () {
        Gtk.Widget? child;
        while ((child = inspect_box.get_first_child ()) != null) {
            inspect_box.remove (child);
        }
        var config = Podman.Jx.obj (inspected, "Config");
        var host = Podman.Jx.obj (inspected, "HostConfig");

        var general = section (_("General"));
        field (general, _("ID"), Podman.Jx.str (inspected, "Id"));
        field (general, _("Image"), Podman.Jx.str (inspected, "ImageName"));
        field (general, _("Created"), Podman.Jx.str (inspected, "Created"));
        if (config != null) {
            var command = Podman.Jx.strings (config, "Cmd");
            field (general, _("Command"), string.joinv (" ", command));
            field (general, _("Working folder"), Podman.Jx.str (config, "WorkingDir"));
            field (general, _("User"), Podman.Jx.str (config, "User"));
        }
        var restart = host != null ? Podman.Jx.obj (host, "RestartPolicy") : null;
        if (restart != null) {
            field (general, _("Restarts"), Podman.Jx.str (restart, "Name"));
        }

        var ports = section (_("Ports"));
        foreach (var port in container.ports) {
            field (ports, port.to_label (), "");
        }
        if (container.ports.length == 0) {
            field (ports, _("None published"), "");
        }

        var mounts = Podman.Jx.arr (inspected, "Mounts");
        var mount_section = section (_("Mounts"));
        if (mounts != null && mounts.get_length () > 0) {
            for (uint i = 0; i < mounts.get_length (); i++) {
                var mount = mounts.get_object_element (i);
                field (mount_section, Podman.Jx.str (mount, "Destination"),
                       "%s (%s)".printf (Podman.Jx.str (mount, "Source"), Podman.Jx.str (mount, "Type")));
            }
        } else {
            field (mount_section, _("None"), "");
        }

        var nets = Podman.Jx.obj (Podman.Jx.obj (inspected, "NetworkSettings"), "Networks");
        var net_section = section (_("Networks"));
        if (nets != null) {
            foreach (var name in nets.get_members ()) {
                field (net_section, name, Podman.Jx.str (nets.get_object_member (name), "IPAddress"));
            }
        }

        var env = section (_("Environment"));
        if (config != null) {
            foreach (var entry in Podman.Jx.strings (config, "Env")) {
                var eq = entry.index_of_char ('=');
                field (env, eq > 0 ? entry.substring (0, eq) : entry, eq > 0 ? entry.substring (eq + 1) : "");
            }
        }
    }

    private Gtk.Grid section (string title) {
        inspect_box.append (new Granite.HeaderLabel (title));
        var grid = new Gtk.Grid () { column_spacing = 18, row_spacing = 4 };
        inspect_box.append (grid);
        return grid;
    }

    private int rows_of (Gtk.Grid grid) {
        var count = 0;
        Gtk.Widget? child = grid.get_first_child ();
        while (child != null) {
            count++;
            child = child.get_next_sibling ();
        }
        return count / 2;
    }

    private void field (Gtk.Grid grid, string key, string value) {
        if (value == "" && grid.get_first_child () != null && key != "") {
            // A blank answer is not worth a row
            if (!key.contains ("→")) {
                return;
            }
        }
        var row = rows_of (grid);
        var name = Util.dim (key, false);
        name.selectable = true;
        name.valign = START;
        grid.attach (name, 0, row);
        var content = new Gtk.Label (value) { xalign = 0, selectable = true, wrap = true, hexpand = true,
                                              wrap_mode = Pango.WrapMode.WORD_CHAR };
        grid.attach (content, 1, row);
    }
}
