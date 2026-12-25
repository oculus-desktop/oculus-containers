/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

private class Containers.Place : Gtk.ListBoxRow {
    public string id { get; construct; }
    public string label_text { get; construct; }
    public bool online { get; construct; }
    public Gtk.Label count { get; private set; }

    public Place (string id, string label_text, string icon, bool online = false) {
        Object (id: id, label_text: label_text, online: online);
        var box = new Gtk.Box (HORIZONTAL, 6);
        box.append (new Gtk.Image.from_icon_name (icon));
        box.append (new Gtk.Label (label_text) { xalign = 0, ellipsize = END, hexpand = true });
        count = new Gtk.Label ("") { xalign = 1 };
        count.add_css_class (Granite.CssClass.DIM);
        count.add_css_class ("count-badge");
        box.append (count);
        child = box;
    }
}

public class Containers.MainWindow : Gtk.ApplicationWindow {
    public Store store { get; construct; }

    private Gtk.ListBox sidebar;
    private Gtk.SearchEntry search;
    private Gtk.DropDown state_dropdown;
    private Gtk.Stack header_stack;
    private Granite.BackButton back_button;
    private Gtk.Button primary_button;
    private Gtk.MenuButton prune_button;
    private Gtk.Stack main_stack;
    private Gtk.Stack pages;
    private Gtk.Label status_label;
    private Granite.Placeholder unavailable;
    private Granite.Toast toast;
    private ContainersPage containers_page;
    private PodsPage pods_page;
    private ImagesPage images_page;
    private VolumesPage volumes_page;
    private NetworksPage networks_page;
    private BrowsePage browse_page;
    private ContainerPage detail;
    private string shown_place = "";
    private bool failure_open = false;

    public MainWindow (Gtk.Application application, Store store) {
        Object (application: application, store: store, title: _("Containers"), default_width: 1040,
                default_height: 680);
        build ();
        store.changed.connect (on_changed);
        store.failed.connect (show_error);
        sidebar.select_row (sidebar.get_row_at_index (0));
        on_changed ();
    }

    private void build () {
        sidebar = new Gtk.ListBox ();
        sidebar.add_css_class ("navigation-sidebar");
        sidebar.set_header_func ((row, before) => {
            var place = (Place) row;
            if (place.online && (before == null || !((Place) before).online)) {
                row.set_header (new Granite.HeaderLabel (_("Get More")));
            } else {
                row.set_header (null);
            }
        });
        sidebar.append (new Place ("containers", _("Containers"), "system-run-symbolic"));
        sidebar.append (new Place ("pods", _("Pods"), "view-grid-symbolic"));
        sidebar.append (new Place ("images", _("Images"), "com.oculusdesktop.containers.image-symbolic"));
        sidebar.append (new Place ("volumes", _("Volumes"), "drive-harddisk-symbolic"));
        sidebar.append (new Place ("networks", _("Networks"), "network-wired-symbolic"));
        sidebar.append (new Place ("browse", _("Browse Images"), "system-search-symbolic", true));
        sidebar.row_selected.connect (() => {
            var place = sidebar.get_selected_row () as Place;
            if (place != null && place.id != shown_place) {
                show_place (place.id);
            }
        });
        // Clicking the place you are in goes back to its list
        sidebar.row_activated.connect ((row) => {
            if (main_stack.visible_child_name == "detail") {
                show_place (((Place) row).id);
            }
        });

        var sidebar_header = new Gtk.HeaderBar () {
            title_widget = new Gtk.Label ("") { visible = false }
        };
        follow_window_controls (sidebar_header, START);
        var sidebar_box = new Gtk.Box (VERTICAL, 0);
        sidebar_box.add_css_class ("sidebar");
        sidebar_box.append (sidebar_header);
        sidebar_box.append (new Gtk.ScrolledWindow () { child = sidebar, vexpand = true, hscrollbar_policy = NEVER });

        // ---- Header of the content ----
        search = new Gtk.SearchEntry () { placeholder_text = _("Search"), hexpand = true };
        search.search_changed.connect (apply_filter);
        search.set_key_capture_widget (this);

        state_dropdown = new Gtk.DropDown.from_strings ({ _("All"), _("Running"), _("Stopped") }) {
            tooltip_text = _("Show containers")
        };
        state_dropdown.notify["selected"].connect (() => {
            containers_page.state_filter = (StateFilter) state_dropdown.selected;
        });

        var search_box = new Gtk.Box (HORIZONTAL, 6) { hexpand = true };
        search_box.append (search);
        search_box.append (state_dropdown);

        back_button = new Granite.BackButton (_("Containers")) { action_name = "win.back", halign = START };

        header_stack = new Gtk.Stack () { hexpand = true, hhomogeneous = false };
        header_stack.add_named (search_box, "list");
        header_stack.add_named (back_button, "detail");

        primary_button = new Gtk.Button.with_label (_("Run Image…")) {
            action_name = "win.run-image",
            tooltip_markup = Granite.markup_accel_tooltip ({ "<Control>n" }, _("Run an image"))
        };
        primary_button.add_css_class (Granite.CssClass.SUGGESTED);
        prune_button = new Gtk.MenuButton () {
            icon_name = "open-menu", tooltip_text = _("More actions"), has_frame = false
        };
        prune_button.update_property (Gtk.AccessibleProperty.LABEL, _("More actions"), -1);

        var header = new Gtk.HeaderBar () {
            title_widget = header_stack
        };
        follow_window_controls (header, END);
        header.pack_end (prune_button);
        header.pack_end (primary_button);

        // ---- Pages ----
        containers_page = new ContainersPage (store);
        containers_page.open.connect ((container, tab) => open_container (container, tab));
        pods_page = new PodsPage (store);
        images_page = new ImagesPage (store);
        images_page.run_image.connect (run_image);
        volumes_page = new VolumesPage (store);
        networks_page = new NetworksPage (store);
        browse_page = new BrowsePage (store);
        browse_page.run_image.connect (run_image);

        pages = new Gtk.Stack () { vexpand = true };
        pages.add_named (containers_page, "containers");
        pages.add_named (pods_page, "pods");
        pages.add_named (images_page, "images");
        pages.add_named (volumes_page, "volumes");
        pages.add_named (networks_page, "networks");
        pages.add_named (browse_page, "browse");

        detail = new ContainerPage (store);
        detail.gone.connect (() => show_place (shown_place));

        unavailable = new Granite.Placeholder (_("Podman Isn’t Running")) {
            description = _("Containers works with your own Podman. Start its service with “systemctl --user start podman.socket”; this window connects by itself."),
            icon = new ThemedIcon ("dialog-warning")
        };
        var retry = unavailable.append_button (new ThemedIcon ("view-refresh"), _("Try Again"),
                                               _("Look for Podman again now."));
        retry.clicked.connect (() => store.refresh.begin ());

        var loading = new Gtk.Spinner () { spinning = true, halign = CENTER, valign = CENTER, width_request = 32,
                                           height_request = 32 };

        main_stack = new Gtk.Stack () { vexpand = true };
        main_stack.add_named (loading, "loading");
        main_stack.add_named (pages, "pages");
        main_stack.add_named (detail, "detail");
        main_stack.add_named (unavailable, "unavailable");
        main_stack.notify["visible-child-name"].connect (() => {
            var in_detail = main_stack.visible_child_name == "detail";
            header_stack.visible_child_name = in_detail ? "detail" : "list";
            ((SimpleAction) lookup_action ("back")).set_enabled (in_detail);
        });

        toast = new Granite.Toast ("");
        var overlay = new Gtk.Overlay () { child = main_stack };
        overlay.add_overlay (toast);

        status_label = new Gtk.Label ("") { xalign = 0, margin_start = 12, margin_end = 12, margin_top = 4,
                                            margin_bottom = 4, ellipsize = END };
        status_label.add_css_class (Granite.CssClass.DIM);

        var content = new Gtk.Box (VERTICAL, 0);
        content.add_css_class ("view");
        content.append (header);
        content.append (overlay);
        content.append (new Gtk.Separator (HORIZONTAL));
        content.append (status_label);

        var paned = new Gtk.Paned (HORIZONTAL) {
            start_child = sidebar_box, end_child = content,
            resize_start_child = false, shrink_start_child = false, shrink_end_child = false,
            position = 210
        };
        child = paned;
        // The two header bars are the title bar
        titlebar = new Gtk.Grid () { visible = false };

        add_actions ();
    }

    private void add_actions () {
        var back = new SimpleAction ("back", null);
        back.activate.connect (() => show_place (shown_place));
        back.set_enabled (false);
        add_action (back);

        var find = new SimpleAction ("search", null);
        find.activate.connect (() => search.grab_focus ());
        add_action (find);

        var refresh = new SimpleAction ("refresh", null);
        refresh.activate.connect (() => store.refresh.begin ());
        add_action (refresh);

        var run = new SimpleAction ("run-image", null);
        run.activate.connect (() => run_image (null));
        add_action (run);

        var pull = new SimpleAction ("pull-image", null);
        pull.activate.connect (() => images_page.ask_pull ());
        add_action (pull);

        var volume = new SimpleAction ("create-volume", null);
        volume.activate.connect (() => volumes_page.ask_create ());
        add_action (volume);

        var network = new SimpleAction ("create-network", null);
        network.activate.connect (() => networks_page.ask_create ());
        add_action (network);

        var kube = new SimpleAction ("deploy-kube", null);
        kube.activate.connect (() => pods_page.ask_deploy ());
        add_action (kube);

        // Used by the off-screen tests to move between places and pages
        var show = new SimpleAction ("show", VariantType.STRING);
        show.activate.connect ((parameter) => {
            var name = parameter.get_string ();
            if (name == "dialog" || name == "run-test") {
                var dialog = new RunDialog (store, "nginx:alpine") { transient_for = this };
                dialog.fill_for_test ("containers-test-run", "18081", "80", "GREETING=hello");
                dialog.present ();
                if (name == "run-test") {
                    dialog.response (Gtk.ResponseType.ACCEPT);
                }
            } else if (name.has_prefix ("search:")) {
                show_place ("browse");
                search.text = name.substring (7);
            } else if (name.has_prefix ("container:")) {
                var parts = name.split (":");
                foreach (var container in store.containers) {
                    if (container.name == parts[1]) {
                        open_container (container, parts.length > 2 ? parts[2] : "logs");
                    }
                }
            } else {
                show_place (name);
            }
        });
        add_action (show);

        var sign_in = new SimpleAction ("sign-in", null);
        sign_in.activate.connect (() => browse_page.ask_sign_in ());
        add_action (sign_in);

        var prune = new SimpleAction ("prune", null);
        prune.activate.connect (do_prune);
        add_action (prune);
    }

    /* ---- Places ---- */

    // Owned: callers pass shown_place itself, which the first line here replaces
    private void show_place (owned string id) {
        shown_place = id;
        for (var index = 0; ; index++) {
            var row = sidebar.get_row_at_index (index) as Place;
            if (row == null) {
                break;
            }
            if (row.id == id && sidebar.get_selected_row () != row) {
                sidebar.select_row (row);
            }
        }
        search.text = "";
        pages.visible_child_name = id;
        state_dropdown.visible = id == "containers";
        back_button.label = place_label (id);
        search.placeholder_text = id == "browse" ? _("Search Docker Hub and other registries") : _("Search");

        switch (id) {
            case "containers":
                set_primary (_("Run Image…"), "win.run-image", true);
                set_prune (_("Remove Stopped Containers…"));
                break;
            case "pods":
                set_primary (_("Deploy YAML…"), "win.deploy-kube", true);
                set_prune (null);
                break;
            case "images":
                set_primary (_("Pull Image…"), "win.pull-image", true);
                set_prune (_("Remove Unused Images…"));
                break;
            case "volumes":
                set_primary (_("Create Volume…"), "win.create-volume", true);
                set_prune (_("Remove Unused Volumes…"));
                break;
            case "networks":
                set_primary (_("Create Network…"), "win.create-network", true);
                set_prune (_("Remove Unused Networks…"));
                break;
            default:
                set_primary (_("Sign In…"), "win.sign-in", true);
                primary_button.remove_css_class (Granite.CssClass.SUGGESTED);
                set_prune (null);
                break;
        }
        refresh_state ();
        main_stack.visible_child_name = store.loaded ? (store.available ? "pages" : "unavailable") : "loading";
        detail.close ();
    }

    private string place_label (string id) {
        switch (id) {
            case "pods": return _("Pods");
            case "images": return _("Images");
            case "volumes": return _("Volumes");
            case "networks": return _("Networks");
            case "browse": return _("Browse Images");
            default: return _("Containers");
        }
    }

    private void set_primary (string label, string action, bool visible) {
        primary_button.add_css_class (Granite.CssClass.SUGGESTED);
        primary_button.label = label;
        primary_button.action_name = action;
        primary_button.visible = visible;
    }

    private void set_prune (string? label) {
        prune_button.visible = label != null;
        if (label != null) {
            var menu = new GLib.Menu ();
            menu.append (label, "win.prune");
            prune_button.menu_model = menu;
        }
    }

    private void apply_filter () {
        switch (shown_place) {
            case "containers": containers_page.filter_text = search.text; break;
            case "pods": pods_page.filter_text = search.text; break;
            case "images": images_page.filter_text = search.text; break;
            case "volumes": volumes_page.filter_text = search.text; break;
            case "networks": networks_page.filter_text = search.text; break;
            case "browse": browse_page.query = search.text; break;
        }
    }

    public void open_container (Podman.Container container, string tab) {
        detail.show_container (container, tab);
        main_stack.visible_child_name = "detail";
    }

    private void run_image (string? reference) {
        var dialog = new RunDialog (store, reference) { transient_for = this };
        dialog.created.connect ((name) => {
            toast.title = _("“%s” is running").printf (name);
            toast.set_default_action (null);
            toast.send_notification ();
            show_place ("containers");
        });
        dialog.present ();
    }

    private void do_prune () {
        switch (shown_place) {
            case "containers":
                Util.confirm (this, _("Remove all stopped containers?"),
                              _("Their own data that is not in a volume is lost."), _("Remove"), () => {
                    store.perform.begin ("prune-containers", "", _("The containers could not be removed"));
                });
                break;
            case "images":
                Util.confirm (this, _("Remove all unused images?"),
                              _("Images that no container uses are deleted. You can pull them again."), _("Remove"), () => {
                    store.perform.begin ("prune-images", "", _("The images could not be removed"));
                });
                break;
            case "volumes":
                Util.confirm (this, _("Remove all unused volumes?"),
                              _("The data in them is lost and can’t be brought back."), _("Remove"), () => {
                    store.perform.begin ("prune-volumes", "", _("The volumes could not be removed"));
                });
                break;
            case "networks":
                Util.confirm (this, _("Remove all unused networks?"),
                              _("Networks that no container uses are deleted."), _("Remove"), () => {
                    store.perform.begin ("prune-networks", "", _("The networks could not be removed"));
                });
                break;
        }
    }

    /* ---- Keeping up with Podman ---- */

    private void on_changed () {
        refresh_state ();
        if (!store.loaded) {
            return;
        }
        if (main_stack.visible_child_name == "loading" || main_stack.visible_child_name == "unavailable"
            || (main_stack.visible_child_name == "pages") || main_stack.visible_child_name == "detail") {
            if (!store.available) {
                main_stack.visible_child_name = "unavailable";
            } else if (main_stack.visible_child_name != "detail") {
                main_stack.visible_child_name = "pages";
            }
        }
    }

    private void refresh_state () {
        set_count ("containers", count_visible_containers ());
        set_count ("pods", store.pods.length);
        set_count ("images", store.images.length);
        set_count ("volumes", store.volumes.length);
        set_count ("networks", store.networks.length);
        containers_page.refresh ();
        pods_page.refresh ();
        images_page.refresh ();
        volumes_page.refresh ();
        networks_page.refresh ();
        if (store.available && store.info != null) {
            status_label.label = _("Rootless Podman %s · %d running · %d images, %s").printf (
                store.info.version, store.running_count (), store.images.length, Util.size (store.images_size ()));
        } else if (store.loaded) {
            status_label.label = _("Podman is not connected");
        } else {
            status_label.label = "";
        }
    }

    private int count_visible_containers () {
        var count = 0;
        foreach (var container in store.containers) {
            if (!container.is_infra) {
                count++;
            }
        }
        return count;
    }

    private void set_count (string id, int count) {
        for (var index = 0; ; index++) {
            var row = sidebar.get_row_at_index (index) as Place;
            if (row == null) {
                return;
            }
            if (row.id == id) {
                row.count.label = count > 0 ? count.to_string () : "";
                return;
            }
        }
    }

    private void show_error (string title, string details) {
        if (failure_open) {
            return;
        }
        failure_open = true;
        var dialog = new Granite.MessageDialog (title, details, new ThemedIcon ("dialog-error")) {
            transient_for = this, modal = true
        };
        dialog.response.connect (() => {
            dialog.destroy ();
            failure_open = false;
        });
        dialog.present ();
    }

    // Each header holds its own side of the person's window control layout
    private static void follow_window_controls (Gtk.HeaderBar header, Gtk.PackType side) {
        Gtk.Settings.get_default ().bind_property (
            "gtk-decoration-layout", header, "decoration-layout", BindingFlags.SYNC_CREATE,
            (binding, source, ref target) => {
                var sides = (source.get_string () ?? "").split (":", 2);
                var left = sides.length > 0 ? sides[0] : "";
                var right = sides.length > 1 ? sides[1] : "";
                target.set_string (side == Gtk.PackType.START ? left + ":" : ":" + right);
                return true;
            }
        );
    }
}
