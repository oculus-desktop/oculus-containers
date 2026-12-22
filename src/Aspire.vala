/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* Aspire app hosts: where their dashboard is. The containers do not say, and the app host is a process outside
 * the sandbox, so the address comes from the app host project's launchSettings.json (chosen once through the
 * file portal) or from the person, and is remembered per app. */
namespace Containers.Aspire {
    private string config_path () {
        return Path.build_filename (Environment.get_user_config_dir (), "aspire-dashboards.ini");
    }

    public string? lookup (string app) {
        var file = new KeyFile ();
        try {
            file.load_from_file (config_path (), KeyFileFlags.NONE);
            return file.get_string ("dashboards", app);
        } catch (GLib.Error e) {
            return null;
        }
    }

    public void remember (string app, string? url) {
        var file = new KeyFile ();
        try {
            file.load_from_file (config_path (), KeyFileFlags.NONE);
        } catch (GLib.Error e) {
            // The first one
        }
        if (url != null && url != "") {
            file.set_string ("dashboards", app, url);
        } else {
            try {
                file.remove_key ("dashboards", app);
            } catch (GLib.Error e) {
                // Nothing saved
            }
        }
        try {
            DirUtils.create_with_parents (Path.get_dirname (config_path ()), 0700);
            file.save_to_file (config_path ());
        } catch (GLib.Error e) {
            warning ("The dashboard address could not be saved: %s", e.message);
        }
    }

    /* The https address of the dashboard an app host project starts, from Properties/launchSettings.json */
    public string? from_project (File folder) {
        var settings = folder.get_child ("Properties").get_child ("launchSettings.json");
        try {
            var parser = new Json.Parser ();
            parser.load_from_stream (settings.read ());
            var root = parser.get_root ().get_object ();
            var profiles = root.get_object_member ("profiles");
            string? fallback = null;
            foreach (var name in profiles.get_members ()) {
                var profile = profiles.get_object_member (name);
                if (!profile.has_member ("applicationUrl")) {
                    continue;
                }
                foreach (var url in profile.get_string_member ("applicationUrl").split (";")) {
                    if (url.has_prefix ("https://")) {
                        return url;
                    }
                    fallback = fallback ?? url;
                }
            }
            return fallback;
        } catch (GLib.Error e) {
            return null;
        }
    }
}

/* Asks where an app's dashboard is */
public class Containers.DashboardDialog : Granite.MessageDialog {
    public signal void chosen (string url);

    private Gtk.Entry entry;

    public DashboardDialog (Gtk.Window? parent, string app) {
        base (_("Dashboard for “%s”").printf (app),
              _("Aspire does not tell Podman where its dashboard is. Pick the app host’s project folder and the address is read from its launch settings, or type it."),
              new ThemedIcon ("web-browser"), Gtk.ButtonsType.CANCEL);
        transient_for = parent;
        modal = true;
        entry = new Gtk.Entry () { placeholder_text = "https://localhost:17233", text = Aspire.lookup (app) ?? "",
                                   activates_default = true, hexpand = true };
        var choose = new Gtk.Button.with_label (_("Choose App Host Folder…")) { halign = START };
        choose.clicked.connect (() => {
            var dialog = new Gtk.FileDialog () { title = _("Choose the App Host Folder"), modal = true };
            dialog.select_folder.begin (this, null, (obj, res) => {
                try {
                    var folder = dialog.select_folder.end (res);
                    var url = folder != null ? Aspire.from_project (folder) : null;
                    if (url != null) {
                        entry.text = url;
                    } else if (folder != null) {
                        Util.error (this, _("No address found"),
                                    _("That folder has no Properties/launchSettings.json with an applicationUrl."));
                    }
                } catch (GLib.Error e) {
                    // Closed without choosing
                }
            });
        });
        custom_bin.append (entry);
        custom_bin.append (choose);
        var open = add_button (_("Open Dashboard"), Gtk.ResponseType.ACCEPT);
        open.add_css_class (Granite.CssClass.SUGGESTED);
        set_default_response (Gtk.ResponseType.ACCEPT);
        response.connect ((id) => {
            var url = entry.text.strip ();
            destroy ();
            if (id == Gtk.ResponseType.ACCEPT && (url.has_prefix ("http://") || url.has_prefix ("https://"))) {
                Aspire.remember (app, url);
                chosen (url);
            }
        });
    }
}
