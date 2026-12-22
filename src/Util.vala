/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

namespace Containers.Util {
    public delegate void ConfirmFunc ();

    /* "3 hours ago" for a Unix time */
    public string ago (int64 timestamp) {
        if (timestamp < 31536000) {
            return "";
        }
        var seconds = new DateTime.now_utc ().to_unix () - timestamp;
        if (seconds < 60) {
            return _("Just now");
        }
        var minutes = (int) (seconds / 60);
        if (minutes < 60) {
            return ngettext ("%d minute ago", "%d minutes ago", minutes).printf (minutes);
        }
        var hours = minutes / 60;
        if (hours < 48) {
            return ngettext ("%d hour ago", "%d hours ago", hours).printf (hours);
        }
        var days = hours / 24;
        if (days < 60) {
            return ngettext ("%d day ago", "%d days ago", days).printf (days);
        }
        var months = days / 30;
        if (months < 24) {
            return ngettext ("%d month ago", "%d months ago", months).printf (months);
        }
        var years = months / 12;
        return ngettext ("%d year ago", "%d years ago", years).printf (years);
    }

    /* "Up 3 hours", "Exited (1) 2 minutes ago" */
    public string status_text (Podman.Container container) {
        if (container.status != "") {
            return container.status;
        }
        var health = "";
        switch (container.health) {
            case Podman.Health.HEALTHY: health = " · " + _("Healthy"); break;
            case Podman.Health.UNHEALTHY: health = " · " + _("Unhealthy"); break;
            default: break;
        }
        switch (container.state) {
            case "running":
                return _("Up since %s").printf (ago (container.started_at).down ()) + health;
            case "paused":
                return _("Paused");
            case "exited":
            case "stopped":
                return _("Exited (%d) %s").printf (container.exit_code, ago (container.exited_at).down ());
            case "created":
                return _("Created");
            default:
                return container.state;
        }
    }

    /* "docker.io/library/nginx:1.27" is "nginx:1.27" to a person */
    public string short_image (string image) {
        var name = image;
        foreach (var prefix in new string[] { "docker.io/library/", "docker.io/", "quay.io/", "localhost/" }) {
            if (name.has_prefix (prefix)) {
                name = name.substring (prefix.length);
                break;
            }
        }
        return name.has_prefix ("sha256:") ? name.substring (0, 19) : name;
    }

    public string size (int64 bytes) {
        return format_size ((uint64) bytes);
    }

    public Gtk.Button icon_button (string icon, string tooltip, string? action = null) {
        var button = new Gtk.Button.from_icon_name (icon) {
            tooltip_text = tooltip, valign = CENTER, has_frame = false
        };
        button.update_property (Gtk.AccessibleProperty.LABEL, tooltip, -1);
        return button;
    }

    public Gtk.Label dim (string text, bool ellipsize = true) {
        var label = new Gtk.Label (text) { xalign = 0 };
        label.add_css_class (Granite.CssClass.DIM);
        if (ellipsize) {
            label.ellipsize = Pango.EllipsizeMode.END;
        }
        return label;
    }

    /* Asks before something that cannot be taken back; the button is red and is never the default */
    public void confirm (Gtk.Window? parent, string title, string details, string action, owned ConfirmFunc on_confirm) {
        var dialog = new Granite.MessageDialog (title, details, new ThemedIcon ("dialog-warning"),
                                                Gtk.ButtonsType.CANCEL) {
            transient_for = parent, modal = true
        };
        var button = dialog.add_button (action, Gtk.ResponseType.ACCEPT);
        button.add_css_class (Granite.CssClass.DESTRUCTIVE);
        dialog.response.connect ((response) => {
            dialog.destroy ();
            if (response == Gtk.ResponseType.ACCEPT) {
                on_confirm ();
            }
        });
        dialog.present ();
    }

    public void error (Gtk.Window? parent, string title, string details) {
        var dialog = new Granite.MessageDialog (title, details, new ThemedIcon ("dialog-error")) {
            transient_for = parent, modal = true
        };
        dialog.response.connect (() => dialog.destroy ());
        dialog.present ();
    }

    public void open_uri (Gtk.Widget from, string uri) {
        var launcher = new Gtk.UriLauncher (uri);
        launcher.launch.begin (from.get_root () as Gtk.Window, null, (obj, res) => {
            try {
                launcher.launch.end (res);
            } catch (GLib.Error e) {
                // No browser, or the person closed the chooser
            }
        });
    }

    /* A container's state as a coloured dot */
    public Gtk.Widget dot (string state_class) {
        var dot = new Gtk.Box (HORIZONTAL, 0) { valign = CENTER, halign = CENTER };
        dot.add_css_class ("state-dot");
        dot.add_css_class (state_class);
        return dot;
    }

    public string state_class (Podman.Container container) {
        if (container.running) {
            return container.health == Podman.Health.UNHEALTHY ? "state-warn" : "state-ok";
        }
        if (container.paused) {
            return "state-paused";
        }
        return container.failed ? "state-error" : "state-off";
    }
}
