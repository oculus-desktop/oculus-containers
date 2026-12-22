/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

public class Containers.Application : Gtk.Application {
    public const string ID = "com.oculusdesktop.containers";

    private Store? store;

    public Application () {
        Object (application_id: ID, flags: ApplicationFlags.DEFAULT_FLAGS);
    }

    protected override void startup () {
        base.startup ();
        Granite.init ();
        var style = new Gtk.CssProvider ();
        style.load_from_string ("""
            toast .osd button.text-button { color: var(--fg-color); }
            /* Granite 9 marks the selected row only in a Gtk.StackSidebar, so this sidebar says which place it shows */
            .sidebar .navigation-sidebar { margin: var(--button-spacing); }
            .sidebar .navigation-sidebar > row:selected > box {
                background-color: var(--selected-bg-color);
                color: var(--selected-fg-color);
            }
            .sidebar .navigation-sidebar > row:selected:backdrop > box {
                background-color: color-mix(in srgb, var(--fg-color) 10%, transparent);
                color: inherit;
            }
            .state-dot { min-width: 10px; min-height: 10px; border-radius: 50%; background: #abacae; }
            .state-ok { background: #68b723; }
            .state-warn { background: #f9c440; }
            .state-paused { background: #3689e6; }
            .state-error { background: #c6262e; }
            .state-off { background: #abacae; }
            .row-title { font-weight: 600; }
            .count-badge { font-size: 0.85em; }
            button.link { color: var(--accent-color, #3689e6); padding: 0 4px; min-height: 0; }
        """);
        Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), style,
                                                   Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
        Gtk.Window.set_default_icon_name (ID);

        store = new Store ();
        store.start ();

        var quit_action = new SimpleAction ("quit", null);
        quit_action.activate.connect (quit);
        add_action (quit_action);
        set_accels_for_action ("app.quit", { "<Control>q" });
        set_accels_for_action ("window.close", { "<Control>w" });
        set_accels_for_action ("win.run-image", { "<Control>n" });
        set_accels_for_action ("win.search", { "<Control>f" });
        set_accels_for_action ("win.back", { "<Alt>Left" });
        set_accels_for_action ("win.refresh", { "<Control>r", "F5" });
    }

    protected override void activate () {
        var window = (MainWindow) (active_window ?? new MainWindow (this, store));
        window.present ();
        var shots = Environment.get_variable ("CONTAINERS_SCREENSHOT");
        if (shots != null) {
            capture.begin (window, shots);
        }
    }

    /* Used by the off-screen tests: saves what the window shows, once per place, then quits */
    private async void capture (MainWindow window, string directory) {
        DirUtils.create_with_parents (directory, 0755);
        var steps = Environment.get_variable ("CONTAINERS_STEPS") ?? "containers";
        foreach (var step in steps.split (",")) {
            window.activate_action ("show", new Variant.string (step));
            Timeout.add (int.parse (Environment.get_variable ("CONTAINERS_WAIT") ?? "2500"), () => { capture.callback (); return Source.REMOVE; });
            yield;
            var paintable = new Gtk.WidgetPaintable (window);
            var snapshot = new Gtk.Snapshot ();
            paintable.snapshot (snapshot, window.get_width (), window.get_height ());
            var node = snapshot.free_to_node ();
            var texture = window.get_native ().get_renderer ().render_texture (node, null);
            texture.save_to_png (Path.build_filename (directory, step.replace (":", "-") + ".png"));
        }
        quit ();
    }

    protected override void shutdown () {
        if (store != null) {
            store.stop ();
        }
        base.shutdown ();
    }
}
