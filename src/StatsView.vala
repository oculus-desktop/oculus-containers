/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

public class Containers.StatsView : Gtk.Box {
    public Containers.Store store { get; construct; }

    private Gtk.Stack stack;
    private Granite.Placeholder idle;
    private Gtk.Label cpu_value;
    private Gtk.Label mem_value;
    private Gtk.Label net_value;
    private Gtk.Label disk_value;
    private Gtk.Label pids_value;
    private Sparkline cpu_line;
    private Sparkline mem_line;
    private Cancellable? cancellable;

    public StatsView (Containers.Store store) {
        Object (store: store);
    }

    construct {
        orientation = VERTICAL;
        idle = new Granite.Placeholder (_("Not Running")) {
            description = _("Start the container to see what it uses."), icon = new ThemedIcon ("dialog-information")
        };
        cpu_value = big ();
        mem_value = big ();
        net_value = big ();
        disk_value = big ();
        pids_value = big ();
        cpu_line = new Sparkline ();
        mem_line = new Sparkline () { color = { 0.41f, 0.72f, 0.14f, 1.0f } };

        var grid = new Gtk.Grid () { column_spacing = 24, row_spacing = 12, margin_top = 18, margin_start = 18,
                                     margin_end = 18, column_homogeneous = true };
        grid.attach (tile (_("CPU"), cpu_value, cpu_line), 0, 0);
        grid.attach (tile (_("Memory"), mem_value, mem_line), 1, 0);
        grid.attach (tile (_("Network in / out"), net_value, null), 0, 1);
        grid.attach (tile (_("Disk read / write"), disk_value, null), 1, 1);
        grid.attach (tile (_("Processes"), pids_value, null), 0, 2);

        stack = new Gtk.Stack () { vexpand = true };
        stack.add_named (new Gtk.ScrolledWindow () { child = grid }, "stats");
        stack.add_named (idle, "idle");
        append (stack);
    }

    private Gtk.Label big () {
        var label = new Gtk.Label ("—") { xalign = 0 };
        label.add_css_class ("title-1");
        return label;
    }

    private Gtk.Widget tile (string title, Gtk.Label value, Sparkline? line) {
        var box = new Gtk.Box (VERTICAL, 2);
        box.append (Util.dim (title));
        box.append (value);
        if (line != null) {
            box.append (line);
        }
        return box;
    }

    public void show_container (Podman.Container container) {
        stop ();
        if (!container.running) {
            stack.visible_child_name = "idle";
            return;
        }
        stack.visible_child_name = "stats";
        cancellable = new Cancellable ();
        read.begin (container.id, cancellable);
    }

    public void stop () {
        if (cancellable != null) {
            cancellable.cancel ();
            cancellable = null;
        }
    }

    private async void read (string id, Cancellable token) {
        try {
            yield store.client.stats (id, (sample) => {
                cpu_value.label = "%.1f%%".printf (sample.cpu_percent);
                cpu_line.push (sample.cpu_percent);
                mem_value.label = sample.memory_limit > 0 ?
                    _("%s of %s").printf (Util.size (sample.memory_usage), Util.size (sample.memory_limit)) :
                    Util.size (sample.memory_usage);
                mem_line.ceiling = sample.memory_limit > 0 ? (double) sample.memory_limit : 0;
                mem_line.push ((double) sample.memory_usage);
                net_value.label = "%s / %s".printf (Util.size (sample.net_in), Util.size (sample.net_out));
                disk_value.label = "%s / %s".printf (Util.size (sample.block_in), Util.size (sample.block_out));
                pids_value.label = sample.pids.to_string ();
            }, token);
        } catch (GLib.Error e) {
            // Stopped, or the container went away
        }
    }
}
