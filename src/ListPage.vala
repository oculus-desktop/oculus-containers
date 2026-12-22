/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* A row: a leading widget, a title with a line under it, then whatever the page adds, then its actions */
public class Containers.Row : Gtk.ListBoxRow {
    public Gtk.Box box { get; private set; }
    public Gtk.Box actions { get; private set; }
    public Gtk.Label title_label { get; private set; }
    public Gtk.Label subtitle_label { get; private set; }
    private Gtk.Widget last_column;

    public Row (string title, string? subtitle = null, Gtk.Widget? leading = null) {
        box = new Gtk.Box (HORIZONTAL, 12) {
            margin_top = 6, margin_bottom = 6, margin_start = 12, margin_end = 12
        };
        if (leading != null) {
            box.append (leading);
        }
        title_label = new Gtk.Label (title) { xalign = 0, ellipsize = END, hexpand = true };
        title_label.add_css_class ("row-title");
        subtitle_label = Containers.Util.dim (subtitle ?? "");
        subtitle_label.visible = subtitle != null && subtitle != "";
        var text = new Gtk.Box (VERTICAL, 0) { hexpand = true, valign = CENTER, width_request = 120 };
        text.append (title_label);
        text.append (subtitle_label);
        box.append (text);
        last_column = text;
        actions = new Gtk.Box (HORIZONTAL, 0) { valign = CENTER };
        box.append (actions);
        child = box;
    }

    /* A column that lines up with the rows above and below it */
    public Gtk.Label column (Gtk.SizeGroup group, string text, int width = 120) {
        var label = new Gtk.Label (text) { xalign = 0, ellipsize = END, valign = CENTER };
        label.add_css_class (Granite.CssClass.DIM);
        add_column (group, label, width);
        return label;
    }

    public void add_column (Gtk.SizeGroup group, Gtk.Widget widget, int width = 120) {
        widget.width_request = width;
        group.add_widget (widget);
        box.insert_child_after (widget, last_column);
        last_column = widget;
    }
}

/* The page of a list with an empty state, filtered by the search entry */
public abstract class Containers.ListPage : Gtk.Box {
    public Containers.Store store { get; construct; }
    protected Gtk.ListBox list;
    protected Gtk.Stack stack;
    protected Granite.Placeholder placeholder;
    private string _filter = "";

    public string filter_text {
        get { return _filter; }
        set {
            _filter = value.casefold ().strip ();
            refresh ();
        }
    }

    construct {
        orientation = VERTICAL;
        list = new Gtk.ListBox () { selection_mode = NONE, show_separators = true, activate_on_single_click = true };
        list.add_css_class ("rich-list");
        placeholder = new Granite.Placeholder ("");
        stack = new Gtk.Stack () { vexpand = true };
        stack.add_named (new Gtk.ScrolledWindow () { child = list, hscrollbar_policy = NEVER }, "list");
        stack.add_named (placeholder, "empty");
        append (stack);
    }

    public abstract void refresh ();

    protected bool matches (string text) {
        return _filter == "" || _filter in text.casefold ();
    }

    protected void clear () {
        Gtk.Widget? row;
        while ((row = list.get_first_child ()) != null) {
            list.remove (row);
        }
    }

    protected void show_empty (string title, string description, string icon) {
        placeholder.title = title;
        placeholder.description = description;
        placeholder.icon = new ThemedIcon (icon);
    }

    protected void done (bool any) {
        stack.visible_child_name = any ? "list" : "empty";
    }

    protected Gtk.Window? window () {
        return get_root () as Gtk.Window;
    }
}
