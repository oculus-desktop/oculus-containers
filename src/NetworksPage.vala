/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

public class Containers.NetworksPage : Containers.ListPage {
    private Gtk.SizeGroup driver_group = new Gtk.SizeGroup (HORIZONTAL);
    private Gtk.SizeGroup subnet_group = new Gtk.SizeGroup (HORIZONTAL);

    public NetworksPage (Containers.Store store) {
        Object (store: store);
    }

    construct {
        var create = placeholder.append_button (new ThemedIcon ("list-add"), _("Create Network…"),
                                                _("Containers on one network can reach each other by name."));
        create.clicked.connect (() => activate_action ("win.create-network", null));
    }

    public override void refresh () {
        clear ();
        var shown = new GenericArray<Podman.Network> ();
        foreach (var network in store.networks) {
            if (matches (network.name)) {
                shown.add (network);
            }
        }
        shown.sort ((a, b) => strcmp (a.name, b.name));
        foreach (var network in shown) {
            list.append (make_row (network));
        }
        show_empty (_("No Networks Found"), _("Try another name."), "edit-find");
        done (shown.length > 0);
    }

    private Row make_row (Podman.Network network) {
        var icon = new Gtk.Image.from_icon_name ("network-wired") { pixel_size = 24 };
        string[] notes = {};
        if (network.is_default) {
            notes += _("Default");
        }
        if (network.internal) {
            notes += _("No outside access");
        }
        if (network.dns_enabled) {
            notes += _("Names resolve");
        }
        var row = new Row (network.name, string.joinv (" · ", notes), icon);
        row.column (driver_group, network.driver, 80);
        row.column (subnet_group, string.joinv (", ", network.subnets), 180);
        if (!network.is_default) {
            var remove = Util.icon_button ("edit-delete-symbolic", _("Remove…"));
            remove.clicked.connect (() => {
                Util.confirm (window (), _("Remove network “%s”?").printf (network.name),
                              _("Containers that use it will lose their connection."), _("Remove"), () => {
                    store.perform.begin ("network-remove", network.name, _("The network could not be removed"));
                });
            });
            row.actions.append (remove);
        }
        return row;
    }

    public void ask_create () {
        Util.ask_text (window (), _("Create a Network"), _("Containers on one network can reach each other by name."),
                       "backend", _("Create"), "", (name) => {
            store.perform.begin ("network-create", name, _("The network could not be created"));
        });
    }
}
