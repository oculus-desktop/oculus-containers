/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* What a container prints, following it live; a filter shows only the matching lines */
public class Containers.LogView : Gtk.Box {
    private const int MAX_LINES = 20000;

    public Containers.Store store { get; construct; }

    private Gtk.TextView text;
    private Gtk.SearchEntry filter;
    private Gtk.ToggleButton follow;
    private Gtk.ToggleButton stamps;
    private Gtk.Label note;
    private GenericArray<string> lines = new GenericArray<string> ();
    private string partial = "";
    private string needle = "";
    private Cancellable? cancellable;
    private Podman.Container? container;
    private bool tty = false;

    public LogView (Containers.Store store) {
        Object (store: store);
    }

    construct {
        orientation = VERTICAL;
        filter = new Gtk.SearchEntry () { placeholder_text = _("Filter the output"), hexpand = true };
        filter.search_changed.connect (() => {
            needle = filter.text.casefold ();
            rebuild ();
        });
        stamps = new Gtk.ToggleButton () {
            icon_name = "appointment-symbolic", tooltip_text = _("Show times"), has_frame = false
        };
        stamps.update_property (Gtk.AccessibleProperty.LABEL, _("Show times"), -1);
        stamps.toggled.connect (() => start ());
        follow = new Gtk.ToggleButton () {
            icon_name = "go-bottom-symbolic", tooltip_text = _("Follow new output"), active = true, has_frame = false
        };
        follow.update_property (Gtk.AccessibleProperty.LABEL, _("Follow new output"), -1);
        var copy = Util.icon_button ("edit-copy-symbolic", _("Copy all"));
        copy.clicked.connect (() => {
            var buffer = text.buffer;
            Gtk.TextIter start, end;
            buffer.get_bounds (out start, out end);
            get_clipboard ().set_text (buffer.get_text (start, end, false));
        });
        var clear = Util.icon_button ("edit-clear-all-symbolic", _("Clear"));
        clear.clicked.connect (() => {
            lines.remove_range (0, lines.length);
            partial = "";
            rebuild ();
        });

        var bar = new Gtk.Box (HORIZONTAL, 6) { margin_top = 6, margin_bottom = 6, margin_start = 12, margin_end = 12 };
        bar.append (filter);
        bar.append (stamps);
        bar.append (follow);
        bar.append (copy);
        bar.append (clear);
        append (bar);
        append (new Gtk.Separator (HORIZONTAL));

        text = new Gtk.TextView () {
            editable = false, cursor_visible = false, monospace = true, wrap_mode = Gtk.WrapMode.NONE,
            left_margin = 12, right_margin = 12, top_margin = 6, bottom_margin = 6
        };
        text.update_property (Gtk.AccessibleProperty.LABEL, _("Container output"), -1);
        append (new Gtk.ScrolledWindow () { child = text, vexpand = true });

        note = Util.dim ("");
        note.margin_start = 12;
        note.margin_bottom = 6;
        note.visible = false;
        append (note);
    }

    public void show_container (Podman.Container container, bool tty) {
        this.container = container;
        this.tty = tty;
        lines.remove_range (0, lines.length);
        partial = "";
        filter.text = "";
        needle = "";
        start ();
    }

    public void stop () {
        if (cancellable != null) {
            cancellable.cancel ();
            cancellable = null;
        }
    }

    private void start () {
        stop ();
        if (container == null) {
            return;
        }
        lines.remove_range (0, lines.length);
        partial = "";
        rebuild ();
        cancellable = new Cancellable ();
        read.begin (container, cancellable);
    }

    private async void read (Podman.Container target, Cancellable token) {
        try {
            yield store.client.logs (target.id, target.running, 1000, stamps.active, tty, (stream, bytes) => {
                push (bytes);
            }, token);
            if (!token.is_cancelled () && !target.running) {
                note.label = _("The container is not running. This is what it printed.");
                note.visible = lines.length > 0;
            }
        } catch (GLib.Error e) {
            if (!token.is_cancelled ()) {
                note.label = _("The output could not be read: %s").printf (e.message);
                note.visible = true;
            }
        }
    }

    private void push (Bytes bytes) {
        var chunk = partial + (string) Util.terminated (bytes).get_data ();
        var pieces = chunk.make_valid ().split ("\n");
        partial = pieces[pieces.length - 1];
        var added = new StringBuilder ();
        for (var i = 0; i < pieces.length - 1; i++) {
            var line = pieces[i].replace ("\r", "");
            lines.add (line);
            if (matches (line)) {
                added.append (line).append_c ('\n');
            }
        }
        if (lines.length > MAX_LINES) {
            lines.remove_range (0, MAX_LINES / 10);
            rebuild ();
            return;
        }
        if (added.len > 0) {
            Gtk.TextIter end;
            text.buffer.get_end_iter (out end);
            text.buffer.insert (ref end, added.str, -1);
            scroll_if_following ();
        }
    }

    private bool matches (string line) {
        return needle == "" || needle in line.casefold ();
    }

    private void rebuild () {
        var all = new StringBuilder ();
        foreach (var line in lines) {
            if (matches (line)) {
                all.append (line).append_c ('\n');
            }
        }
        text.buffer.set_text (all.str, -1);
        scroll_if_following ();
    }

    private void scroll_if_following () {
        if (!follow.active) {
            return;
        }
        Idle.add (() => {
            Gtk.TextIter end;
            text.buffer.get_end_iter (out end);
            text.scroll_to_iter (end, 0, false, 0, 0);
            return Source.REMOVE;
        });
    }
}

namespace Containers.Util {
    /* Bytes are not NUL-terminated; strings need to be */
    public Bytes terminated (Bytes bytes) {
        var data = new uint8[bytes.length + 1];
        Memory.copy (data, bytes.get_data (), bytes.length);
        return new Bytes.take ((owned) data);
    }
}
