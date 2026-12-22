/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* A growing list of rows with two entries each: ports (host, container), variables (name, value), volumes */
public class Containers.PairList : Gtk.Box {
    public string first_hint { get; construct; }
    public string second_hint { get; construct; }
    public string add_label { get; construct; }
    public bool folder_picker { get; construct; }

    private Gtk.Box rows;

    public PairList (string first_hint, string second_hint, string add_label, bool folder_picker = false) {
        Object (first_hint: first_hint, second_hint: second_hint, add_label: add_label, folder_picker: folder_picker,
                orientation: Gtk.Orientation.VERTICAL, spacing: 6);
    }

    construct {
        rows = new Gtk.Box (VERTICAL, 6);
        append (rows);
        var add = new Gtk.Button.with_label (add_label) { halign = START };
        add.add_css_class ("flat");
        add.clicked.connect (() => add_row ());
        append (add);
    }

    public void add_row (string first = "", string second = "") {
        var box = new Gtk.Box (HORIZONTAL, 6);
        var a = new Gtk.Entry () { placeholder_text = first_hint, text = first, hexpand = true };
        var b = new Gtk.Entry () { placeholder_text = second_hint, text = second, hexpand = true };
        box.append (a);
        if (folder_picker) {
            var choose = Util.icon_button ("folder-open-symbolic", _("Choose a folder"));
            choose.clicked.connect (() => {
                var dialog = new Gtk.FileDialog () { title = _("Choose a Folder"), modal = true };
                dialog.select_folder.begin (get_root () as Gtk.Window, null, (obj, res) => {
                    try {
                        var folder = dialog.select_folder.end (res);
                        if (folder != null && folder.get_path () != null) {
                            a.text = folder.get_path ();
                        }
                    } catch (GLib.Error e) {
                        // Closed without choosing
                    }
                });
            });
            box.append (choose);
        }
        box.append (b);
        var remove = Util.icon_button ("list-remove-symbolic", _("Remove"));
        remove.clicked.connect (() => rows.remove (box));
        box.append (remove);
        rows.append (box);
        a.grab_focus ();
    }

    /* The filled-in rows */
    public string[,] values () {
        string[,] result = new string[count (), 2];
        var index = 0;
        Gtk.Widget? row = rows.get_first_child ();
        while (row != null) {
            var entries = new GenericArray<Gtk.Entry> ();
            Gtk.Widget? child = row.get_first_child ();
            while (child != null) {
                if (child is Gtk.Entry) {
                    entries.add ((Gtk.Entry) child);
                }
                child = child.get_next_sibling ();
            }
            if (entries.length == 2 && (entries[0].text.strip () != "" || entries[1].text.strip () != "")) {
                result[index, 0] = entries[0].text.strip ();
                result[index, 1] = entries[1].text.strip ();
                index++;
            }
            row = row.get_next_sibling ();
        }
        string[,] trimmed = new string[index, 2];
        for (var i = 0; i < index; i++) {
            trimmed[i, 0] = result[i, 0];
            trimmed[i, 1] = result[i, 1];
        }
        return trimmed;
    }

    private int count () {
        var n = 0;
        Gtk.Widget? row = rows.get_first_child ();
        while (row != null) {
            n++;
            row = row.get_next_sibling ();
        }
        return n;
    }
}
