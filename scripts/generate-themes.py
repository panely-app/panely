"""Generates Panely's built-in themes from OKLCH rules and prints Swift literals.

Each theme is a background, a foreground, an accent hue and a "mood" (how saturated and which
way the hues lean). The 16 ANSI colors come from fixed semantic hues, then each one is moved in
lightness until it reaches a 4.5:1 contrast with the background (3:1 for bright black).
"""
import math, sys

def oklch_to_srgb(L, C, h):
    a, b = C * math.cos(math.radians(h)), C * math.sin(math.radians(h))
    l_ = L + 0.3963377774 * a + 0.2158037573 * b
    m_ = L - 0.1055613458 * a - 0.0638541728 * b
    s_ = L - 0.0894841775 * a - 1.2914855480 * b
    l, m, s = l_ ** 3, m_ ** 3, s_ ** 3
    r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
    g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
    bb = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
    return r, g, bb

def encode(c):
    c = max(0.0, min(1.0, c))
    return 12.92 * c if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055

def in_gamut(rgb):
    return all(-1e-4 <= x <= 1 + 1e-4 for x in rgb)

def color(L, C, h):
    """OKLCH -> 0xRRGGBB, lowering chroma until the color fits in sRGB."""
    while C > 0 and not in_gamut(oklch_to_srgb(L, C, h)):
        C -= 0.002
    r, g, b = (round(encode(x) * 255) for x in oklch_to_srgb(L, max(C, 0), h))
    return (r << 16) | (g << 8) | b

def lum(hexv):
    def lin(v):
        v /= 255
        return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4
    r, g, b = (hexv >> 16) & 255, (hexv >> 8) & 255, hexv & 255
    return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)

def contrast(a, b):
    la, lb = sorted([lum(a), lum(b)], reverse=True)
    return (la + 0.05) / (lb + 0.05)

def reach(L, C, h, bg, target, dark):
    """Moves lightness away from the background until the contrast target is met."""
    step = 0.005 if dark else -0.005
    c = color(L, C, h)
    while contrast(c, bg) < target and 0.02 < L < 0.98:
        L += step
        c = color(L, C, h)
    return c

# Semantic hues in OKLCH degrees: red, green, yellow, blue, magenta, cyan.
HUES = dict(red=25, green=148, yellow=88, blue=258, magenta=328, cyan=205)

def theme(name, bg, fg, accent_h, chroma, shift=0, accent_c=None):
    """bg, fg: (L, C, h). chroma scales the ANSI colors; shift turns every hue a little."""
    dark = bg[0] < 0.5
    bgx, fgx = color(*bg), color(*fg)
    base = 0.72 if dark else 0.52       # starting lightness of normal colors
    bright = 0.82 if dark else 0.44     # bright colors sit further from the background
    names = ["red", "green", "yellow", "blue", "magenta", "cyan"]
    normal = [reach(base, chroma, HUES[n] + shift, bgx, 4.5, dark) for n in names]
    brights = [reach(bright, chroma * 0.85, HUES[n] + shift, bgx, 6.0, dark) for n in names]
    # Black stays dark and white stays light in both kinds, since programs rely on that.
    if dark:
        black, white, bwhite = color(bg[0] + 0.10, bg[1], bg[2]), color(fg[0] - 0.08, fg[1], fg[2]), fgx
    else:
        black, white, bwhite = color(fg[0] + 0.12, fg[1], fg[2]), color(bg[0] - 0.22, bg[1], bg[2]), color(bg[0] - 0.12, bg[1], bg[2])
    bblack = reach(bg[0] + (0.30 if dark else -0.30), bg[1], bg[2], bgx, 3.0, dark)
    ansi = [black] + normal + [white] + [bblack] + brights + [bwhite]
    accent = reach(0.70 if dark else 0.55, accent_c or chroma * 1.15, accent_h, bgx, 4.5, dark)
    # Selection: the background moved toward the accent, still readable under the foreground.
    sel_L = bg[0] + (0.16 if dark else -0.12)
    selection = color(sel_L, 0.06, accent_h)
    while contrast(selection, fgx) < 4.5:
        sel_L += -0.01 if dark else 0.01
        selection = color(sel_L, 0.06, accent_h)
    return dict(name=name, bg=bgx, fg=fgx, cursor=accent, selection=selection, accent=accent, ansi=ansi)

THEMES = [
    # name, background (L, C, h), foreground, accent hue, ANSI chroma, hue shift
    theme("Panely",            (0.205, 0.022, 300), (0.88, 0.020, 300), 305, 0.13),
    theme("Panely Light",      (0.975, 0.006, 300), (0.27, 0.030, 300), 290, 0.15),
    theme("Panely Harbor",     (0.215, 0.030, 245), (0.88, 0.020, 235), 200, 0.11, shift=-6),
    theme("Panely Ember",      (0.215, 0.018, 50),  (0.89, 0.025, 75),  55,  0.13, shift=6),
    theme("Panely Moss",       (0.225, 0.020, 150), (0.88, 0.025, 120), 140, 0.10, shift=4),
    theme("Panely Slate",      (0.235, 0.006, 260), (0.90, 0.005, 260), 255, 0.12),
    theme("Panely Midnight",   (0.145, 0.000, 0),   (0.93, 0.000, 0),   270, 0.15),
    theme("Panely Dune",       (0.955, 0.020, 80),  (0.30, 0.030, 60),  40,  0.13, shift=4),
    theme("Panely Glacier",    (0.965, 0.012, 230), (0.28, 0.035, 250), 235, 0.12, shift=-4),
    theme("Panely Paper",      (0.990, 0.000, 0),   (0.20, 0.000, 0),   265, 0.16),
]

def h(v): return f"0x{v:06X}"

if __name__ == "__main__":
    if "--report" in sys.argv:
        for t in THEMES:
            worst = min(contrast(c, t["bg"]) for c in t["ansi"][1:7] + t["ansi"][9:15])
            print(f'{t["name"]:18} bg {h(t["bg"])} fg {h(t["fg"])} fg/bg {contrast(t["fg"], t["bg"]):.1f} '
                  f'ansi min {worst:.1f} accent {contrast(t["accent"], t["bg"]):.1f} sel/fg {contrast(t["selection"], t["fg"]):.1f}')
        sys.exit()
    for t in THEMES:
        a = t["ansi"]
        print(f'        make("{t["name"]}", bg: {h(t["bg"])}, fg: {h(t["fg"])}, accent: {h(t["accent"])}, selection: {h(t["selection"])},')
        print(f'             ansi: [{", ".join(h(x) for x in a[:8])},')
        print(f'                    {", ".join(h(x) for x in a[8:])}]),')
