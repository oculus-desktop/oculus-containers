/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

public class Containers.RunDialog : Granite.Dialog {
    public Containers.Store store { get; construct; }
    public signal void created (string name);

    private Gtk.Entry image;
    private Gtk.Entry name_entry;
    private PairList ports;
    private PairList volumes;
    private PairList env;
    private Gtk.DropDown restart;
    private Gtk.DropDown network;
    private Gtk.Entry command;
    private Gtk.Entry user;
    private Gtk.Entry work_dir;
    private Gtk.SpinButton memory;
    private Gtk.CheckButton remove_after;
    private Gtk.Button run_button;
    private GenericArray<string> network_names = new GenericArray<string> ();
    private const string[] RESTART_VALUES = { "no", "always", "on-failure", "unless-stopped" };

    public RunDialog (Containers.Store store, string? reference) {
        Object (store: store, title: _("Run an Image"), modal: true, default_width: 520);
        if (reference != null) {
            image.text = reference;
            name_entry.grab_focus ();
        }
    }

    construct {
        image = new Gtk.Entry () { placeholder_text = "docker.io/library/nginx:latest", hexpand = true };
        var completion_list = new Gtk.StringList (null);
        foreach (var known in store.images) {
            foreach (var tag in known.tags) {
                completion_list.append (tag);
            }
        }
        name_entry = new Gtk.Entry () { placeholder_text = _("Optional: Podman picks a name"), hexpand = true };
        ports = new PairList (_("Port on this computer"), _("Port in the container"), _("Publish a Port"));
        volumes = new PairList (_("Folder or volume"), _("Path in the container"), _("Add a Volume or Folder"), true);
        env = new PairList (_("Name"), _("Value"), _("Add a Variable"));
        restart = new Gtk.DropDown.from_strings ({ _("Never"), _("Always"), _("On failure"), _("Unless stopped") });

        var names = new Gtk.StringList (null);
        names.append (_("Default"));
        network_names.add ("");
        foreach (var net in store.networks) {
            names.append (net.name);
            network_names.add (net.name);
        }
        network = new Gtk.DropDown (names, null);

        command = new Gtk.Entry () { placeholder_text = _("Leave empty for the image’s own"), hexpand = true };
        user = new Gtk.Entry () { hexpand = true };
        work_dir = new Gtk.Entry () { hexpand = true };
        memory = new Gtk.SpinButton.with_range (0, 1048576, 256) { value = 0 };
        memory.tooltip_text = _("0 means no limit");
        remove_after = new Gtk.CheckButton.with_label (_("Remove it when it stops"));

        var basics = new Gtk.Grid () { column_spacing = 12, row_spacing = 12 };
        add_field (basics, 0, _("Image"), image);
        add_field (basics, 1, _("Name"), name_entry);
        add_field (basics, 2, _("Restart"), restart);
        add_field (basics, 3, _("Network"), network);

        var advanced = new Gtk.Grid () { column_spacing = 12, row_spacing = 12, margin_top = 6 };
        add_field (advanced, 0, _("Command"), command);
        add_field (advanced, 1, _("User"), user);
        add_field (advanced, 2, _("Working folder"), work_dir);
        add_field (advanced, 3, _("Memory limit (MB)"), memory);
        advanced.attach (remove_after, 1, 4);
        var expander = new Gtk.Expander (_("Advanced")) { child = advanced };

        var content = new Gtk.Box (VERTICAL, 12) { margin_top = 6, margin_bottom = 6, margin_start = 12, margin_end = 12 };
        content.append (basics);
        content.append (new Granite.HeaderLabel (_("Ports")));
        content.append (ports);
        content.append (new Granite.HeaderLabel (_("Volumes")));
        content.append (volumes);
        content.append (new Granite.HeaderLabel (_("Environment")));
        content.append (env);
        content.append (expander);
        get_content_area ().append (new Gtk.ScrolledWindow () {
            child = content, hscrollbar_policy = NEVER, min_content_height = 360, propagate_natural_height = true
        });

        add_button (_("Cancel"), Gtk.ResponseType.CANCEL);
        run_button = (Gtk.Button) add_button (_("Run"), Gtk.ResponseType.ACCEPT);
        run_button.add_css_class (Granite.CssClass.SUGGESTED);
        run_button.sensitive = false;
        set_default_widget (run_button);
        image.activates_default = true;
        image.changed.connect (() => run_button.sensitive = image.text.strip () != "");
        response.connect ((response_id) => {
            if (response_id == Gtk.ResponseType.ACCEPT) {
                run_button.sensitive = false;
                launch.begin ();
            } else {
                destroy ();
            }
        });
    }

    /* For the off-screen tests */
    public void fill_for_test (string name, string host_port, string container_port, string variable) {
        name_entry.text = name;
        ports.add_row (host_port, container_port);
        env.add_row (variable.split ("=")[0], variable.split ("=")[1]);
        restart.selected = 1;
    }

    private void add_field (Gtk.Grid grid, int row, string label, Gtk.Widget widget) {
        var text = new Gtk.Label (label) { xalign = 1, valign = CENTER };
        text.add_css_class (Granite.CssClass.DIM);
        grid.attach (text, 0, row);
        widget.hexpand = true;
        grid.attach (widget, 1, row);
    }

    private bool have_image (string reference) {
        var wanted = Util.qualify (reference);
        foreach (var known in store.images) {
            foreach (var tag in known.tags) {
                if (tag == wanted || tag == reference || Util.qualify (tag) == wanted) {
                    return true;
                }
            }
        }
        return false;
    }

    private Json.Node build_spec (string reference) {
        var b = new Json.Builder ();
        b.begin_object ();
        b.set_member_name ("image").add_string_value (Util.qualify (reference));
        var name = name_entry.text.strip ();
        if (name != "") {
            b.set_member_name ("name").add_string_value (name);
        }
        var cmd = command.text.strip ();
        if (cmd != "") {
            string[] parts;
            try {
                Shell.parse_argv (cmd, out parts);
            } catch (ShellError e) {
                parts = cmd.split (" ");
            }
            b.set_member_name ("command").begin_array ();
            foreach (var part in parts) {
                b.add_string_value (part);
            }
            b.end_array ();
        }
        if (user.text.strip () != "") {
            b.set_member_name ("user").add_string_value (user.text.strip ());
        }
        if (work_dir.text.strip () != "") {
            b.set_member_name ("work_dir").add_string_value (work_dir.text.strip ());
        }
        b.set_member_name ("restart_policy").add_string_value (RESTART_VALUES[restart.selected]);
        if (remove_after.active) {
            b.set_member_name ("remove").add_boolean_value (true);
        }

        var port_rows = ports.values ();
        if (port_rows.length[0] > 0) {
            b.set_member_name ("portmappings").begin_array ();
            for (var i = 0; i < port_rows.length[0]; i++) {
                var container_port = int.parse (port_rows[i, 1] != "" ? port_rows[i, 1] : port_rows[i, 0]);
                var host_port = int.parse (port_rows[i, 0] != "" ? port_rows[i, 0] : port_rows[i, 1]);
                b.begin_object ();
                b.set_member_name ("host_port").add_int_value (host_port);
                b.set_member_name ("container_port").add_int_value (container_port);
                b.set_member_name ("protocol").add_string_value ("tcp");
                b.end_object ();
            }
            b.end_array ();
        }

        var env_rows = env.values ();
        if (env_rows.length[0] > 0) {
            b.set_member_name ("env").begin_object ();
            for (var i = 0; i < env_rows.length[0]; i++) {
                b.set_member_name (env_rows[i, 0]).add_string_value (env_rows[i, 1]);
            }
            b.end_object ();
        }

        var volume_rows = volumes.values ();
        if (volume_rows.length[0] > 0) {
            int[] mount_rows = {};
            int[] volume_named = {};
            for (var i = 0; i < volume_rows.length[0]; i++) {
                if (volume_rows[i, 0].has_prefix ("/")) {
                    mount_rows += i;
                } else {
                    volume_named += i;
                }
            }
            if (mount_rows.length > 0) {
                b.set_member_name ("mounts").begin_array ();
                foreach (var i in mount_rows) {
                    b.begin_object ();
                    b.set_member_name ("type").add_string_value ("bind");
                    b.set_member_name ("source").add_string_value (volume_rows[i, 0]);
                    b.set_member_name ("destination").add_string_value (volume_rows[i, 1]);
                    b.end_object ();
                }
                b.end_array ();
            }
            if (volume_named.length > 0) {
                b.set_member_name ("volumes").begin_array ();
                foreach (var i in volume_named) {
                    b.begin_object ();
                    b.set_member_name ("Name").add_string_value (volume_rows[i, 0]);
                    b.set_member_name ("Dest").add_string_value (volume_rows[i, 1]);
                    b.end_object ();
                }
                b.end_array ();
            }
        }

        var chosen = network_names[(int) network.selected];
        if (chosen != "") {
            b.set_member_name ("netns").begin_object ().set_member_name ("nsmode").add_string_value ("bridge").end_object ();
            b.set_member_name ("Networks").begin_object ().set_member_name (chosen).begin_object ().end_object ().end_object ();
        }
        if (memory.value > 0) {
            b.set_member_name ("resource_limits").begin_object ();
            b.set_member_name ("memory").begin_object ();
            b.set_member_name ("limit").add_int_value ((int64) memory.value * 1048576);
            b.end_object ().end_object ();
        }
        b.end_object ();
        return b.get_root ();
    }

    private async void launch () {
        var reference = image.text.strip ();
        var parent = transient_for;
        if (!have_image (reference)) {
            hide ();
            var pulled = yield PullDialog.pull (parent, store, reference);
            if (!pulled) {
                destroy ();
                return;
            }
        }
        try {
            var id = yield store.client.create_container (build_spec (reference));
            yield store.client.container_action (id, "start");
            var shown = name_entry.text.strip () != "" ? name_entry.text.strip () : reference;
            yield store.refresh ();
            created (shown);
            destroy ();
        } catch (GLib.Error e) {
            show ();
            run_button.sensitive = true;
            Util.error (this, _("The container could not be started"), e.message);
        }
    }
}
