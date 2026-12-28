import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../l10n/l10n.dart';
import '../model/unit_system.dart';
import '../model/units.dart';
import 'theme.dart';

/// Lo sube «Ver el tutorial» (Ajustes) para que la pantalla principal lo repita.
final tutorialReplay = ValueNotifier<int>(0);

/// Bienvenida de la primera vez: la pieza del logo pasa por nube de puntos, malla,
/// sólido, plano y capas de máquina. Tocar avanza, arrastrar gira.
class Welcome extends StatefulWidget {
  const Welcome({super.key, required this.onDone, required this.onOpen, required this.onSample});

  final VoidCallback onDone;
  final VoidCallback onOpen;
  final VoidCallback onSample;

  @override
  State<Welcome> createState() => _WelcomeState();
}

enum _Rep { cloud, mesh, solid, draw, print, compare }

/// Representación, separación de bloques, giro, cabeceo (grados) y duración (s).
const _scenes = <(_Rep, double, double, double, double)>[
  (_Rep.cloud, 46, 45, 35, 3.6),
  (_Rep.mesh, 46, 62, 28, 3.4),
  (_Rep.solid, 46, 35, 30, 4.4),
  (_Rep.draw, 30, 0, 0, 4),
  (_Rep.print, 0, 45, 30, 4.4),
  (_Rep.compare, 0, 0, 0, 4.4),
  (_Rep.solid, 46, 45, 35.26, double.infinity),
];

(String, String, String) _words(int i) => switch (i) {
      0 => (tr('Del escaneo…'), tr('Nubes de puntos, millones de ellos a todo color'), 'LAS LAZ E57 PLY PCD XYZ'),
      1 => (tr('…a la malla'), tr('Mallas para imprimir o revisar'), 'STL OBJ 3MF glTF PLY VRML X3D'),
      2 => (tr('…a la pieza CAD'), tr('Despieza, mide y secciona ensamblajes'), 'STEP IGES BREP STPZ'),
      3 => (tr('…al plano'), tr('Capas, cotas y PDF desde el móvil'), 'DWG DXF SVG HPGL PLT'),
      4 => (tr('…y a la máquina'), tr('Recorre la fabricación capa a capa'), 'G-code BGCODE NC NGC TAP'),
      5 => (tr('…y a comparar'), tr('Pon dos archivos juntos y ve solo lo que cambia'), 'DXF DWG STL STEP G-code NC'),
      _ => ('Dovexa', tr('Ábrelo todo. Tus archivos no salen del dispositivo.'), ''),
    };

class _Cam {
  const _Cam(this.yaw, this.pitch, this.gap);
  final double yaw, pitch, gap;
}

double _clamp(double v) => v.clamp(0.0, 1.0);
double _ease(double v) => Curves.easeInOutCubic.transform(_clamp(v));
double _lerp(double a, double b, double k) => a + (b - a) * k;

class _WelcomeState extends State<Welcome> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final _tick = ValueNotifier<int>(0);
  int _i = 0;
  int? _prev;
  double _t = 0, _drag = 0;
  bool _dragging = false;
  Duration _last = Duration.zero;
  _Cam _from = const _Cam(45, 35, 46);
  _Cam _cam = const _Cam(45, 35, 46);

  /// Alto del pie: el dibujo se encoge y sube para no quedar debajo en pantallas bajas.
  final _capKey = GlobalKey();
  double _capH = 0;

  /// «Quitar animaciones»: cada escena quieta. Con lector de pantalla, no avanza sola.
  bool _still = false, _manual = false;

  /// Instante en el que todas las escenas ya han terminado de moverse.
  static const _done = 3.5;

  bool get _end => _i == _scenes.length - 1;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_frame)..start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    _manual = _still || MediaQuery.accessibleNavigationOf(context);
    _wake();
  }

  /// Quieta, el reloj se para; cualquier cambio lo vuelve a poner en marcha un momento.
  void _wake() {
    if (_ticker.isActive) return;
    _last = Duration.zero;
    _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _tick.dispose();
    super.dispose();
  }

  void _frame(Duration now) {
    final dt = math.min(0.05, (now - _last).inMicroseconds / 1e6);
    _last = now;
    final h = _capKey.currentContext?.size?.height;
    if (h != null) _capH = _capH == 0 || _still ? h : _capH + (h - _capH) * math.min(1, dt * 8);
    if (_still) {
      _t = _done;
    } else if (!_dragging) {
      _t += dt;
      if (_end && _t > 2) _drag += dt * 9;
      if (_t > _scenes[_i].$5 && !_manual) _go(_i + 1);
    }
    final s = _scenes[_i];
    final k = _ease(_t / 1.3);
    // La pieza CAD empieza entera y se despieza después del barrido.
    final gap = _i == 2 ? s.$2 * _ease((_t - 1.1) / 1.2) : _lerp(_from.gap, s.$2, k);
    _cam = _Cam(_lerp(_from.yaw, s.$3, k), _lerp(_from.pitch, s.$4, k), gap);
    _tick.value++;
    // Un segundo basta para medir el pie y dibujar; sin esto se redibuja sin parar.
    if (_still && !_dragging && now > const Duration(seconds: 1)) _ticker.stop();
  }

  void _go(int n) {
    _wake();
    final target = _scenes[n].$3;
    // Por el camino de giro más corto.
    final yaw = (_cam.yaw + _drag - target + 540) % 360 - 180 + target;
    setState(() {
      _prev = n == 0 ? null : _i;
      _from = _Cam(yaw, _cam.pitch, _cam.gap);
      _cam = _from;
      _drag = 0;
      _i = n;
      _t = _still ? _done : 0;
    });
  }

  Widget _canvas(bool wide) => Semantics(
        label: _end ? null : tr('Siguiente'),
        button: !_end,
        child: GestureDetector(
          excludeFromSemantics: _end, // sin esto queda un botón sin nombre a pantalla completa
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (!_end) _go(_i + 1);
          },
          onHorizontalDragStart: (_) {
            _dragging = true;
            _wake();
          },
          onHorizontalDragUpdate: (d) => _drag += d.delta.dx * 0.5,
          onHorizontalDragEnd: (_) => _dragging = false,
          onHorizontalDragCancel: () => _dragging = false,
          child: RepaintBoundary(
            child: CustomPaint(painter: _PiecePainter(this, wide), child: const SizedBox.expand()),
          ),
        ),
      );

  Widget _caption() {
    final (title, text, formats) = _words(_i);
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 350),
      // Primero se va el texto anterior y después entra el nuevo: sin superponerse.
      switchInCurve: const Interval(0.5, 1),
      switchOutCurve: const Interval(0.5, 1),
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: SlideTransition(position: Tween(begin: const Offset(0, 0.08), end: Offset.zero).animate(a), child: child),
      ),
      child: Column(
        key: ValueKey(_i),
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600, color: DT.text)),
          const SizedBox(height: 8),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 15, color: Color(0xFFB7CACD))),
          const SizedBox(height: 14),
          if (!_end)
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 62),
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final f in formats.split(' '))
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0x10FFFFFF),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: const Color(0x14FFFFFF)),
                      ),
                      child: Text(f, style: const TextStyle(fontSize: 12, color: DT.text)),
                    ),
                ],
              ),
            )
          else ...[
            SizedBox(
              width: double.infinity,
              height: 54,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: DT.orange,
                  foregroundColor: DT.ink,
                  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                onPressed: widget.onOpen,
                child: Text(tr('Abrir archivo')),
              ),
            ),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: DT.text),
              onPressed: widget.onSample,
              child: Text(tr('Probar con un ejemplo')),
            ),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: DT.muted),
              onPressed: () => _go(0),
              child: Text(tr('Ver otra vez')),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: DT.ink,
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, c) {
            final wide = c.maxWidth > c.maxHeight;
            if (_still) _wake(); // al girar el aparato cambia el alto del pie
            final caption = Center(
              heightFactor: wide ? null : 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: _caption()),
              ),
            );
            return Stack(
              children: [
                Positioned.fill(
                  child: wide
                      ? Row(
                          children: [
                            Expanded(child: _canvas(true)),
                            SizedBox(
                              width: math.min(420, c.maxWidth * 0.44),
                              child: SingleChildScrollView(
                                child: SizedBox(height: math.max(260, c.maxHeight), child: caption),
                              ),
                            ),
                          ],
                        )
                      : _canvas(false),
                ),
                if (!wide) Positioned(key: _capKey, left: 0, right: 0, bottom: 20, child: caption),
                Positioned(
                  left: 20,
                  right: 12,
                  top: 4,
                  child: Row(
                    children: [
                      Expanded(
                        // El lector de pantalla dice el paso, no el porcentaje de cada barra.
                        child: Semantics(
                          label: '${math.min(_i + 1, _scenes.length - 1)}/${_scenes.length - 1}',
                          excludeSemantics: true,
                          child: AnimatedBuilder(
                          animation: _tick,
                          builder: (_, _) => Row(
                            children: [
                              for (var n = 0; n < _scenes.length - 1; n++)
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: LinearProgressIndicator(
                                      minHeight: 3,
                                      borderRadius: BorderRadius.circular(2),
                                      backgroundColor: const Color(0x22FFFFFF),
                                      color: DT.orange,
                                      value: n < _i ? 1 : (n == _i ? _clamp(_t / _scenes[_i].$5) : 0),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          ),
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(foregroundColor: DT.muted),
                        onPressed: () => _end ? widget.onDone() : _go(_scenes.length - 1),
                        child: Text(_end ? tr('Cerrar') : tr('Saltar')),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

typedef _V = (double, double, double);

/// Cara de un bloque: normal, esquinas (u, v en -1..1; w de 0 a 1) y tono (claro, medio, oscuro).
class _Face {
  const _Face(this.n, this.c, this.tone);
  final _V n;
  final List<_V> c;
  final int tone;

  _V at(double u, double v) {
    double f(double a, double b, double d, double e) => _lerp(_lerp(a, b, u), _lerp(e, d, u), v);
    return (
      f(c[0].$1, c[1].$1, c[2].$1, c[3].$1),
      f(c[0].$2, c[1].$2, c[2].$2, c[3].$2),
      f(c[0].$3, c[1].$3, c[2].$3, c[3].$3),
    );
  }
}

const _faces = <_Face>[
  _Face((0, 0, 1), [(-1, -1, 1), (1, -1, 1), (1, 1, 1), (-1, 1, 1)], 0),
  _Face((0, 1, 0), [(-1, 1, 0), (1, 1, 0), (1, 1, 1), (-1, 1, 1)], 1),
  _Face((1, 0, 0), [(1, -1, 0), (1, 1, 0), (1, 1, 1), (1, -1, 1)], 2),
  _Face((0, -1, 0), [(-1, -1, 0), (1, -1, 0), (1, -1, 1), (-1, -1, 1)], 1),
  _Face((-1, 0, 0), [(-1, -1, 0), (-1, 1, 0), (-1, 1, 1), (-1, -1, 1)], 2),
];

/// Las mismas medidas que el logo: semilado y tramos de altura de los tres bloques.
const _h = 62.0;
const _boxes = [(0.0, 24.0), (24.0, 76.0), (76.0, 100.0)];
const _neu = [Color(0xFFEAF3F4), Color(0xFFB7CACD), Color(0xFF8DA5A9)];
const _org = [Color(0xFFFDBA74), Color(0xFFFB923C), Color(0xFFE8590C)];

double _rnd(double n) {
  final x = math.sin(n * 127.1 + 311.7) * 43758.5453;
  return x - x.floorToDouble();
}

typedef _Dot = ({int box, _Face face, _V c, _V r, double d});

final List<_Dot> _dots = [
  for (var b = 0; b < 3; b++)
    for (var fi = 0; fi < _faces.length; fi++)
      for (var k = 0; k < (fi == 0 ? 420 : (b == 1 ? 190 : 110)); k++)
        () {
          final s = (b * 7000 + fi * 1000 + k).toDouble();
          return (
            box: b,
            face: _faces[fi],
            c: _faces[fi].at(_rnd(s), _rnd(s + 0.5)),
            r: (_rnd(s + 1) - 0.5, _rnd(s + 2) - 0.5, _rnd(s + 3) - 0.5),
            d: _rnd(s + 4),
          );
        }(),
];

class _PiecePainter extends CustomPainter {
  _PiecePainter(this.s, this.wide) : super(repaint: s._tick);
  final _WelcomeState s;
  final bool wide;

  late Canvas g;
  late double w, ht, k, cy;
  late _Cam cam;

  /// Donde empieza el pie (en vertical va encima del lienzo, a 20 del borde).
  double get _floor => ht - s._capH - 24;

  Offset _proj(double x, double y, double z) {
    final a = (cam.yaw + s._drag) * math.pi / 180, p = cam.pitch * math.pi / 180;
    final xr = x * math.cos(a) - y * math.sin(a), yr = x * math.sin(a) + y * math.cos(a);
    final zz = z - (100 + 2 * cam.gap) / 2;
    return Offset(w / 2 + xr * k, cy + (yr * math.sin(p) - zz * math.cos(p)) * k);
  }

  bool _facing(_V n) {
    final a = (cam.yaw + s._drag) * math.pi / 180, p = cam.pitch * math.pi / 180;
    return (n.$1 * math.sin(a) + n.$2 * math.cos(a)) * math.cos(p) + n.$3 * math.sin(p) > 0.001;
  }

  double _z(int b, double v) => _lerp(_boxes[b].$1, _boxes[b].$2, v) + b * cam.gap;
  Offset _pt(int b, _V c) => _proj(c.$1 * _h, c.$2 * _h, _z(b, c.$3));
  Path _poly(List<Offset> p, [bool close = true]) => Path()..addPolygon(p, close);

  static Paint _fill(Color c) => Paint()..color = c;
  static Paint _line(Color c, double width) => Paint()
    ..color = c
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeJoin = StrokeJoin.round;

  void _dashed(Offset a, Offset b, List<double> pattern, Paint paint) {
    final len = (b - a).distance;
    if (len < 0.5) return;
    final u = (b - a) / len;
    var at = 0.0;
    for (var n = 0; at < len; n++) {
      final step = pattern[n % pattern.length];
      if (n.isEven) g.drawLine(a + u * at, a + u * math.min(len, at + step), paint);
      at += step;
    }
  }

  void _text(String text, Offset at, Color color, double size, {double alpha = 1, bool center = true, Color? back}) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: TextStyle(fontSize: size, fontWeight: FontWeight.w600, color: color.withValues(alpha: alpha))),
      textDirection: TextDirection.ltr,
    )..layout();
    final o = center ? at - Offset(tp.width / 2, tp.height / 2) : at - Offset(0, tp.height / 2);
    if (back != null) {
      g.drawRect(Rect.fromLTWH(o.dx - 7, o.dy - 2, tp.width + 14, tp.height + 4), _fill(back.withValues(alpha: alpha)));
    }
    tp.paint(g, o);
    tp.dispose();
  }

  /// Cota con flechas y rótulo.
  void _dim(Offset a, Offset b, String label, double alpha) {
    if (alpha <= 0) return;
    final c = DT.orange.withValues(alpha: alpha);
    g.drawLine(a, b, _line(c, 1.4));
    final an = math.atan2(b.dy - a.dy, b.dx - a.dx);
    for (final (q, r) in [(a, an), (b, an + math.pi)]) {
      g.drawPath(
        _poly([q, q + Offset(math.cos(r - 0.35), math.sin(r - 0.35)) * 9, q + Offset(math.cos(r + 0.35), math.sin(r + 0.35)) * 9]),
        _fill(c),
      );
    }
    _text(label, (a + b) / 2, DT.orangeSoft, 14, alpha: alpha, back: DT.ink);
  }

  void _cloud(double age) {
    final paint = Paint();
    final top = 100 + 2 * cam.gap;
    for (final q in _dots) {
      final e = _ease((age - q.d * 0.7) / 1.4);
      final z = _z(q.box, q.c.$3);
      final at = _proj(
        _lerp(q.r.$1 * 520, q.c.$1 * _h, e),
        _lerp(q.r.$2 * 520, q.c.$2 * _h, e),
        _lerp(top / 2 + q.r.$3 * 520, z, e),
      );
      paint.color = HSLColor.fromAHSL(
        (0.35 + 0.65 * e) * (_facing(q.face.n) ? 1 : 0.35),
        (190 - z / top * 165).clamp(0, 360),
        0.8,
        0.6 + q.d * 0.15,
      ).toColor();
      g.drawRect(Rect.fromCenter(center: at, width: 2.4, height: 2.4), paint);
    }
  }

  void _mesh() {
    for (var b = 0; b < 3; b++) {
      for (final f in _faces) {
        if (!_facing(f.n)) continue;
        const nu = 7;
        final nv = f.n.$3 != 0 ? 7 : (b == 1 ? 3 : 2);
        for (var u = 0; u < nu; u++) {
          for (var v = 0; v < nv; v++) {
            final a = f.at(u / nu, v / nv), c = f.at((u + 1) / nu, (v + 1) / nv);
            final tris = [
              [a, f.at((u + 1) / nu, v / nv), c],
              [a, c, f.at(u / nu, (v + 1) / nv)],
            ];
            for (var n = 0; n < 2; n++) {
              final path = _poly([for (final p in tris[n]) _pt(b, p)]);
              final l = const [0.62, 0.48, 0.36][f.tone] + _rnd((u * 31 + v * 7 + n + b).toDouble()) * 0.09;
              g.drawPath(path, _fill(HSLColor.fromAHSL(1, 188, 0.22, l).toColor()));
              g.drawPath(path, _line(const Color(0xAA0A1214), 0.8));
            }
          }
        }
      }
    }
  }

  void _solid(double age) {
    const glass = [Color(0x2E5EEAD4), Color(0x465EEAD4), Color(0x1F5EEAD4)];
    for (var b = 0; b < 3; b++) {
      for (final f in _faces) {
        if (!_facing(f.n)) continue;
        final path = _poly([for (final c in f.c) _pt(b, c)]);
        g.drawPath(path, _fill(b == 1 ? glass[f.tone] : (b == 0 ? _neu : _org)[f.tone]));
        g.drawPath(path, b == 1 ? _line(DT.text, 3) : _line(const Color(0x550A1214), 1));
      }
    }
    if (cam.gap > 3) {
      for (final (x, y) in const [(1.0, 1.0), (-1.0, 1.0), (1.0, -1.0)]) {
        for (var b = 0; b < 2; b++) {
          _dashed(_pt(b, (x, y, 1)), _pt(b + 1, (x, y, 0)), const [6, 6], _line(DT.mint, 2.2));
        }
      }
    }
    if (s._i == 2) _dim(_proj(-_h, _h + 34, 0), _proj(_h, _h + 34, 0), Units.isImperial ? '${LengthUnit.numText(124 / 25.4, 2)} ${Units.sym('in')}' : '124 mm', _clamp((age - 2) / 0.8));
  }

  /// Marco de la lámina y cajetín.
  void _sheet(double alpha) {
    // El marco acaba encima del pie, pero siempre deja sitio al cajetín bajo la cota.
    final low = math.max(cy + 110 * k + 50, math.min(ht * 0.69, _floor));
    final r = wide ? Rect.fromLTRB(18, ht * 0.14, w - 18, ht * 0.94) : Rect.fromLTRB(18, ht * 0.09, w - 18, low);
    final paint = _line(DT.muted.withValues(alpha: 0.5 * alpha), 1);
    g.drawRect(r, paint);
    g.drawRect(r.deflate(5), paint);
    // El rótulo cambia de largo según el idioma: el cajetín se mide con él.
    final label = 'DOVEXA · ${tr('Alzado').toUpperCase()}';
    final tp = TextPainter(
      text: TextSpan(text: label, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600)),
      textDirection: TextDirection.ltr,
    )..layout();
    final width = math.max(116.0, tp.width + 16);
    tp.dispose();
    final box = Rect.fromLTWH(r.right - 5 - width, r.bottom - 37, width, 32);
    g.drawRect(box, paint);
    _text(label, Offset(box.left + 8, box.center.dy), const Color(0xFFB7CACD), 10, alpha: 0.7 * alpha, center: false);
  }

  void _drawing(double age) {
    _sheet(_clamp(age / 0.8));
    for (var b = 0; b < 3; b++) {
      final e = _clamp(age * 1.4 - b * 0.25);
      final path = _poly([_pt(b, (-1, 1, 0)), _pt(b, (1, 1, 0)), _pt(b, (1, 1, 1)), _pt(b, (-1, 1, 1))]);
      for (final m in path.computeMetrics()) {
        g.drawPath(m.extractPath(0, m.length * e), _line(DT.text, 1.8));
      }
    }
    final top = 100 + 2 * cam.gap;
    _dashed(_proj(0, _h, -22), _proj(0, _h, top + 22), const [14, 4, 3, 4], _line(DT.mint, 1));
    final a = _clamp((age - 1) / 0.8);
    _dim(_proj(-_h, _h, -30), _proj(_h, _h, -30), '124', a);
    _dim(_proj(_h + 24, _h, 0), _proj(_h + 24, _h, top), '${top.round()}', a);
  }

  /// A (magenta) y B (cian) superpuestos: lo común, atenuado; la diferencia, a color.
  void _compare(double age) {
    _sheet(_clamp(age / 0.8));
    const ca = Color(0xFFFF4FA3), cb = Color(0xFF3FD0FF);
    final eb = _clamp((age - 0.6) / 0.8), ed = _clamp((age - 1.6) / 0.8);
    // Los dos bloques de los extremos coinciden; el del medio en B es más estrecho.
    for (var b = 0; b < 3; b++) {
      final x = b == 1 ? _h * 0.78 : _h;
      final z0 = _boxes[b].$1, z1 = _boxes[b].$2;
      Path rect(double xx) => _poly([_proj(-xx, _h, z0), _proj(xx, _h, z0), _proj(xx, _h, z1), _proj(-xx, _h, z1)]);
      final same = b != 1;
      g.drawPath(rect(_h), _line(same ? DT.text.withValues(alpha: 0.4) : ca, 2.4));
      if (!same) {
        // Franjas que solo están en A, con el halo de la diferencia.
        for (final sg in [-1.0, 1.0]) {
          final q = _poly([_proj(sg * x, _h, z0), _proj(sg * _h, _h, z0), _proj(sg * _h, _h, z1), _proj(sg * x, _h, z1)]);
          g.drawPath(q, _fill(ca.withValues(alpha: 0.35 * ed)));
        }
        g.drawPath(rect(x), _line(cb.withValues(alpha: eb), 2.4));
        final c = _proj(0, _h, (z0 + z1) / 2);
        g.drawCircle(c, (_h + 18) * k, _line(DT.mint.withValues(alpha: 0.7 * ed), 1.6));
      }
    }
    final top = 100 + 2 * cam.gap;
    _text('A', _proj(-_h - 22, _h, top - 6), ca, 18);
    _text('B', _proj(_h + 22, _h, top - 6), cb, 18, alpha: eb);
    _text(tr('solo en A'), _proj(0, _h, -34), ca, 13, alpha: ed);
  }

  void _print(double age) {
    final top = _ease((age - 0.5) / 3) * 100;
    const step = 4.0;
    for (var b = 0; b < 3; b++) {
      for (final f in _faces) {
        g.drawPath(_poly([for (final c in f.c) _pt(b, c)]), _line(const Color(0x1CFFFFFF), 1));
      }
    }
    Offset? head;
    var n = 0;
    for (var z = 0.0; z <= top; z += step, n++) {
      final up = z + step > top;
      if (up) {
        final fill = [
          for (var j = 0; j <= 12; j++)
            () {
              final x = -_h + 8 + j * (2 * _h - 16) / 12, y = (j.isOdd ? 1 : -1) * (_h - 8);
              return n.isOdd ? _proj(x, y, z) : _proj(y, x, z);
            }(),
        ];
        final cut = math.max(2, (fill.length * _clamp((top - z) / step)).ceil());
        g.drawPath(_poly(fill.sublist(0, cut), false), _line(DT.orangeSoft, 2));
        head = fill[cut - 1];
      }
      final color = up ? DT.orangeSoft : (z < 24 ? _neu[1] : (z < 76 ? const Color(0xFF2F8F97) : _org[1]));
      g.drawPath(
        _poly([_proj(-_h, -_h, z), _proj(_h, -_h, z), _proj(_h, _h, z), _proj(-_h, _h, z)]),
        _line(color, up ? 2.6 : 2.2),
      );
    }
    if (head != null && top < 99.5) {
      g.drawCircle(head, 12, Paint()..color = DT.mint.withValues(alpha: 0.6)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9));
      g.drawCircle(head, 5, _fill(DT.mint));
      g.drawLine(head - const Offset(0, 6), head - const Offset(0, 34), _line(DT.mint, 2));
    }
  }

  void _rep(_Rep r, double age) => switch (r) {
        _Rep.cloud => _cloud(age),
        _Rep.mesh => _mesh(),
        _Rep.solid => _solid(age),
        _Rep.draw => _drawing(age),
        _Rep.print => _print(age),
        _Rep.compare => _compare(age),
      };

  @override
  void paint(Canvas canvas, Size size) {
    g = canvas;
    w = size.width;
    ht = size.height;
    k = math.min(w / 250, ht / (wide ? 340 : 430));
    cy = ht * (wide ? 0.54 : 0.40);
    if (!wide) {
      // De las barras de arriba al pie caben unas 310 unidades de dibujo (160 bajo el centro).
      k = math.max(0.4, math.min(k, (_floor - 48) / 310));
      cy = math.min(cy, _floor - 160 * k);
    }
    cam = s._cam;
    final dots = _fill(const Color(0x12FFFFFF));
    for (var x = (w / 2) % 28; x < w; x += 28) {
      for (var y = 14.0; y < ht; y += 28) {
        g.drawRect(Rect.fromLTWH(x, y, 1.4, 1.4), dots);
      }
    }
    final t = s._t;
    if (s._end) {
      final center = Offset(w / 2, cy), r = math.max(w, ht * 0.6) * 0.8;
      final a = 0.8 * _clamp(t / 1.5);
      // Círculo y no rectángulo: el resplandor sale del lienzo sin dejar un borde recto.
      g.drawCircle(
        center,
        r,
        Paint()
          ..shader = RadialGradient(colors: [const Color(0xFF1D848C).withValues(alpha: a), const Color(0x001D848C)])
              .createShader(Rect.fromCircle(center: center, radius: r)),
      );
    }
    const sweep = 1.1;
    final prev = s._prev;
    final rep = _scenes[s._i].$1;
    if (prev != null && t < sweep) {
      // Barrido de abajo arriba: encima queda lo anterior, debajo aparece lo nuevo.
      final y = _lerp(ht * 0.78, ht * 0.04, _ease(t / sweep));
      g.save();
      g.clipRect(Rect.fromLTWH(0, 0, w, y));
      _rep(_scenes[prev].$1, 99);
      g.restore();
      g.save();
      g.clipRect(Rect.fromLTRB(0, y, w, ht));
      _rep(rep, t);
      g.restore();
      final band = Rect.fromLTWH(0, y, w, 46);
      g.drawRect(
        band,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x555EEAD4), Color(0x005EEAD4)],
          ).createShader(band),
      );
      g.drawRect(Rect.fromLTWH(0, y - 1, w, 2), _fill(DT.mint));
    } else {
      _rep(rep, t);
    }
  }

  @override
  bool shouldRepaint(covariant _PiecePainter old) => true;
}

/// Una pista del visor: icono, frase y el botón de la barra al que señala (ninguno si es un gesto).
typedef Tip = ({IconData icon, String text, String? tool});

/// Familias de archivo, cada una con sus pistas la primera vez que se abre.
enum TipFamily { cad, mesh, plan, vector, print, cnc, cloud }

/// Pistas de una familia; la barra decide cuáles se ven (solo las de botones que tiene).
List<Tip> tipsFor(TipFamily f) {
  Tip gesture(String text) => (icon: Icons.touch_app_outlined, text: text, tool: null);
  Tip tool(IconData icon, String name, String text) => (icon: icon, text: text, tool: name);
  final orbit = gesture(tr('Arrastra para girar. Con dos dedos, mueve y acerca.'));
  final pan = gesture(tr('Arrastra para mover. Pellizca para acercar.'));
  final measure2 = tool(Icons.straighten_rounded, tr('Medir entre dos puntos'), tr('Toca dos puntos para medir la distancia.'));
  final section = tool(Icons.content_cut_rounded, tr('Sección'), tr('Corta la pieza para verla por dentro.'));
  final compare = gesture(tr('Para ver o comparar varios archivos, deja pulsado uno en Recientes y toca los demás, o usa Abrir.'));
  return switch (f) {
    TipFamily.cad => [
        orbit,
        tool(Icons.straighten_rounded, tr('Medir'), tr('Toca caras o aristas para medirlas.')),
        section,
        tool(Icons.open_in_full_rounded, tr('Explosionar'), tr('Separa las piezas del ensamblaje.')),
        compare,
      ],
    TipFamily.mesh => [
        orbit,
        tool(Icons.fact_check_outlined, tr('Revisión de la malla'), tr('Busca huecos y otros defectos de la malla.')),
        tool(Icons.print_outlined, tr('Impresión: peso, cama y voladizos'), tr('Mira si cabe en tu impresora y su peso estimado.')),
        measure2,
        section,
        compare,
      ],
    TipFamily.plan => [
        pan,
        tool(Icons.layers_outlined, tr('Capas'), tr('Muestra u oculta capas.')),
        tool(Icons.straighten_rounded, tr('Medir'), tr('Toca el plano para medir.')),
        tool(Icons.search_rounded, tr('Buscar texto'), tr('Encuentra cualquier texto del plano.')),
        compare,
      ],
    TipFamily.vector => [
        pan,
        tool(Icons.layers_outlined, tr('Capas'), tr('Muestra u oculta capas.')),
        tool(Icons.content_cut_rounded, tr('Datos de corte'), tr('Longitud de corte y medidas del dibujo.')),
        tool(Icons.straighten_rounded, tr('Medir'), tr('Toca el plano para medir.')),
        compare,
      ],
    TipFamily.print => [
        orbit,
        gesture(tr('Mueve el control de capas para ver cómo se construye.')),
        tool(Icons.tune_rounded, tr('Información y filtros'), tr('Datos de la impresión y qué se muestra.')),
        compare,
      ],
    TipFamily.cnc => [
        orbit,
        gesture(tr('Reproduce el mecanizado o toca un tramo para ver su línea.')),
        tool(Icons.tune_rounded, tr('Información y filtros'), tr('Herramientas y datos del programa.')),
        compare,
      ],
    TipFamily.cloud => [
        orbit,
        tool(Icons.palette_outlined, tr('Vista: color, tamaño y filtros'), tr('Cambia el color, el tamaño del punto y los filtros.')),
        measure2,
        compare,
      ],
  };
}

/// Tarjeta de pista sobre el visor.
class TipCard extends StatelessWidget {
  const TipCard({super.key, required this.tip, required this.step, required this.total, required this.onNext, required this.onClose});

  final Tip tip;
  final int step, total;
  final VoidCallback onNext, onClose;

  @override
  Widget build(BuildContext context) {
    final last = step == total - 1;
    return Material(
      color: const Color(0xF2101B1F),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: DT.mint.withValues(alpha: 0.5)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 6, 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(tip.icon, color: DT.mint, size: 20),
                const SizedBox(width: 10),
                Expanded(child: Text(tip.text, style: const TextStyle(fontSize: 14, color: DT.text, height: 1.3))),
                const SizedBox(width: 8),
              ],
            ),
            Row(
              children: [
                Text('${step + 1}/$total', style: const TextStyle(fontSize: 12, color: DT.muted)),
                const Spacer(),
                if (!last)
                  TextButton(
                    style: TextButton.styleFrom(foregroundColor: DT.muted),
                    onPressed: onClose,
                    child: Text(tr('Saltar')),
                  ),
                TextButton(onPressed: last ? onClose : onNext, child: Text(last ? tr('Entendido') : tr('Siguiente'))),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
