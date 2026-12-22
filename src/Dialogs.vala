/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

namespace Containers.Util {
    public delegate void TextFunc (string text);

    /* "nginx" is docker.io/library/nginx, "grafana/grafana" is docker.io/grafana/grafana */
    public string qualify (string reference) {
        var name = reference.strip ();
        var slash = name.index_of_char ('/');
        if (slash < 0) {
            return "docker.io/library/" + name;
        }
        var first = name.substring (0, slash);
        if (first == "localhost" || first.contains (".") || first.contains (":")) {
            return name;
        }
        return "docker.io/" + name;
    }

    /* The registry a reference lives in, for sign-in lookups */
    public string registry_of (string reference) {
        var name = qualify (reference);
        return name.substring (0, name.index_of_char ('/'));
    }

    /* Asks for one line of text; the button stays off until there is some */
    public void ask_text (Gtk.Window? parent, string title, string details, string placeholder, string action,
                          string initial, owned TextFunc on_accept) {
        var dialog = new Granite.MessageDialog (title, details, new ThemedIcon ("dialog-question"),
                                                Gtk.ButtonsType.CANCEL) {
            transient_for = parent, modal = true
        };
        var entry = new Gtk.Entry () { placeholder_text = placeholder, text = initial, activates_default = true,
                                       hexpand = true };
        dialog.custom_bin.append (entry);
        var accept = dialog.add_button (action, Gtk.ResponseType.ACCEPT);
        accept.add_css_class (Granite.CssClass.SUGGESTED);
        dialog.set_default_response (Gtk.ResponseType.ACCEPT);
        accept.sensitive = initial.strip () != "";
        entry.changed.connect (() => accept.sensitive = entry.text.strip () != "");
        dialog.response.connect ((response) => {
            var text = entry.text.strip ();
            dialog.destroy ();
            if (response == Gtk.ResponseType.ACCEPT && text != "") {
                on_accept (text);
            }
        });
        dialog.present ();
        entry.grab_focus ();
    }
}

/* Shows a pull while it runs, with the words Podman prints, and a way out */
public class Containers.PullDialog : Granite.MessageDialog {
    private Gtk.Label progress;
    private Cancellable cancellable = new Cancellable ();

    public PullDialog (Gtk.Window? parent, string reference) {
        base (_("Pulling “%s”").printf (reference), _("Large images can take a while."),
              new ThemedIcon ("folder-download"), Gtk.ButtonsType.CANCEL);
        transient_for = parent;
        modal = true;
        var spinner = new Gtk.Spinner () { spinning = true, halign = START };
        progress = Util.dim ("");
        progress.max_width_chars = 60;
        custom_bin.append (spinner);
        custom_bin.append (progress);
        response.connect (() => cancellable.cancel ());
    }

    /* True when the image arrived. A failure is reported to the window; cancelling is quiet. */
    public static async bool pull (Gtk.Window? parent, Containers.Store store, string reference) {
        var dialog = new PullDialog (parent, reference);
        dialog.present ();
        var ok = false;
        try {
            var registry = Util.registry_of (reference);
            var auth = yield Credentials.auth_header (registry);
            yield store.client.pull_image (Util.qualify (reference), (line) => {
                dialog.progress.label = line;
            }, auth, dialog.cancellable);
            ok = true;
        } catch (GLib.Error e) {
            store.report (_("“%s” could not be pulled").printf (reference), e);
        }
        dialog.destroy ();
        yield store.refresh ();
        return ok;
    }
}
