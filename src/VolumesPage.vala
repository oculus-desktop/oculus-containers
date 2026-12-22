/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

public class Containers.VolumesPage : Containers.ListPage {
    private Gtk.SizeGroup size_group = new Gtk.SizeGroup (HORIZONTAL);
    private Gtk.SizeGroup use_group = new Gtk.SizeGroup (HORIZONTAL);

    public VolumesPage (Containers.Store store) {
        Object (store: store);
    }

    construct {
        var create = placeholder.append_button (new ThemedIcon ("list-add"), _("Create Volume…"),
                                                _("A volume keeps data after a container is removed."));
        create.clicked.connect (() => activate_action ("win.create-volume", null));
    }

    public override void refresh () {
        clear ();
        var shown = new GenericArray<Podman.Volume> ();
        foreach (var volume in store.volumes) {
            if (matches (volume.name)) {
                shown.add (volume);
            }
        }
        shown.sort ((a, b) => strcmp (a.name, b.name));
        foreach (var volume in shown) {
            list.append (make_row (volume));
        }
        if (store.volumes.length == 0) {
            show_empty (_("No Volumes"), _("A volume keeps data after a container is removed."), "drive-harddisk");
        } else {
            show_empty (_("No Volumes Found"), _("Try another name."), "edit-find");
        }
        done (shown.length > 0);
    }

    private Row make_row (Podman.Volume volume) {
        var icon = new Gtk.Image.from_icon_name ("drive-harddisk") { pixel_size = 24 };
        var title = volume.anonymous && volume.name.length > 12 ? volume.name.substring (0, 12) : volume.name;
        var row = new Row (title, _("Created %s").printf (Util.ago (volume.created)), icon);
        row.title_label.tooltip_text = volume.mountpoint;
        row.column (size_group, volume.size >= 0 ? Util.size (volume.size) : "", 80);
        row.column (use_group, volume.mounts > 0 ?
            ngettext ("Used by %d container", "Used by %d containers", volume.mounts).printf (volume.mounts) : "", 170);
        var remove = Util.icon_button ("edit-delete-symbolic", _("Remove…"));
        remove.clicked.connect (() => {
            Util.confirm (window (), _("Remove volume “%s”?").printf (title),
                          _("The data in it is lost and can’t be brought back."), _("Remove"), () => {
                store.perform.begin ("volume-remove", volume.name, _("The volume could not be removed"));
            });
        });
        row.actions.append (remove);
        return row;
    }

    public void ask_create () {
        Util.ask_text (window (), _("Create a Volume"), _("Give it a name you will recognise."), "site-data",
                       _("Create"), "", (name) => {
            store.perform.begin ("volume-create", name, _("The volume could not be created"));
        });
    }
}
