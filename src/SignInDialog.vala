/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* A registry account is kept in the Secret Service and sent to Podman only with a pull */
public class Containers.SignInDialog : Granite.Dialog {
    private Gtk.Entry registry;
    private Gtk.Entry username;
    private Gtk.PasswordEntry password;
    private Gtk.Button accept;
    private Gtk.Button forget;

    construct {
        title = _("Sign In to a Registry");
        modal = true;
        default_width = 420;
        registry = new Gtk.Entry () { text = "docker.io", hexpand = true };
        username = new Gtk.Entry () { hexpand = true };
        password = new Gtk.PasswordEntry () { show_peek_icon = true, hexpand = true, activates_default = true };

        var grid = new Gtk.Grid () { column_spacing = 12, row_spacing = 12, margin_top = 6, margin_bottom = 6,
                                     margin_start = 12, margin_end = 12 };
        add_row (grid, 0, _("Registry"), registry);
        add_row (grid, 1, _("User name"), username);
        add_row (grid, 2, _("Password or token"), password);
        var note = Util.dim (_("Stored in your keyring, never in a file."), false);
        grid.attach (note, 1, 3);
        get_content_area ().append (grid);

        forget = (Gtk.Button) add_button (_("Sign Out"), Gtk.ResponseType.REJECT);
        add_button (_("Cancel"), Gtk.ResponseType.CANCEL);
        accept = (Gtk.Button) add_button (_("Sign In"), Gtk.ResponseType.ACCEPT);
        accept.add_css_class (Granite.CssClass.SUGGESTED);
        set_default_widget (accept);
        accept.sensitive = false;
        username.changed.connect (check);
        password.changed.connect (check);
        registry.changed.connect (check);
        response.connect ((id) => {
            var host = registry.text.strip ();
            if (id == Gtk.ResponseType.ACCEPT) {
                store.begin (host, username.text.strip (), password.text);
            } else if (id == Gtk.ResponseType.REJECT) {
                Credentials.forget.begin (host);
                destroy ();
            } else {
                destroy ();
            }
        });
    }

    private void add_row (Gtk.Grid grid, int row, string label, Gtk.Widget widget) {
        var text = new Gtk.Label (label) { xalign = 1 };
        text.add_css_class (Granite.CssClass.DIM);
        grid.attach (text, 0, row);
        grid.attach (widget, 1, row);
    }

    private void check () {
        accept.sensitive = registry.text.strip () != "" && username.text.strip () != "" && password.text != "";
    }

    private async void store (string host, string user, string secret) {
        try {
            yield Credentials.save (host, user, secret);
            destroy ();
        } catch (GLib.Error e) {
            Util.error (this, _("The sign-in could not be saved"), e.message);
        }
    }
}
