/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

public class Containers.ImagesPage : Containers.ListPage {
    public signal void run_image (string reference);

    private Gtk.SizeGroup size_group = new Gtk.SizeGroup (HORIZONTAL);
    private Gtk.SizeGroup use_group = new Gtk.SizeGroup (HORIZONTAL);

    public ImagesPage (Containers.Store store) {
        Object (store: store);
    }

    construct {
        var pull = placeholder.append_button (new ThemedIcon ("folder-download"), _("Pull Image…"),
                                              _("Get an image from a registry."));
        pull.clicked.connect (() => activate_action ("win.pull-image", null));
    }

    public override void refresh () {
        clear ();
        var shown = new GenericArray<Podman.Image> ();
        foreach (var image in store.images) {
            if (matches (string.joinv (" ", image.tags) + " " + image.short_id)) {
                shown.add (image);
            }
        }
        shown.sort ((a, b) => {
            // Untagged images are leftovers: after the ones people named
            if ((a.tags.length == 0) != (b.tags.length == 0)) {
                return a.tags.length == 0 ? 1 : -1;
            }
            return strcmp (a.title, b.title);
        });
        foreach (var image in shown) {
            list.append (make_row (image));
        }
        if (store.images.length == 0) {
            show_empty (_("No Images"), _("Pull an image to run containers from it."), "com.oculusdesktop.containers.image");
        } else {
            show_empty (_("No Images Found"), _("Try another name."), "edit-find");
        }
        done (shown.length > 0);
    }

    private Row make_row (Podman.Image image) {
        var icon = new Gtk.Image.from_icon_name ("com.oculusdesktop.containers.image") { pixel_size = 24 };
        var subtitle = image.tags.length > 1 ? string.joinv (", ", image.tags[1:image.tags.length]) :
                       "%s · %s".printf (image.short_id, Util.ago (image.created));
        var row = new Row (Util.short_image (image.title), subtitle, icon);
        row.column (size_group, Util.size (image.size), 80);
        row.column (use_group, image.containers > 0 ?
            ngettext ("Used by %d container", "Used by %d containers", image.containers).printf (image.containers) : "", 170);

        var run = Util.icon_button ("media-playback-start-symbolic", _("Run…"));
        run.clicked.connect (() => run_image (image.tags.length > 0 ? image.tags[0] : image.id));
        row.actions.append (run);
        var remove = Util.icon_button ("edit-delete-symbolic", _("Remove…"));
        remove.clicked.connect (() => {
            Util.confirm (window (), _("Remove “%s”?").printf (image.title),
                          image.containers > 0 ? _("Containers use it, so Podman will refuse unless they are removed first.") :
                                                 _("You can pull it again later."), _("Remove"), () => {
                store.perform.begin ("image-remove", image.id, _("The image could not be removed"));
            });
        });
        row.actions.append (remove);
        return row;
    }

    public void ask_pull () {
        Util.ask_text (window (), _("Pull an Image"),
                       _("Name it as you would for Docker: “nginx”, “postgres:17” or “ghcr.io/owner/app:tag”."),
                       "docker.io/library/nginx:latest", _("Pull"), "", (reference) => {
            PullDialog.pull.begin (window (), store, reference);
        });
    }
}
