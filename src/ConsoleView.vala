/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* A shell inside the container, in the same terminal widget Oculus Terminal uses. The widget cannot be fed
 * output, so it runs this program in a hidden relay mode that talks to Podman. */
public class Containers.ConsoleView : Gtk.Box {
    public Containers.Store store { get; construct; }

    private GhosttyGtk.Terminal terminal;
    private Gtk.Stack stack;
    private Granite.Placeholder idle;
    private Gtk.Revealer ended;
    private Gtk.Label ended_label;
    private Settings? settings = null;
    private string current_id = "";
    private bool spawned = false;

    public ConsoleView (Containers.Store store) {
        Object (store: store);
    }

    construct {
        orientation = VERTICAL;
        terminal = new GhosttyGtk.Terminal () {
            hexpand = true, vexpand = true, scroll_unit_is_pixels = true, enable_fallback_scrolling = false,
            scrollback_lines = 10000
        };
        var scrolled = new Gtk.ScrolledWindow () { vadjustment = terminal.vadjustment, child = terminal };

        ended_label = new Gtk.Label ("") { xalign = 0, hexpand = true };
        var again = new Gtk.Button.with_label (_("Open Shell Again"));
        var bar = new Gtk.Box (HORIZONTAL, 12) { margin_top = 6, margin_bottom = 6, margin_start = 12, margin_end = 12 };
        bar.append (ended_label);
        bar.append (again);
        ended = new Gtk.Revealer () { child = bar };
        again.clicked.connect (() => {
            ended.reveal_child = false;
            terminal.reset (true, true);
            spawn ();
        });

        var shell = new Gtk.Box (VERTICAL, 0);
        shell.append (scrolled);
        shell.append (ended);

        idle = new Granite.Placeholder (_("Not Running")) {
            description = _("Start the container to open a shell in it."), icon = new ThemedIcon ("utilities-terminal")
        };
        stack = new Gtk.Stack () { vexpand = true };
        stack.add_named (shell, "terminal");
        stack.add_named (idle, "idle");
        append (stack);

        terminal.child_exited.connect ((status) => {
            var code = Process.if_exited (status) ? Process.exit_status (status) : status;
            ended_label.label = code == 0 ? _("The shell ended.") :
                                _("The shell ended with code %d.").printf (code);
            ended.reveal_child = true;
        });

        var source = SettingsSchemaSource.get_default ();
        if (source != null) {
            foreach (var schema in new string[] { "io.elementary.terminal.settings", "org.pantheon.terminal.settings" }) {
                if (source.lookup (schema, true) != null) {
                    settings = new Settings (schema);
                    break;
                }
            }
        }
        apply_settings ();
    }

    private void apply_settings () {
        if (settings == null) {
            terminal.set_font (Pango.FontDescription.from_string ("Monospace 11"));
            return;
        }
        var font = settings.get_string ("font");
        terminal.set_font (Pango.FontDescription.from_string (font != "" ? font : "Monospace 11"));
        var background = Gdk.RGBA ();
        background.parse (settings.get_string ("background"));
        var foreground = Gdk.RGBA ();
        foreground.parse (settings.get_string ("foreground"));
        string[] hex = { "#000000", "#FF6C60", "#A8FF60", "#FFFFCC", "#96CBFE", "#FF73FE", "#C6C5FE", "#EEEEEE",
                         "#000000", "#FF6C60", "#A8FF60", "#FFFFB6", "#96CBFE", "#FF73FE", "#C6C5FE", "#EEEEEE" };
        var index = 0;
        foreach (var color in settings.get_string ("palette").split (":")) {
            if (index < 16 && color != "") {
                hex[index++] = color;
            }
        }
        var palette = new Gdk.RGBA[16];
        for (var i = 0; i < 16; i++) {
            palette[i] = Gdk.RGBA ();
            palette[i].parse (hex[i]);
        }
        terminal.set_colors (foreground, background, palette);
        switch (settings.get_string ("cursor-shape")) {
            case "IBeam": terminal.set_cursor_shape (GhosttyGtk.CursorShape.IBEAM); break;
            case "Underline": terminal.set_cursor_shape (GhosttyGtk.CursorShape.UNDERLINE); break;
            default: terminal.set_cursor_shape (GhosttyGtk.CursorShape.BLOCK); break;
        }
    }

    public void show_container (Podman.Container container) {
        if (!container.running) {
            close ();
            stack.visible_child_name = "idle";
            return;
        }
        stack.visible_child_name = "terminal";
        if (current_id != container.id || !spawned) {
            current_id = container.id;
            ended.reveal_child = false;
            terminal.reset (true, true);
            spawn ();
        }
        terminal.grab_focus ();
    }

    private void spawn () {
        spawned = true;
        // bash when the image has it, else sh
        string[] argv = { "/proc/self/exe", "--exec-bridge", current_id, "/bin/sh", "-c",
                          "exec $(command -v bash || echo sh)" };
        var env = Environ.get ();
        var lang = Environ.get_variable (env, "LANG") ?? "";
        if (!lang.contains (".")) {
            env = Environ.set_variable (env, "LANG", "C.UTF-8");
        }
        terminal.spawn_async (GhosttyGtk.PtyFlags.DEFAULT, Environment.get_home_dir (), argv, env,
                              SpawnFlags.SEARCH_PATH, null, -1, null, (term, pid, error) => {
            if (error != null) {
                ended_label.label = _("The shell could not start: %s").printf (error.message);
                ended.reveal_child = true;
            }
        });
    }

    public void close () {
        // The relay ends with the terminal; a new shell starts on the next visit
        spawned = false;
        current_id = "";
    }
}
