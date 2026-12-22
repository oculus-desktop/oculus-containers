/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* A rolling line of the last readings, scaled to the highest of them (or to a fixed ceiling) */
public class Containers.Sparkline : Gtk.DrawingArea {
    private const int POINTS = 60;

    private double[] values = {};
    public double ceiling { get; set; default = 0; }
    public Gdk.RGBA color { get; set; }

    construct {
        content_height = 48;
        hexpand = true;
        color = { 0.21f, 0.54f, 0.9f, 1.0f };
        set_draw_func (draw);
        accessible_role = Gtk.AccessibleRole.IMG;
    }

    public void push (double value) {
        values += value;
        if (values.length > POINTS) {
            values = values[values.length - POINTS : values.length];
        }
        queue_draw ();
    }

    private void draw (Gtk.DrawingArea area, Cairo.Context cr, int width, int height) {
        var fg = area.get_color ();
        cr.set_source_rgba (fg.red, fg.green, fg.blue, 0.12);
        cr.set_line_width (1);
        cr.move_to (0, height - 0.5);
        cr.line_to (width, height - 0.5);
        cr.stroke ();
        if (values.length < 2) {
            return;
        }
        var top = ceiling;
        if (top <= 0) {
            foreach (var value in values) {
                top = double.max (top, value);
            }
            top = double.max (top * 1.2, 1.0);
        }
        var step = (double) width / (POINTS - 1);
        var offset = (POINTS - values.length) * step;
        cr.move_to (offset, height);
        for (var i = 0; i < values.length; i++) {
            var y = height - 2 - (height - 4) * double.min (values[i] / top, 1.0);
            cr.line_to (offset + i * step, y);
        }
        cr.line_to (offset + (values.length - 1) * step, height);
        cr.close_path ();
        cr.set_source_rgba (color.red, color.green, color.blue, 0.2);
        cr.fill_preserve ();
        cr.new_path ();
        for (var i = 0; i < values.length; i++) {
            var y = height - 2 - (height - 4) * double.min (values[i] / top, 1.0);
            if (i == 0) {
                cr.move_to (offset, y);
            } else {
                cr.line_to (offset + i * step, y);
            }
        }
        cr.set_source_rgba (color.red, color.green, color.blue, 1);
        cr.set_line_width (2);
        cr.set_line_join (Cairo.LineJoin.ROUND);
        cr.stroke ();
    }
}
