#!/usr/bin/env python3
"""Genera las letras libres con las que la app enseña textos de AutoCAD (necesita fontTools).

  dovexa_simplex.ttf  de src/simplex.lff (Roman Simplex de LibreCAD: Hershey y Rallaz;
                      dominio público + GPL v2 o posterior), con los signos que le faltan.
  dovexa_osifont.ttf  de src/osifont-lgpl3fe.ttf (osifont, LGPL v3 con excepción de fuente);
                      cambian su nombre y sus medidas verticales y se arreglan Ё, Э, з y ё,
                      defectuosas.
"""
import math
import re
import unicodedata
from pathlib import Path

from fontTools.fontBuilder import FontBuilder
from fontTools.pens.reverseContourPen import ReverseContourPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont
from fontTools.ttLib.tables._g_l_y_f import GlyphCoordinates

HERE = Path(__file__).resolve().parent
APP = HERE.parent.parent / 'app'
OUT = APP / 'assets' / 'fonts'
STAMP = 3_900_000_000  # fecha fija (segundos desde 1904): la salida no cambia sola

# La licencia de las letras Hershey obliga a que estos reconocimientos viajen con ellas.
HERSHEY = ('The Hershey Fonts were originally created by Dr. A. V. Hershey while working at the '
           'U. S. National Bureau of Standards. The format of the Font data in this distribution '
           'was originally created by James Hurt, Cognition, Inc., 900 Technology Park Drive, '
           'Billerica, MA 01821 (mit-eddie!ci-dandelion!hurt).')

UNIT = 80          # 9 unidades de LFF (una mayúscula) = 720 de 1000
RADIUS = 30        # medio grosor del trazo
SIDE = 1.5         # medio espacio entre letras, a cada lado
SPACING, SPACE = 3, 6.75
ASCENT, DESCENT = 928, 244  # las de Roboto: mismo interlineado que la letra del sistema


def arc(p, q, bulge):
    """Puntos (sin p) del arco de p a q; bulge = tan(ángulo / 4), positivo en antihorario."""
    dx, dy = q[0] - p[0], q[1] - p[1]
    k = (1 - bulge * bulge) / (4 * bulge)
    cx, cy = (p[0] + q[0]) / 2 - dy * k, (p[1] + q[1]) / 2 + dx * k
    r = math.hypot(p[0] - cx, p[1] - cy)
    start, sweep = math.atan2(p[1] - cy, p[0] - cx), 4 * math.atan(bulge)
    n = max(2, math.ceil(abs(sweep) / (math.pi / 8)))
    return [(cx + r * math.cos(start + sweep * i / n), cy + r * math.sin(start + sweep * i / n))
            for i in range(1, n + 1)]


def read_lff(path):
    """Código de carácter → trazos (listas de puntos)."""
    raw, code = {}, None
    for line in path.read_text(encoding='utf-8').splitlines():
        line = line.strip()
        if line.startswith('['):
            code = int(re.match(r'\[#?([0-9A-Fa-f]+)\]', line)[1], 16)
            raw[code] = []
        elif line and not line.startswith('#') and code is not None:
            raw[code].append(line)

    def strokes(code, seen=()):
        out = []
        for line in raw[code]:
            if line[0] == 'C':
                other = int(line[1:], 16)
                if other not in seen:
                    out += strokes(other, seen + (code,))
                continue
            points = []
            for vertex in line.split(';'):
                f = vertex.split(',')
                q = (float(f[0]), float(f[1]))
                if len(f) > 2 and points and float(f[2][1:]):
                    points += arc(points[-1], q, float(f[2][1:]))
                else:
                    points.append(q)
            out.append(points)
        return out

    return {c: strokes(c) for c in raw if c != 0xFFFD}


def right(strokes):
    return max(x for s in strokes for x, _ in s)


def left(strokes):
    return min(x for s in strokes for x, _ in s)


def top(strokes):
    return max(y for s in strokes for _, y in s)


def moved(strokes, dx=0.0, dy=0.0, k=1.0):
    return [[(x * k + dx, y * k + dy) for x, y in s] for s in strokes]


def dot(x, y, r=.2):
    return [(x - r, y), (x, y + r), (x + r, y), (x, y - r), (x - r, y)]


# Signos que van encima: x respecto al centro de la letra, y de 0 (abajo) a 1 (arriba).
ABOVE = {
    '̀': [[(-.9, 1), (.9, 0)]],
    '́': [[(-.9, 0), (.9, 1)]],
    '̂': [[(-1.25, 0), (0, 1), (1.25, 0)]],
    '̃': [[(-1.6, .15), (-1.1, .75), (-.5, .85), (.5, .25), (1.1, .35), (1.6, .95)]],
    '̄': [[(-1.4, .5), (1.4, .5)]],
    '̆': [[(-1.25, 1), (-.8, .3), (0, 0), (.8, .3), (1.25, 1)]],
    '̇': [dot(0, .5)],
    '̈': [dot(-1.2, .5), dot(1.2, .5)],
    '̊': [[(.8 * math.cos(i * math.pi / 8), .5 + .5 * math.sin(i * math.pi / 8)) for i in range(17)]],
    '̋': [[(-1.4, 0), (-.4, 1)], [(.4, 0), (1.4, 1)]],
    '̌': [[(-1.25, 1), (0, 0), (1.25, 1)]],
}


def complete(g):
    """Añade lo que un plano usa y la letra original no trae."""
    def add(char, strokes, advance=None):
        code = ord(char)
        if code not in g:
            g[code] = strokes
            if advance is not None:
                advances[code] = advance

    advances = {}
    O, o = g[ord('O')], g[ord('o')]
    add('Ø', O + [[(0, -.3), (right(O), 9.3)]])
    add('ø', o + [[(0, -.4), (right(o), 6.4)]])
    add('×', [[(.5, 1.5), (5.5, 6.5)], [(.5, 6.5), (5.5, 1.5)]])
    add('÷', [[(0, 4), (6, 4)], dot(3, 6), dot(3, 2)])
    add('·', [dot(.5, 4)])
    for char, digit in zip('¹²³', '123'):
        add(char, moved(g[ord(digit)], dy=4.05, k=.55))
    for char in 'µμ':
        add(char, g[ord('u')] + [[(0, 6), (0, -3)]])
    C = moved(g[ord('C')], dx=1)
    add('€', C + [[(0, 5.5), (4.5, 5.5)], [(0, 3.5), (4.5, 3.5)]])
    q = g[ord('?')]
    add('¿', [[(right(q) - x, 6 - y) for x, y in s] for s in q])
    for char, up, down in (('½', '1', '2'), ('¼', '1', '4'), ('¾', '3', '4')):
        add(char, moved(g[ord(up)], dy=4.5, k=.5) + [[(1.5, 0), (6.5, 9)]]
            + moved(g[ord(down)], dx=5, k=.5))
    L, l = g[ord('L')], g[ord('l')]
    add('Ł', moved(L, dx=1) + [[(0, 3.5), (3.5, 5.8)]], right(L) + 1)
    add('ł', moved(l, dx=1.5) + [[(0, 3.5), (3, 5.8)]], right(l) + 3)
    add('ß', [[(0, 0), (0, 7.5), (.9, 9), (2.8, 9), (3.8, 8), (3.8, 6.4), (2, 5), (3.6, 4.4),
               (4.6, 3), (4.6, 1.3), (3.3, 0), (1.6, 0)]])
    for char, base in zip('‘’“”–—', '\'\'""--'):
        add(char, g[ord(base)])
    # Con apóstrofo en vez de carón.
    for char, base in zip('ďťľĽ', 'dtlL'):
        s = g[ord(base)]
        x = right(s) + (1.2 if base != 'L' else -2.5)
        add(char, s + [[(x + .4, 9), (x, 7.3)]], max(right(s), x + .4))

    dotless = {c: [s for s in g[ord(c)] if max(y for _, y in s) <= 6.01] for c in 'ij'}
    add('ı', dotless['i'], right(g[ord('i')]))
    for code in range(0xC0, 0x180):
        char = chr(code)
        parts = unicodedata.normalize('NFD', char)
        if code in g or len(parts) < 2 or ord(parts[0]) not in g or char == 'ģ':
            continue
        base, marks = parts[0], parts[1:]
        if not all(m in ABOVE or m in '̧̨' for m in marks):
            continue
        strokes = dotless.get(base) if any(m in ABOVE for m in marks) else None
        strokes = list(strokes or g[ord(base)])
        advance = right(g[ord(base)])
        centre = (left(strokes) + right(strokes)) / 2
        for m in marks:
            if m in ABOVE:
                high = top(strokes) > 7
                y, h = (max(top(strokes), 9) + .8, 1.2) if high else (7.3, 1.7)
                strokes += [[(centre + x, y + k * h) for x, k in s] for s in ABOVE[m]]
            elif m == '̧':
                start = (centre - .2, -2.14)
                strokes.append([start] + arc(start, (centre + .8, 0), .6))
            else:
                x = right(strokes) - (.2 if base in 'aAEIiUu' else .8)
                strokes.append([(x, 0), (x - .9, -.9), (x - .9, -1.7), (x - .1, -2.2), (x + .4, -2)])
        g[code] = strokes
        advances[code] = advance
    return advances


def capsule(pen, a, b):
    """Un tramo de trazo con las puntas redondas, en sentido horario."""
    d = math.atan2(b[1] - a[1], b[0] - a[0]) if a != b else 0.0

    def at(p, turn, r=RADIUS):
        return round(p[0] + r * math.cos(d + turn)), round(p[1] + r * math.sin(d + turn))

    far = RADIUS * math.sqrt(2)
    q = math.pi / 4
    pen.moveTo(at(a, 2 * q))
    pen.lineTo(at(b, 2 * q))
    pen.qCurveTo(at(b, q, far), at(b, 0))
    pen.qCurveTo(at(b, -q, far), at(b, -2 * q))
    pen.lineTo(at(a, -2 * q))
    pen.qCurveTo(at(a, -3 * q, far), at(a, -4 * q))
    pen.qCurveTo(at(a, 3 * q, far), at(a, 2 * q))
    pen.closePath()


def outline(strokes):
    pen = TTGlyphPen(None)
    for s in strokes:
        points = [((x + SIDE) * UNIT, y * UNIT) for x, y in s]
        pairs = [(a, b) for a, b in zip(points, points[1:]) if a != b]
        for a, b in pairs or [(points[0], points[0])]:
            capsule(pen, a, b)
    return pen.glyph()


def simplex():
    g = read_lff(HERE / 'src' / 'simplex.lff')
    advances = complete(g)
    blank = TTGlyphPen(None).glyph()
    glyphs = {'.notdef': blank, 'space': blank}
    widths = {'.notdef': round(SPACE * UNIT), 'space': round(SPACE * UNIT)}
    cmap = {0x20: 'space', 0xA0: 'space'}
    for code in sorted(g):
        name = 'uni%04X' % code
        glyphs[name] = outline(g[code])
        widths[name] = round((advances.get(code, right(g[code])) + SPACING) * UNIT)
        cmap[code] = name
    fb = FontBuilder(1000, isTTF=True)
    fb.setupGlyphOrder(list(glyphs))
    fb.setupCharacterMap(cmap)
    fb.setupGlyf(glyphs)
    glyf = fb.font['glyf']
    fb.setupHorizontalMetrics({n: (widths[n], getattr(glyf[n], 'xMin', 0)) for n in glyphs})
    fb.setupHorizontalHeader(ascent=ASCENT, descent=-DESCENT)
    fb.setupNameTable({
        'familyName': 'Dovexa Simplex',
        'styleName': 'Regular',
        'copyright': 'Hershey fonts (basic Latin); Rallaz (Latin 1 and Extended A, LibreCAD). '
                     'Converted to TrueType and completed for Dovexa, 2026-11-29.',
        'description': HERSHEY,
        'licenseDescription': 'Public domain + GNU GPL version 2 or later.',
    })
    fb.setupOS2(sTypoAscender=ASCENT, sTypoDescender=-DESCENT, sTypoLineGap=0,
                usWinAscent=1000, usWinDescent=300, sCapHeight=720, sxHeight=480)
    fb.setupPost()
    fb.font['head'].created = fb.font['head'].modified = STAMP
    fb.font.recalcTimestamp = False
    fb.save(OUT / 'dovexa_simplex.ttf')
    extras = ''.join(chr(c) for c in sorted(cmap) if c > 126)
    (APP / 'lib' / 'model' / 'simplex_chars.dart').write_text(
        '// Generado por tools/fonts/make_fonts.py: no editar.\n\n'
        '/// Caracteres que la letra dovexa_simplex tiene además de los del ASCII.\n'
        'const simplexExtras =\n%s;\n' % dart_string(extras), encoding='utf-8')
    print('dovexa_simplex.ttf:', len(cmap), 'caracteres')


def dart_string(s):
    """Con los códigos escritos: no es un texto que leer (ni que traducir)."""
    rows = [''.join('\\u{%X}' % ord(c) for c in s[i:i + 12]) for i in range(0, len(s), 12)]
    return '\n'.join("    '%s'" % row for row in rows)


def repair_cyrillic(f):
    """Defectos del original: Ё y ё traen un rectángulo macizo que las tapa (su primer
    contorno), Э es solo ese rectángulo y з es más alta que las demás minúsculas."""
    glyf, hmtx = f['glyf'], f['hmtx']
    for name in ('uni0401', 'uni0451'):
        glyph = glyf[name]
        cut = glyph.endPtsOfContours[0] + 1
        assert cut == 4, name
        glyph.coordinates = GlyphCoordinates(glyph.coordinates[cut:])
        glyph.flags = glyph.flags[cut:]
        glyph.endPtsOfContours = [e - cut for e in glyph.endPtsOfContours[1:]]
        glyph.numberOfContours -= 1

    def redraw(name, source, matrix):
        pen = TTGlyphPen(None)
        out = ReverseContourPen(pen) if matrix[0] < 0 else pen
        shapes = f.getGlyphSet()
        shapes[source].draw(TransformPen(out, matrix))
        glyf[name] = pen.glyph()

    cmap = f.getBestCmap()
    ye, ze = cmap[0x404], cmap[0x437]
    # Э es la Є mirando al otro lado.
    glyf[ye].recalcBounds(glyf)
    redraw('uni042D', ye, (-1, 0, 0, 1, glyf[ye].xMin + glyf[ye].xMax, 0))
    hmtx['uni042D'] = hmtx[ye]
    redraw(ze, ze, (1, 0, 0, glyf[cmap[0x435]].yMax / glyf[ze].yMax, 0, 0))
    for name in ('uni0401', 'uni0451', 'uni042D', ze):
        glyf[name].recalcBounds(glyf)
        hmtx[name] = (hmtx[name][0], glyf[name].xMin)


def osifont():
    f = TTFont(HERE / 'src' / 'osifont-lgpl3fe.ttf', recalcTimestamp=False)
    # Su interlineado de origen es 1,66 cuerpos; se iguala al de la letra del sistema a la
    # misma altura de mayúscula (1515 de 2048).
    k = 1515 / 2048 / .72
    up, down = round(ASCENT / 1000 * k * 2048), round(DESCENT / 1000 * k * 2048)
    f['hhea'].ascent, f['hhea'].descent, f['hhea'].lineGap = up, -down, 0
    os2 = f['OS/2']
    os2.sTypoAscender, os2.sTypoDescender, os2.sTypoLineGap = up, -down, 0
    repair_cyrillic(f)
    # Modificada: se marca y no se presenta con el nombre de la original.
    for r in f['name'].names:
        new = {1: 'Dovexa Osifont', 4: 'Dovexa Osifont', 6: 'DovexaOsifont'}.get(r.nameID)
        if new:
            r.string = new
    f['name'].setName('Modified from osifont for Dovexa on 2026-11-29: name; vertical metrics; '
                      'glyphs U+0401, U+042D, U+0437 and U+0451 repaired.', 10, 3, 1, 0x409)
    f.save(OUT / 'dovexa_osifont.ttf')
    print('dovexa_osifont.ttf: ascenso', up, 'descenso', down)


if __name__ == '__main__':
    OUT.mkdir(parents=True, exist_ok=True)
    simplex()
    osifont()
