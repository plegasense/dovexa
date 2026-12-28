#!/usr/bin/env python3
"""Genera los archivos de ejemplo que van dentro de la app (app/assets/samples/): la pieza de Dovexa
en un archivo de cada tipo. Todo se crea desde cero aquí: no hay nada de terceros.
STEP y STL salen de core/tools/make_samples_step.cpp (Open CASCADE para Mac, ya compilado en third_party)."""
import glob, math, os, random, struct, subprocess, sys, tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..'))
OUT = os.path.join(ROOT, 'app', 'assets', 'samples')
os.makedirs(OUT, exist_ok=True)
H = 62.0                                  # semilado
CORNERS = [(-44, -44), (44, -44), (44, 44), (-44, 44)]


def save(name, text):
    open(os.path.join(OUT, name), 'w', encoding='utf-8').write(text)


# ---- STEP y STL
def cad():
    occt = os.path.join(ROOT, 'third_party', '_install', 'occt-macos')
    libs = glob.glob(os.path.join(occt, 'lib', 'libTK*.a'))
    with tempfile.TemporaryDirectory() as tmp:
        exe = os.path.join(tmp, 'make_samples_step')
        # Las bibliotecas estáticas se repiten para resolver las dependencias entre ellas.
        subprocess.check_call(['clang++', '-std=c++17', '-O1', os.path.join(ROOT, 'core', 'tools', 'make_samples_step.cpp'),
                               '-I', os.path.join(occt, 'include', 'opencascade'), '-o', exe, *libs, *libs,
                               '-framework', 'Foundation', '-framework', 'AppKit', '-framework', 'IOKit'])
        subprocess.check_call([exe, OUT])
    # Sin fecha ni ruta en la cabecera STEP.
    p = os.path.join(OUT, 'dovexa.step')
    lines = open(p).read().split('\n')
    for i, l in enumerate(lines):
        if l.startswith('FILE_NAME('):
            j = i
            while not lines[j].rstrip().endswith(';'):
                j += 1
            lines[i:j + 1] = ["FILE_NAME('dovexa.step','2026-01-01T00:00:00',('Plegasense'),(''),'','Dovexa','');"]
            break
    save('dovexa.step', '\n'.join(lines))


# ---- DXF: planta y alzado, en capas, con cotas (el dibujo de cada cota va en su bloque, como en AutoCAD)
def dxf(rev=False):
    def pair(*kv):
        return [str(v) for v in kv]

    def line(layer, a, b):
        return pair(0, 'LINE', 8, layer, 10, a[0], 20, a[1], 30, 0, 11, b[0], 21, b[1], 31, 0)

    def circle(layer, c, r):
        return pair(0, 'CIRCLE', 8, layer, 10, c[0], 20, c[1], 30, 0, 40, r)

    def rect(layer, x0, y0, x1, y1):
        e = pair(0, 'LWPOLYLINE', 8, layer, 90, 4, 70, 1)
        for x, y in ((x0, y0), (x1, y0), (x1, y1), (x0, y1)):
            e += pair(10, x, 20, y)
        return e

    def text(layer, x, y, h, s, rot=0):
        return pair(0, 'TEXT', 8, layer, 10, x, 20, y, 30, 0, 40, h, 1, s, 50, rot, 72, 1, 11, x, 21, y, 31, 0)

    blocks, ents = [], []

    def dim(p1, p2, off, label=None, shift=0):
        """Cota lineal alineada con un eje: p1 y p2 son los puntos medidos y off la línea de cota."""
        n = len(blocks) + 1
        name = '*D%d' % n
        hor = abs(p2[1] - p1[1]) < 1e-9
        a = (p1[0], off) if hor else (off, p1[1])
        b = (p2[0], off) if hor else (off, p2[1])
        value = abs(p2[0] - p1[0]) if hor else abs(p2[1] - p1[1])
        s = label or ('%g' % value)
        g = line('DIMENSIONS', p1, a) + line('DIMENSIONS', p2, b) + line('DIMENSIONS', a, b)
        for tip, other in ((a, b), (b, a)):
            d = math.hypot(other[0] - tip[0], other[1] - tip[1])
            ux, uy = (other[0] - tip[0]) / d, (other[1] - tip[1]) / d
            q = (tip[0] + 4 * ux - 1.1 * uy, tip[1] + 4 * uy + 1.1 * ux)
            r = (tip[0] + 4 * ux + 1.1 * uy, tip[1] + 4 * uy - 1.1 * ux)
            g += pair(0, 'SOLID', 8, 'DIMENSIONS', 10, tip[0], 20, tip[1], 11, q[0], 21, q[1],
                      12, r[0], 22, r[1], 13, r[0], 23, r[1])
        mid = ((a[0] + b[0]) / 2, (a[1] + b[1]) / 2)
        at = (mid[0] + shift, mid[1] + 2) if hor else (mid[0] - 2, mid[1])
        g += text('DIMENSIONS', at[0], at[1], 5, s, 0 if hor else 90)
        blocks.append(pair(0, 'BLOCK', 8, '0', 2, name, 70, 1, 10, 0, 20, 0, 30, 0) + g + pair(0, 'ENDBLK', 8, '0'))
        ents.extend(pair(0, 'DIMENSION', 8, 'DIMENSIONS', 2, name, 10, b[0], 20, b[1], 30, 0, 11, at[0], 21, at[1], 31, 0,
                         70, 32, 1, s, 42, value, 13, p1[0], 23, p1[1], 33, 0, 14, p2[0], 24, p2[1], 34, 0,
                         50, 0 if hor else 90))

    # Planta (centrada en el origen)
    ents += rect('OUTLINE', -H, -H, H, H)
    hole = 18 if rev else 16  # revisión B: taladro central de 36 en vez de 32
    ents += circle('HOLES', (0, 0), hole)
    for c in CORNERS:
        if not (rev and c == (44, 44)):  # revisión B: sin el taladro de una esquina
            ents += circle('HOLES', c, 6)
        ents += circle('CONSTRUCTION', c, 10)
        ents += line('CENTER', (c[0] - 13, c[1]), (c[0] + 13, c[1])) + line('CENTER', (c[0], c[1] - 13), (c[0], c[1] + 13))
    ents += line('CENTER', (-70, 0), (70, 0)) + line('CENTER', (0, -70), (0, 70))
    ents += circle('CONSTRUCTION', (0, 0), 30)
    dim((-H, H), (H, H), H + 16)
    dim((-44, -44), (44, -44), -H - 12, shift=8)  # el eje no cruza el número
    dim((-H, -H), (-H, H), -H - 16)
    dim((-hole, 0), (hole, 0), 38, '%%c' + str(2 * hole), shift=8)  # por encima del círculo de 60
    # Alzado despiezado, a la derecha: los tres cuerpos separados (así cada uno es un contorno limpio)
    x = 190.0
    for y0, y1, holes in ((-60, -36, ((0, 16, 0, 24), (-44, 6, 0, 24), (44, 6, 0, 24))),
                          (-26, 26, ((0, 30, 0, 52), (-44, 6, 0, 52), (44, 6, 0, 52))),
                          (36, 60, ((0, 16, 0, 24), (-44, 6, 0, 16), (44, 6, 0, 16), (-44, 10, 16, 24), (44, 10, 16, 24)))):
        ents += rect('OUTLINE', x - H, y0, x + H, y1)
        for dx, r, z0, z1 in holes:
            for s in (-1, 1):
                ents += line('CONSTRUCTION', (x + dx + s * r, y0 + z0), (x + dx + s * r, y0 + z1))
    ents += line('CENTER', (x, -68), (x, 68))
    dim((x - H, -60), (x + H, -60), -76)
    dim((x + H, -60), (x + H, -36), x + H + 14)
    dim((x + H, -26), (x + H, 26), x + H + 14)
    dim((x + H, 36), (x + H, 60), x + H + 14)
    ents += text('TEXT', 0, -100, 8, 'DOVEXA - TOP' + (' REV B' if rev else '')) + text('TEXT', x, -100, 8, 'DOVEXA - FRONT')

    layers = (('OUTLINE', 7), ('HOLES', 4), ('CONSTRUCTION', 8), ('CENTER', 1), ('DIMENSIONS', 3), ('TEXT', 30))
    o = pair(0, 'SECTION', 2, 'HEADER', 9, '$ACADVER', 1, 'AC1015', 9, '$INSUNITS', 70, 4, 0, 'ENDSEC')
    o += pair(0, 'SECTION', 2, 'TABLES', 0, 'TABLE', 2, 'LAYER')
    for name, color in layers:
        o += pair(0, 'LAYER', 2, name, 70, 0, 62, color, 6, 'CONTINUOUS')
    o += pair(0, 'ENDTAB', 0, 'ENDSEC', 0, 'SECTION', 2, 'BLOCKS')
    for b in blocks:
        o += b
    o += pair(0, 'ENDSEC', 0, 'SECTION', 2, 'ENTITIES') + ents + pair(0, 'ENDSEC', 0, 'EOF')
    save('dovexa_b.dxf' if rev else 'dovexa.dxf', '\n'.join(o) + '\n')


# ---- SVG para corte: las dos tapas de la pieza como chapas; rojo = corte, azul = grabado
def svg():
    def plate(x0):
        o = ['<rect x="%g" y="10" width="124" height="124" rx="6"/>' % x0]
        for dx, dy in CORNERS:
            o.append('<circle cx="%g" cy="%g" r="6"/>' % (x0 + 62 + dx, 72 + dy))
        return o

    # El logo: las caras superiores de los tres bloques, grabadas en la segunda chapa.
    logo = ['<path d="M216 %g l17.2 9.9 -17.2 9.9 -17.2 -9.9 Z"/>' % y for y in (40, 62, 84)]
    save('dovexa.svg', '\n'.join([
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<svg xmlns="http://www.w3.org/2000/svg" width="288mm" height="144mm" viewBox="0 0 288 144">',
        '<g id="cut" fill="none" stroke="#ff0000" stroke-width="0.2">', *plate(10), '<circle cx="72" cy="72" r="30"/>',
        *plate(154), '</g>',
        '<g id="engrave" fill="none" stroke="#0000ff" stroke-width="0.2">', *logo, '</g>', '</svg>', '']))


# ---- G-code: la pieza a escala 1:3 (41 x 41 x 33 mm), con un filamento por bloque
def gcode():
    lh, wd, fil, sc = 0.2, 0.45, 1.75, 1 / 3
    k = lh * wd / (math.pi * (fil / 2) ** 2)
    c = 100.0
    half = H * sc
    layers = int(round(100 * sc / lh))
    total_e = total_t = 0.0
    L = ['; generated by Dovexa samples (Plegasense)', '; filament_colour = #EAF3F4;#2F8F97;#FB923C', 'M140 S60', 'M104 S215',
         'M190 S60', 'M109 S215', 'G28', 'G21', 'G90', 'M83', 'G92 E0', 'T0']

    def seg(a, b, f):
        nonlocal total_e, total_t
        d = math.hypot(b[0] - a[0], b[1] - a[1])
        total_e += d * k
        total_t += d / (f / 60.0)
        L.append('G1 X%.2f Y%.2f E%.4f F%d' % (c + b[0], c + b[1], d * k, f))

    def go(p):
        L.append('G1 X%.2f Y%.2f F9000' % (c + p[0], c + p[1]))

    def square(s, f):
        pts = [(-s, -s), (s, -s), (s, s), (-s, s), (-s, -s)]
        go(pts[0])
        for a, b in zip(pts, pts[1:]):
            seg(a, b, f)

    def round_(cx, cy, r, f):
        nonlocal total_e, total_t
        go((cx + r, cy))
        d = 2 * math.pi * r
        total_e += d * k
        total_t += d / (f / 60.0)
        L.append('G3 X%.2f Y%.2f I%.3f J0 E%.4f F%d' % (c + cx + r, c + cy, -r, d * k, f))

    tool = 0
    for n in range(layers):
        z = lh * (n + 1)
        zr = z / sc - 0.01                # altura en la pieza a tamaño real
        block = 0 if zr <= 24 else (1 if zr <= 76 else 2)
        L += [';LAYER_CHANGE', ';Z:%.2f' % z, ';HEIGHT:%.2f' % lh, 'G1 Z%.2f F720' % z]
        if block != tool:
            tool = block
            L.append('T%d' % tool)
        bore = (30 if block == 1 else 16) * sc
        holes = [(x * sc, y * sc, (10 if zr > 92 else 6) * sc) for x, y in CORNERS]
        L.append(';TYPE:External perimeter')
        square(half - wd / 2, 1800 if n else 1200)
        round_(0, 0, bore + wd / 2, 1800)
        for x, y, r in holes:
            round_(x, y, r + wd / 2, 1200)
        L.append(';TYPE:Perimeter')
        square(half - wd * 1.5, 2400)
        bounds = {0, 24, 76, 100}
        solid = any(abs(zr - b) < 0.8 / sc for b in bounds)
        L.append(';TYPE:%s' % ('Solid infill' if solid else 'Internal infill'))
        step = wd if solid else 3.0
        cuts = [(0, 0, bore + wd)] + [(x, y, r + wd) for x, y, r in holes]
        lim = half - wd * 2
        v, flip, swap = -lim + step / 2, False, n % 2 == 1
        while v < lim:
            spans = [(-lim, lim)]
            for x, y, r in cuts:
                cu, cv = (y, x) if swap else (x, y)
                if abs(v - cv) < r:
                    w = math.sqrt(r * r - (v - cv) ** 2)
                    spans = [s for a, b in spans for s in ((a, min(b, cu - w)), (max(a, cu + w), b)) if s[1] - s[0] > 0.3]
            if flip:
                spans = [(b, a) for a, b in reversed(spans)]
            for a, b in spans:
                p, q = ((v, a), (v, b)) if swap else ((a, v), (b, v))
                go(p)
                seg(p, q, 3600)
            v += step
            flip = not flip
    L += ['G1 Z%.2f F720' % (100 * sc + 10), 'M104 S0', 'M140 S0', 'M84']
    grams = total_e * math.pi * (fil / 2) ** 2 / 1000 * 1.24
    mins = int(total_t // 60) + 6
    L += ['; filament used [mm] = %.2f' % total_e, '; filament used [g] = %.2f' % grams,
          '; estimated printing time (normal mode) = %dh %dm 0s' % (mins // 60, mins % 60), '; layer_height = 0.2',
          '; filament_diameter = 1.75', '; nozzle_diameter = 0.4', '']
    save('dovexa.gcode', '\n'.join(L))


# ---- NC: fresado de la tapa (124 x 124 x 24 mm); cero en el centro de la cara superior
def nc(rev=False):
    L = ['(Dovexa sample - cap plate 124 x 124 x 24)', '(T1 D=10 flat end mill)', 'G21 G90 G17', 'T1 M6 (D=10 FLAT END MILL)',
         'S10000 M3', 'G0 Z10']

    def helix(x, y, r, tool_r, z0, z1, pitch=3.0):
        o = r - tool_r
        L.extend(['G0 X%.3f Y%.3f' % (x + o, y), 'G1 Z%.3f F300' % z0])
        z = z0
        while z > z1 + 1e-9:
            z = max(z - pitch, z1)
            L.append('G3 X%.3f Y%.3f Z%.3f I%.3f J0 F500' % (x + o, y, z, -o))
        L.extend(['G3 X%.3f Y%.3f I%.3f J0' % (x + o, y, -o), 'G0 Z5'])

    L.append('(central bore)')
    helix(0, 0, 18 if rev else 16, 5, 0, -25)
    L.append('(counterbores and holes)')
    for x, y in CORNERS[:3] if rev else CORNERS:
        helix(x, y, 10, 5, 0, -8, 2)
        helix(x, y, 6, 5, -8, -25, 2)
    L.append('(outline)')
    s, r = H + 5, 5  # centro de la fresa por fuera del contorno
    L.extend(['G0 X%.3f Y%.3f' % (-s - 8, -H), 'G0 Z2'])
    for i in range(1, 6):
        L.extend(['G0 X%.3f Y%.3f' % (-s - 8, -H), 'G1 Z%.3f F300' % (-5 * i), 'G1 X%.3f Y%.3f F800' % (-s, -H),
                  'G1 X%.3f Y%.3f' % (-s, H), 'G2 X%.3f Y%.3f I%.3f J0' % (-H, s, r),
                  'G1 X%.3f Y%.3f' % (H, s), 'G2 X%.3f Y%.3f I0 J%.3f' % (s, H, -r),
                  'G1 X%.3f Y%.3f' % (s, -H), 'G2 X%.3f Y%.3f I%.3f J0' % (H, -s, -r),
                  'G1 X%.3f Y%.3f' % (-H, -s), 'G2 X%.3f Y%.3f I0 J%.3f' % (-s, -H, r), 'G0 Z2'])
    L.extend(['G0 Z25', 'M5', 'M30', ''])
    save('dovexa_b.nc' if rev else 'dovexa.nc', '\n'.join(L))


# ---- PLY: nube de puntos en color tomada de la superficie de la malla
def ply(count=40000):
    random.seed(7)
    data = open(os.path.join(OUT, 'dovexa.stl'), 'rb').read()
    tris, areas = [], []
    for i in range(struct.unpack_from('<I', data, 80)[0]):
        v = struct.unpack_from('<9f', data, 84 + 50 * i + 12)
        a, b, c = v[0:3], v[3:6], v[6:9]
        u = [b[j] - a[j] for j in range(3)]
        w = [c[j] - a[j] for j in range(3)]
        n = (u[1] * w[2] - u[2] * w[1], u[2] * w[0] - u[0] * w[2], u[0] * w[1] - u[1] * w[0])
        tris.append((a, u, w))
        areas.append(math.sqrt(sum(x * x for x in n)) / 2)
    out = bytearray()
    for a, u, w in random.choices(tris, weights=areas, k=count):
        s, t = random.random(), random.random()
        if s + t > 1:
            s, t = 1 - s, 1 - t
        p = [a[j] + s * u[j] + t * w[j] + random.gauss(0, 0.15) for j in range(3)]
        col = (0xEA, 0xF3, 0xF4) if p[2] < 24 else ((0x2F, 0x8F, 0x97) if p[2] < 76 else (0xFB, 0x92, 0x3C))
        shade = random.uniform(0.85, 1.0)
        out += struct.pack('<3f3B', *p, *(int(x * shade) for x in col))
    head = ('ply\nformat binary_little_endian 1.0\ncomment Dovexa sample\nelement vertex %d\n'
            'property float x\nproperty float y\nproperty float z\n'
            'property uchar red\nproperty uchar green\nproperty uchar blue\nend_header\n' % count)
    open(os.path.join(OUT, 'dovexa.ply'), 'wb').write(head.encode() + out)


# ---- Variantes B para probar Comparar (A es el ejemplo de siempre)
def variants():
    d = bytearray(open(os.path.join(OUT, 'dovexa.stl'), 'rb').read())
    for i in range(struct.unpack('<I', d[80:84])[0]):
        o = 84 + i * 50
        v = list(struct.unpack('<12f', d[o:o + 48]))
        if all(v[3 + 3 * k + 2] >= 76 - 1e-3 for k in range(3)):  # la tapa, 6 mm más alta
            for k in range(3):
                v[3 + 3 * k + 2] += 6
            d[o:o + 48] = struct.pack('<12f', *v)
    open(os.path.join(OUT, 'dovexa_b.stl'), 'wb').write(d)
    dxf(True)
    nc(True)


if len(sys.argv) > 1:
    for n in sys.argv[1:]:
        globals()[n]()
else:
    for f in (cad, dxf, svg, gcode, nc, ply, variants):
        f()
for n in sorted(os.listdir(OUT)):
    print('%-14s %6.0f KB' % (n, os.path.getsize(os.path.join(OUT, n)) / 1024))
