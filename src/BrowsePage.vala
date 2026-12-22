/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

public class Containers.BrowsePage : Containers.ListPage {
    public signal void run_image (string reference);

    private uint timer = 0;
    private Cancellable? cancellable;
    private string _query = "";
    private Gtk.SizeGroup stars_group = new Gtk.SizeGroup (HORIZONTAL);

    public string query {
        get { return _query; }
        set {
            _query = value.strip ();
            if (timer != 0) {
                Source.remove (timer);
            }
            timer = Timeout.add (400, () => {
                timer = 0;
                search.begin (_query);
                return Source.REMOVE;
            });
        }
    }

    public BrowsePage (Containers.Store store) {
        Object (store: store);
    }

    construct {
        var sign_in = placeholder.append_button (new ThemedIcon ("avatar-default"), _("Sign In to a Registry…"),
                                                 _("Private images need an account."));
        sign_in.clicked.connect (ask_sign_in);
        show_empty (_("Find an Image"), _("Search Docker Hub and the other registries Podman is set up with."),
                    "system-search");
        done (false);
    }

    public override void refresh () { }

    private async void search (string term) {
        if (cancellable != null) {
            cancellable.cancel ();
        }
        if (term.length < 2) {
            clear ();
            show_empty (_("Find an Image"), _("Search Docker Hub and the other registries Podman is set up with."),
                        "system-search");
            done (false);
            return;
        }
        var token = new Cancellable ();
        cancellable = token;
        try {
            var results = yield store.client.search_images (term, 25, token);
            if (token.is_cancelled ()) {
                return;
            }
            clear ();
            results.sort ((a, b) => b.stars - a.stars);
            foreach (var result in results) {
                list.append (make_row (result));
            }
            show_empty (_("No Images Found"), _("Try another name."), "edit-find");
            done (results.length > 0);
        } catch (GLib.Error e) {
            if (!token.is_cancelled ()) {
                clear ();
                show_empty (_("The Search Failed"), e.message, "dialog-warning");
                done (false);
            }
        }
    }

    private Row make_row (Podman.SearchResult result) {
        var icon = new Gtk.Image.from_icon_name ("com.oculusdesktop.containers.image") { pixel_size = 24 };
        var title = result.index != "" && !result.name.contains (".") ? result.name : result.name;
        var row = new Row (title, result.description, icon);
        row.subtitle_label.visible = result.description != "";
        if (result.official) {
            var badge = new Gtk.Label (_("Official")) { valign = CENTER };
            badge.add_css_class (Granite.CssClass.SUCCESS);
            badge.add_css_class ("count-badge");
            row.add_column (stars_group, badge, 70);
        }
        var stars = new Gtk.Label ("★ %d".printf (result.stars)) { xalign = 1, valign = CENTER };
        stars.add_css_class (Granite.CssClass.DIM);
        stars.width_request = 70;
        row.box.insert_child_after (stars, row.box.get_first_child ().get_next_sibling ());

        var pull = Util.icon_button ("folder-download-symbolic", _("Pull"));
        pull.clicked.connect (() => PullDialog.pull.begin (window (), store, result.name));
        row.actions.append (pull);
        var run = Util.icon_button ("media-playback-start-symbolic", _("Run…"));
        run.clicked.connect (() => run_image (result.name));
        row.actions.append (run);
        return row;
    }

    public void ask_sign_in () {
        new SignInDialog () { transient_for = window () }.present ();
    }
}
