/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

public class Containers.PodsPage : Containers.ListPage {
    private Gtk.SizeGroup count_group = new Gtk.SizeGroup (HORIZONTAL);

    public PodsPage (Containers.Store store) {
        Object (store: store);
    }

    construct {
        var deploy = placeholder.append_button (new ThemedIcon ("document-open"), _("Deploy YAML…"),
                                                _("Start the pods a Kubernetes YAML file describes."));
        deploy.clicked.connect (() => activate_action ("win.deploy-kube", null));
    }

    public override void refresh () {
        clear ();
        var shown = new GenericArray<Podman.Pod> ();
        foreach (var pod in store.pods) {
            if (matches (pod.name)) {
                shown.add (pod);
            }
        }
        shown.sort ((a, b) => strcmp (a.name, b.name));
        foreach (var pod in shown) {
            list.append (make_row (pod));
        }
        if (store.pods.length == 0) {
            show_empty (_("No Pods"), _("Deploy a Kubernetes YAML file to start pods, or group containers in one."),
                        "view-grid");
        } else {
            show_empty (_("No Pods Found"), _("Try another name."), "edit-find");
        }
        done (shown.length > 0);
    }

    private Row make_row (Podman.Pod pod) {
        var state = pod.running ? "state-ok" : (pod.status == "Degraded" ? "state-warn" : "state-off");
        var row = new Row (pod.name, _("%s · created %s").printf (pod.status, Util.ago (pod.created)),
                           Util.dot (state));
        // The infra container is Podman's own; people count the others
        var members = int.max (pod.container_ids.length - 1, 0);
        row.column (count_group, ngettext ("%d container", "%d containers", members).printf (members));
        if (pod.running) {
            var stop = Util.icon_button ("media-playback-stop-symbolic", _("Stop"));
            stop.clicked.connect (() => act (pod, "stop"));
            row.actions.append (stop);
        } else {
            var start = Util.icon_button ("media-playback-start-symbolic", _("Start"));
            start.clicked.connect (() => act (pod, "start"));
            row.actions.append (start);
        }
        var restart = Util.icon_button ("view-refresh-symbolic", _("Restart"));
        restart.clicked.connect (() => act (pod, "restart"));
        row.actions.append (restart);
        var remove = Util.icon_button ("edit-delete-symbolic", _("Remove…"));
        remove.clicked.connect (() => {
            Util.confirm (window (), _("Remove pod “%s”?").printf (pod.name),
                          _("Its containers are stopped and deleted. Images and volumes stay."), _("Remove"), () => {
                store.perform.begin ("pod-remove", pod.id, _("The pod could not be removed"));
            });
        });
        row.actions.append (remove);
        return row;
    }

    private void act (Podman.Pod pod, string action) {
        store.perform.begin ("pod:" + action, pod.id, _("The pod could not be changed"));
    }

    /* ---- Kubernetes YAML ---- */

    public void ask_deploy () {
        var filter = new Gtk.FileFilter () { name = _("Kubernetes YAML") };
        filter.add_pattern ("*.yaml");
        filter.add_pattern ("*.yml");
        var filters = new GLib.ListStore (typeof (Gtk.FileFilter));
        filters.append (filter);
        var chooser = new Gtk.FileDialog () { title = _("Deploy Kubernetes YAML"), filters = filters, modal = true };
        chooser.open.begin (window (), null, (obj, res) => {
            try {
                var file = chooser.open.end (res);
                if (file != null) {
                    confirm_deploy (file);
                }
            } catch (GLib.Error e) {
                // The person closed the chooser
            }
        });
    }

    private void confirm_deploy (File file) {
        uint8[] contents;
        try {
            file.load_contents (null, out contents, null);
        } catch (GLib.Error e) {
            Util.error (window (), _("The file could not be read"), e.message);
            return;
        }
        var bytes = new Bytes (contents);
        var dialog = new Granite.MessageDialog (_("Deploy “%s”?").printf (file.get_basename ()),
                                                _("Pods, containers and volumes it describes are created."),
                                                new ThemedIcon ("document-open"), Gtk.ButtonsType.CANCEL) {
            transient_for = window (), modal = true
        };
        var start = new Gtk.CheckButton.with_label (_("Start them now")) { active = true };
        var replace = new Gtk.CheckButton.with_label (_("Replace what is already running from it"));
        dialog.custom_bin.append (start);
        dialog.custom_bin.append (replace);
        var accept = dialog.add_button (_("Deploy"), Gtk.ResponseType.ACCEPT);
        accept.add_css_class (Granite.CssClass.SUGGESTED);
        dialog.response.connect ((response) => {
            var start_now = start.active;
            var replace_old = replace.active;
            dialog.destroy ();
            if (response != Gtk.ResponseType.ACCEPT) {
                return;
            }
            store.deploy.begin (bytes, start_now, replace_old);
        });
        dialog.present ();
    }
}
