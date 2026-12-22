#!/usr/bin/python3 -I
"""Writes data/icons/{16,24,32,48,64,128}.svg: three stacked shipping containers (Blue, Lime, Orange).

Usage: python3 -I tools/make-icons.py data/icons
16 and 24 px are placed by hand on the pixel grid; the larger sizes scale the 128 px drawing.
"""
import os
import sys

out = sys.argv[1]
COL = {
    'b': ('#8cd5ff', '#3689e6', '#0d52bf'),
    'l': ('#d4ffa3', '#68b723', '#206b00'),
    'o': ('#ffc27d', '#f37329', '#a62100'),
}


def defs():
    s = '<defs>'
    for k, (a, b, _) in COL.items():
        s += (f'<linearGradient id="g{k}" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{a}"/>'
              f'<stop offset="1" stop-color="{b}"/></linearGradient>')
    return s + '</defs>'


def big():
    s = '<ellipse cx="64" cy="116" rx="48" ry="5" fill="#000" opacity="0.2"/>'
    for k, x, y in (('b', 16, 80), ('l', 24, 51), ('o', 12, 22)):
        st = COL[k][2]
        ribs = ''.join(f'M{12 + 8 * i} 5V22' for i in range(8))
        s += (f'<g transform="translate({x} {y})">'
              f'<rect x="0.5" y="0.5" width="95" height="27" rx="4" fill="url(#g{k})" stroke="{st}"/>'
              '<rect x="1.5" y="1.5" width="93" height="25" rx="3" fill="none" stroke="#fff" stroke-opacity="0.55"/>'
              f'<path d="{ribs}" stroke="{st}" stroke-opacity="0.3" stroke-width="2" fill="none"/>'
              '<rect x="76" y="3" width="17" height="21" rx="2" fill="#000" opacity="0.16"/>'
              '<path d="M82 6V21M87 6V21" stroke="#fff" stroke-opacity="0.7" stroke-width="2" fill="none"/></g>')
    return s


def small(size):
    if size == 16:
        bars = (('o', 1, 1, 12, 4), ('l', 3, 6, 12, 4), ('b', 2, 11, 12, 4))
        ribs = (4, 7)
        shadow = ''
    else:
        bars = (('o', 1, 1, 18, 6), ('l', 5, 8, 18, 6), ('b', 3, 15, 18, 6))
        ribs = (5, 9, 13)
        shadow = '<rect x="4" y="22" width="16" height="1" rx="0.5" fill="#000" opacity="0.2"/>'
    s = shadow
    for k, x, y, w, h in bars:
        st = COL[k][2]
        s += f'<rect x="{x + 0.5}" y="{y + 0.5}" width="{w - 1}" height="{h - 1}" rx="1" fill="url(#g{k})" stroke="{st}"/>'
        s += ('<path d="' + ''.join(f'M{x + r + 0.5} {y + 1.5}V{y + h - 1.5}' for r in ribs)
              + f'" stroke="{st}" stroke-opacity="0.35" fill="none"/>')
        if h > 4:
            s += f'<path d="M{x + 1} {y + 1.5}H{x + w - 1}" stroke="#fff" stroke-opacity="0.5"/>'
    return s


for size in (16, 24, 32, 48, 64, 128):
    body = small(size) if size in (16, 24) else big()
    vb = size if size in (16, 24) else 128
    svg = (f'<?xml version="1.0" encoding="UTF-8"?>\n<svg xmlns="http://www.w3.org/2000/svg" width="{size}" '
           f'height="{size}" viewBox="0 0 {vb} {vb}">{defs()}{body}</svg>\n')
    with open(os.path.join(out, f'{size}.svg'), 'w') as f:
        f.write(svg)
