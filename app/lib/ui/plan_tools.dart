/// Herramientas de un plano (DWG): medir y consultar lo que se toca.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:vector_math/vector_math.dart' as vm;

import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/lines.dart';
import '../model/mesh.dart' show Bounds;
import '../model/plan_export.dart';
import '../model/plan_geometry.dart';
import '../model/text_search.dart';
import '../model/unit_system.dart';
import '../model/units.dart';
import '../render/camera.dart';
import 'drawing_tools.dart';
import 'glass.dart';
import 'stl_tools.dart' show dovexaSheet, sheetLabel, sheetRow, sheetTitle;
import 'theme.dart';

enum PlanMode { distance, chain, area, radius, angle, point }

/// Una medida hecha. Se guarda en unidades del dibujo: se escribe al enseñarla.
class PlanResult {
  PlanResult(this.mode, this.points, {this.prims = const [], this.area = 0, this.length = 0, this.approx = false});
  final PlanMode mode;
  final List<Pt> points;

  /// Trazos del plano que forman lo medido (contorno o arco).
  final List<int> prims;

  /// En el radio, [length] es el radio y [area] la longitud del arco (0 si es un círculo).
  final double area, length;
  final bool approx;

  /// En una presentación: ventana por la que se ha medido (-1: sobre la hoja o en el modelo)
  /// y si lo medido queda cortado por ella.
  int view = -1;
  bool cut = false;
}

class PlanController extends ChangeNotifier {
  PlanController(this.doc, this.units);
  final DrawingDocument doc;
  final DrawingController units;
  PlanGeometry get geo => doc.geometry!;

  bool measuring = false;
  PlanMode mode = PlanMode.distance;
  final List<Pt> points = [];
  PlanResult? result;
  final List<PlanResult> saved = [];

  /// Corrección tras comprobar la escala con una medida conocida.
  double scale = 1;
  bool calibrating = false;

  /// Aviso del último toque que no dio medida.
  String? note;

  /// Lo que se está tocando con el dedo quieto (lupa).
  Snap? aim;
  Offset? finger;

  /// Sitios del plano que se están enseñando uno a uno («Ver»).
  String spotsTitle = '';
  List<Pt> spots = const [];
  int spot = 0;

  /// Encuadra una caja; lo pone quien maneja la cámara.
  void Function(Bounds)? frame;

  void showSpots(String title, List<Pt> at) {
    if (at.isEmpty) return;
    if (measuring) toggle();
    searching = false;
    clearSelection(notify: false);
    spotsTitle = title;
    // Lo que cabe en la misma vista es un solo sitio (un bloque repetido da decenas de ellos).
    final near = _spotHalf / 2;
    final places = <Pt>[];
    for (final p in at) {
      if (places.every((q) => distance(p, q) > near)) places.add(p);
    }
    spots = places;
    goSpot(0);
  }

  /// Un cuarto del plano alrededor: se ve el sitio y dónde cae.
  double get _spotHalf => math.max(doc.lines.bounds.radius / 4, 1e-6);

  void goSpot(int i) {
    if (spots.isEmpty) return;
    spot = i % spots.length;
    final (x, y) = spots[spot];
    final half = _spotHalf;
    frame?.call(Bounds([x - half, y - half, 0], [x + half, y + half, 0]));
    notifyListeners();
  }

  void closeSpots() {
    spots = const [];
    notifyListeners();
  }

  // ---- Buscar texto

  bool searching = false;
  String query = '';
  List<DrawingText> found = const [];

  /// El que se está enseñando; -1: aún no se ha ido a ninguno.
  int foundAt = -1;

  void openSearch() {
    if (measuring) toggle();
    spots = const [];
    clearSelection(notify: false);
    searching = true;
    notifyListeners();
  }

  void closeSearch() {
    searching = false;
    notifyListeners();
  }

  void search(String text) {
    query = text;
    found = findTexts(doc.texts, text);
    foundAt = -1;
    notifyListeners();
  }

  void goMatch(int i) {
    if (found.isEmpty) return;
    foundAt = i % found.length;
    final box = _TextBox(found[foundAt]);
    final c = box.corners;
    final x = (c[0].$1 + c[2].$1) / 2, y = (c[0].$2 + c[2].$2) / 2;
    // El rótulo se lee y queda sitio alrededor para saber dónde está.
    final half = math.max(box.t.height * 15, math.max(box.width * 0.75, box.height)) / math.sqrt2;
    frame?.call(Bounds([x - half, y - half, 0], [x + half, y + half, 0]));
    notifyListeners();
  }

  /// Capas apagadas que impiden ver un texto.
  List<String> hiddenLayersOf(DrawingText t) {
    if (t.layer == null) return const [];
    final on = _on;
    return [
      for (final l in {t.layer!, ...t.gate.split('\n')})
        if (l.isNotEmpty && !on.contains(l)) l,
    ];
  }

  void turnOn(List<String> names) {
    for (final l in doc.layers) {
      if (names.contains(l.name)) l.on = true;
    }
    doc.applyLayers();
    notifyListeners();
  }

  /// Lo consultado: índice del objeto, o un texto sin objeto.
  int selected = -1;
  DrawingText? selectedText;
  bool get hasSelection => selected >= 0 || selectedText != null;

  /// Lo medido en las demás presentaciones (-1: el modelo): cada una tiene sus coordenadas.
  final Map<int, List<PlanResult>> _elsewhere = {};

  /// Al volver a abrir el mismo archivo (otra presentación, idioma o unidades) no se pierde
  /// lo medido.
  void adopt(PlanController o) {
    measuring = o.measuring;
    mode = o.mode;
    scale = o.scale;
    _elsewhere
      ..addAll(o._elsewhere)
      ..[o.doc.sheet] = o.saved;
    saved.addAll(_elsewhere.remove(doc.sheet) ?? const []);
    searching = o.searching;
    if (searching) search(o.query);
  }

  // ---- Presentaciones: dentro de una ventana se mide el modelo; fuera, la hoja

  /// Ventana en la que caen todos los puntos (-1: ninguna, o es el modelo).
  int viewOf(Iterable<Pt> pts) => doc.sheet < 0 || pts.isEmpty ? -1 : geo.viewportOf(pts, _tol);

  bool onPaper(int view) => doc.sheet >= 0 && view < 0;

  LengthUnit? get paperUnit => switch (doc.paperUnit) {
    0 => LengthUnit.inch,
    1 => LengthUnit.mm,
    _ => null,
  };

  /// De lo dibujado a lo que mide de verdad.
  double _factor(int view) => scale / (view >= 0 ? geo.viewports[view].scale : 1);

  Set<String> get _on => {for (final l in doc.layers) if (l.on) l.name};

  bool Function(PlanObject) _shown() {
    final on = _on;
    return (o) => on.contains(o.layer) && (o.gate.isEmpty || o.gate.split('\n').every(on.contains));
  }

  bool _textShown(DrawingText t, Set<String> on) =>
      t.layer == null || on.contains(t.layer) && (t.gate.isEmpty || t.gate.split('\n').every(on.contains));

  /// Margen para dar por iguales dos extremos al cerrar un contorno.
  double get _tol => math.max(doc.lines.bounds.radius * 2e-6, 1e-9);

  // ---- Estado

  void toggle() {
    measuring = !measuring;
    searching = false;
    spots = const [];
    _clearWork();
    clearSelection(notify: false);
    notifyListeners();
  }

  void _clearWork() {
    points.clear();
    result = null;
    note = null;
    aim = null;
    finger = null;
    calibrating = false;
  }

  void setMode(PlanMode m) {
    _clearWork();
    mode = m;
    notifyListeners();
  }

  void calibrate() {
    _clearWork();
    calibrating = true;
    notifyListeners();
  }

  void resetScale() {
    scale = 1;
    notifyListeners();
  }

  /// [real] es lo que mide de verdad, en la unidad que se está enseñando.
  void applyScale(double real) {
    if (points.length == 2 && real > 0) {
      final view = viewOf(points);
      final d = distance(points[0], points[1]) * _factor(view) / scale;
      if (d > 0) scale = real * units.displayUnit.mmPerUnit / (d * units.unit.mmPerUnit);
    }
    _clearWork();
    notifyListeners();
  }

  void cancelScale() {
    _clearWork();
    notifyListeners();
  }

  /// Los dos puntos están puestos y falta escribir la medida real.
  bool get needsRealLength => calibrating && points.length == 2;

  void clearSelection({bool notify = true}) {
    selected = -1;
    selectedText = null;
    if (notify) notifyListeners();
  }

  void clearSaved() {
    saved.clear();
    notifyListeners();
  }

  void undo() {
    if (points.isNotEmpty) points.removeLast();
    note = null;
    notifyListeners();
  }

  /// Atrás: deshace lo que esté a medias antes de cerrar el plano.
  bool back() {
    if (measuring) {
      if (points.isNotEmpty || result != null || calibrating) {
        _clearWork();
        notifyListeners();
      } else {
        toggle();
      }
      return true;
    }
    if (spots.isNotEmpty) {
      closeSpots();
      return true;
    }
    if (hasSelection) {
      clearSelection();
      return true;
    }
    if (!searching) return false;
    closeSearch();
    return true;
  }

  // ---- Toques ([r]: margen del dedo en unidades del dibujo)

  void preview(Pt at, double r, Offset screen) {
    aim = geo.snap(at.$1, at.$2, r, _shown());
    finger = screen;
    notifyListeners();
  }

  void release(double r) {
    final a = aim;
    aim = null;
    finger = null;
    if (a != null) tap((a.x, a.y), r, aimed: true);
  }

  /// [aimed]: el punto se ha apuntado con la lupa, así que es un punto y no un contorno.
  void tap(Pt at, double r, {bool aimed = false}) {
    note = null;
    spots = const [];
    if (!measuring) {
      _select(at, r);
    } else {
      final s = geo.snap(at.$1, at.$2, r, _shown());
      final q = (s.x, s.y);
      if (calibrating) {
        if (points.length >= 2) points.clear();
        points.add(q);
        if (points.length == 2 && onPaper(viewOf(points))) {
          _clearWork();
          note = tr('La escala se comprueba midiendo en el modelo, dentro de una ventana.');
        }
      } else {
        _measure(at, q, s, r, aimed);
      }
    }
    notifyListeners();
  }

  void _done(PlanResult m) {
    if (m.prims.isEmpty) {
      m.view = viewOf(m.points);
    } else {
      m.view = geo.objects[geo.obj[m.prims.first]].viewport;
      m.cut = m.prims.any((i) => geo.objects[geo.obj[i]].clipped);
    }
    result = m;
    saved.add(m);
    points.clear();
  }

  void _measure(Pt at, Pt q, Snap s, double r, bool aimed) {
    if (points.isEmpty) result = null;
    switch (mode) {
      case PlanMode.distance:
        points.add(q);
        if (points.length == 2) _done(PlanResult(mode, [...points], length: distance(points[0], points[1])));
      case PlanMode.chain:
        if (points.isEmpty || distance(points.last, q) > 0) points.add(q);
      case PlanMode.area:
        // El punto medio también es tocar el trazo: solo los vértices y la lupa empiezan esquinas.
        if (points.isEmpty && !aimed && (s.kind == SnapKind.onLine || s.kind == SnapKind.midpoint)) {
          final c = geo.contour(s.prim, _tol, _shown());
          if (c != null) {
            _done(PlanResult(mode, const [], prims: c.prims, area: c.area, length: c.perimeter, approx: c.approx));
            return;
          }
          note = tr('Ese contorno no se cierra solo (hueco, bifurcación o trazo que sobra): marca las esquinas.');
        }
        if (points.length >= 3 && distance(points.first, q) <= r) {
          finish();
        } else {
          points.add(q);
        }
      case PlanMode.radius:
        final shown = _shown();
        var best = -1;
        var d = r;
        for (var i = 0; i < geo.length; i++) {
          if (geo.type(i) != kArc || !shown(geo.objectOf(i))) continue;
          final e = distance(geo.nearest(i, at.$1, at.$2)!, at);
          if (e <= d) {
            d = e;
            best = i;
          }
        }
        if (best < 0) {
          result = null;
          note = tr('Toca un círculo o un arco.');
          return;
        }
        final k = best * 5;
        final full = geo.p[k + 4].abs() >= 2 * math.pi - 1e-9;
        _done(
          PlanResult(
            mode,
            [(geo.p[k], geo.p[k + 1])],
            prims: [best],
            length: geo.p[k + 2],
            area: full ? 0 : geo.lengthOf(best),
          ),
        );
      case PlanMode.angle:
        points.add(q);
        if (points.length == 3) {
          _done(PlanResult(mode, [...points], length: angleAt(points[0], points[1], points[2])));
        }
      case PlanMode.point:
        points.add(q);
        _done(PlanResult(mode, [q]));
    }
  }

  bool get canFinish =>
      !calibrating && (mode == PlanMode.chain && points.length >= 2 || mode == PlanMode.area && points.length >= 3);

  /// Cierra la longitud continua o el contorno marcado.
  void finish() {
    if (!canFinish) return;
    if (mode == PlanMode.area) {
      final (a, l) = polygonArea(points);
      _done(PlanResult(mode, [...points], area: a, length: l));
    } else {
      _done(PlanResult(mode, [...points], length: _chainLength));
    }
    notifyListeners();
  }

  double get _chainLength {
    var l = 0.0;
    for (var i = 1; i < points.length; i++) {
      l += distance(points[i - 1], points[i]);
    }
    return l;
  }

  // ---- Consultar

  void _select(Pt at, double r) {
    final on = _on;
    DrawingText? text;
    var area = double.infinity;
    var inside = false;
    for (final t in doc.texts) {
      if (!_textShown(t, on)) continue;
      final window = t.clip;
      if (window != null && !inBox(window, at.$1, at.$2, r * 0.5)) continue;
      final box = _TextBox(t);
      final exact = box.contains(at, 0);
      if (!exact && !box.contains(at, r * 0.5)) continue;
      final a = box.width * box.height;
      if (exact && !inside || exact == inside && a < area) {
        text = t;
        area = a;
        inside = exact;
      }
    }
    final prim = geo.hit(at.$1, at.$2, r, _shown());
    final onStroke = prim >= 0 && distance(geo.nearest(prim, at.$1, at.$2)!, at) <= r * 0.35;
    clearSelection(notify: false);
    if (text != null && (prim < 0 || inside && !onStroke)) {
      selected = text.object;
      selectedText = text;
    } else if (prim >= 0) {
      selected = geo.obj[prim];
    }
  }

  PlanObject? get object => selected >= 0 && selected < geo.objects.length ? geo.objects[selected] : null;

  String? get selectedLayer => object?.layer ?? selectedText?.layer;

  /// Deja a la vista solo la capa de lo consultado (y las que haga falta para verlo).
  void soloLayer() {
    final name = selectedLayer;
    if (name == null) return;
    final gate = (object?.gate ?? selectedText?.gate ?? '').split('\n').toSet();
    for (final l in doc.layers) {
      l.on = l.name == name || gate.contains(l.name);
    }
    doc.applyLayers();
    notifyListeners();
  }

  void hideLayer() {
    final name = selectedLayer;
    if (name == null) return;
    for (final l in doc.layers) {
      if (l.name == name) l.on = false;
    }
    doc.applyLayers();
    clearSelection();
  }

  /// Se han encendido o apagado capas: lo consultado puede haber dejado de verse.
  void layersChanged() => clearSelection();

  // ---- Textos

  String _strip(String s, String unit) => units.unitDeclared ? s : s.replaceAll(' $unit', '');
  /// En metros hasta el milímetro; en mm y cm las centésimas, también en longitudes grandes (como las cotas).
  int? get _digits => !units.unitDeclared
      ? null
      : switch (units.displayUnit) {
          LengthUnit.m => 3,
          LengthUnit.mm || LengthUnit.cm => 2,
          _ => null,
        };
  String _plain(double v) => _strip(units.len(v, digits: _digits), units.displayUnit.symbol);

  /// Longitud dibujada, escrita como lo que mide: [view] como en [viewOf].
  String len(double v, [int view = -1]) {
    if (!onPaper(view)) return _plain(v * _factor(view));
    final u = paperUnit;
    return u == null ? LengthUnit.numText(v, 2) : Units.forFile(u).length(v * u.mmPerUnit);
  }

  String area(double v, [int view = -1]) {
    if (!onPaper(view)) {
      final k = _factor(view);
      return _strip(units.area(v * k * k), '${units.displayUnit.symbol}²');
    }
    final u = paperUnit;
    return u == null ? LengthUnit.numText(v, 2) : Units.forFile(u).area(v * u.mmPerUnit * u.mmPerUnit);
  }

  String deg(double v) => '${LengthUnit.numText(v, 1)}°';

  /// Coordenadas tal como están en el archivo (sin la corrección de escala).
  /// Dentro de una ventana son las del modelo.
  (String, String) coordinates(Pt q, [int view = -1]) {
    var at = (q.$1 + doc.lines.origin.$1, q.$2 + doc.lines.origin.$2);
    if (view >= 0) at = geo.viewports[view].toModel(at);
    final u = onPaper(view) ? paperUnit : units.unit;
    final shown = onPaper(view) ? (u == null ? null : Units.forFile(u)) : units.displayUnit;
    final k = u == null || shown == null ? 1.0 : u.mmPerUnit / shown.mmPerUnit;
    // Tres decimales (el milímetro en un plano en metros) salvo que se sepa que son mm o cm.
    final d = !onPaper(view) && (!units.unitDeclared || units.displayUnit.mmPerUnit >= 25.4) ? 3 : 2;
    return (LengthUnit.numText(at.$1 * k, d), LengthUnit.numText(at.$2 * k, d));
  }

  String describe(PlanResult m) {
    final v = m.view;
    final text = switch (m.mode) {
      PlanMode.distance => () {
        final dx = m.points[1].$1 - m.points[0].$1, dy = m.points[1].$2 - m.points[0].$2;
        return tr('Distancia {d}  ·  ΔX {dx}  ·  ΔY {dy}  ·  {a}°', {
          'd': len(m.length, v),
          'dx': len(dx.abs(), v),
          'dy': len(dy.abs(), v),
          'a': LengthUnit.numText(_tidy(math.atan2(dy, dx) * 180 / math.pi), 1),
        });
      }(),
      PlanMode.chain =>
        m.points.length == 2
            ? tr('Longitud continua {l}  ·  1 tramo', {'l': len(m.length, v)})
            : tr('Longitud continua {l}  ·  {n} tramos', {'l': len(m.length, v), 'n': m.points.length - 1}),
      PlanMode.area => tr('Área {a}  ·  perímetro {p}', {'a': area(m.area, v), 'p': len(m.length, v)}),
      PlanMode.radius => [
        tr('Radio {r}  ·  diámetro {d}', {'r': len(m.length, v), 'd': len(m.length * 2, v)}),
        if (m.area > 0) tr('arco de {l}', {'l': len(m.area, v)}),
        tr('centro X {x}  Y {y}', {'x': coordinates(m.points[0], v).$1, 'y': coordinates(m.points[0], v).$2}),
      ].join('  ·  '),
      PlanMode.angle => tr('Ángulo {a}', {'a': deg(m.length)}),
      PlanMode.point => tr('Punto  X {x}  ·  Y {y}', {
        'x': coordinates(m.points[0], v).$1,
        'y': coordinates(m.points[0], v).$2,
      }),
    };
    return [
      m.approx ? '≈ $text' : text,
      if (m.mode != PlanMode.angle && doc.sheet >= 0) onPaper(v) ? tr('sobre la hoja') : tr('en el modelo'),
      if (m.cut) tr('solo la parte que enseña la ventana'),
    ].join('  ·  ');
  }

  /// Lo medido, para llevarlo a una imagen o un PDF. [pxPerUnit] afina los arcos.
  List<ExportMark> exportMarks(double pxPerUnit) => [for (final m in saved) _mark(m, pxPerUnit)];

  ExportMark _mark(PlanResult m, double pxPerUnit) {
    final g = geo;
    final traces = <List<Pt>>[
      for (final i in m.prims.take(5000))
        if (g.type(i) == kArc)
          () {
            final k = i * 5;
            final r = g.p[k + 2], a0 = g.p[k + 3], s = g.p[k + 4];
            final steps = (s.abs() * math.sqrt(r * pxPerUnit * 3)).ceil().clamp(2, 360);
            return [
              for (var j = 0; j <= steps; j++)
                (g.p[k] + r * math.cos(a0 + s * j / steps), g.p[k + 1] + r * math.sin(a0 + s * j / steps)),
            ];
          }()
        else if (g.type(i) != kCentre)
          [g.start(i), g.end(i)],
    ];
    final String text;
    Pt where;
    var lift = 0.0;
    var fill = const <Pt>[];
    switch (m.mode) {
      case PlanMode.distance:
        traces.add(m.points);
        where = ((m.points[0].$1 + m.points[1].$1) / 2, (m.points[0].$2 + m.points[1].$2) / 2);
        lift = 26;
        text = len(m.length, m.view);
      case PlanMode.chain:
        traces.add(m.points);
        where = m.points.last;
        lift = 22;
        text = len(m.length, m.view);
      case PlanMode.area:
        if (m.points.isNotEmpty) {
          traces.add([...m.points, m.points.first]);
          fill = m.points;
        }
        final all = m.points.isNotEmpty ? m.points : [for (final t in traces) ...t];
        final xs = all.map((q) => q.$1), ys = all.map((q) => q.$2);
        where = ((xs.reduce(math.min) + xs.reduce(math.max)) / 2, (ys.reduce(math.min) + ys.reduce(math.max)) / 2);
        text = area(m.area, m.view);
      case PlanMode.radius:
        final k = m.prims.first * 5;
        final a = g.p[k + 3] + g.p[k + 4] / 2;
        where = (g.p[k] + g.p[k + 2] * math.cos(a), g.p[k + 1] + g.p[k + 2] * math.sin(a));
        traces.add([m.points.first, where]);
        lift = 18;
        text = 'R ${len(m.length, m.view)}';
      case PlanMode.angle:
        traces.add(m.points);
        where = m.points[1];
        lift = 22;
        text = deg(m.length);
      case PlanMode.point:
        where = m.points.first;
        lift = 22;
        final (x, y) = coordinates(where, m.view);
        text = 'X $x  ·  Y $y';
    }
    return ExportMark(
      paths: traces,
      fill: fill,
      dots: m.points,
      label: (where, m.approx ? '≈ $text' : text, lift),
    );
  }

  String get listText => [
    for (final m in saved) describe(m),
    if (scale != 1) scaleText,
  ].join('\n');

  String get scaleText => tr('Escala comprobada: medidas × {k}', {'k': LengthUnit.numText(scale, 4)});

  /// Qué hay que hacer ahora.
  String get hint {
    if (calibrating) {
      return points.isEmpty
          ? tr('Toca un extremo de una medida que conozcas')
          : tr('Toca el otro extremo');
    }
    return switch (mode) {
      PlanMode.distance => points.isEmpty ? tr('Toca el primer punto') : tr('Toca el segundo punto'),
      PlanMode.chain =>
        points.length < 2
            ? tr('Toca los puntos uno tras otro')
            : points.length == 2
            ? tr('Longitud continua {l}  ·  1 tramo', {'l': len(_chainLength, viewOf(points))})
            : tr('Longitud continua {l}  ·  {n} tramos', {
                'l': len(_chainLength, viewOf(points)),
                'n': points.length - 1,
              }),
      PlanMode.area =>
        points.isEmpty
            ? tr('Toca un contorno cerrado o marca sus esquinas')
            : points.length < 3
            ? tr('Marca la siguiente esquina')
            : tr('Área {a}  ·  perímetro {p}', {
                'a': area(polygonArea(points).$1, viewOf(points)),
                'p': len(polygonArea(points).$2, viewOf(points)),
              }),
      PlanMode.radius => tr('Toca un círculo o un arco.'),
      PlanMode.angle => [
        tr('Toca un punto del primer lado'),
        tr('Toca el vértice'),
        tr('Toca un punto del segundo lado'),
      ][points.length % 3],
      PlanMode.point => tr('Toca un punto'),
    };
  }
}

/// Sin «-0,0°».
double _tidy(double degrees) => degrees.abs() < 0.05 ? 0 : degrees;

/// Caja aproximada de un texto, en unidades del dibujo.
class _TextBox {
  _TextBox(this.t) {
    final em = t.emHeight;
    final wrap = t.wrapWidth * 1.1;
    var rows = 0;
    var w = 0.0;
    for (final line in t.text.split('\n')) {
      final lw = DrawingText(0, 0, t.height, 0, line, widthFactor: t.widthFactor, capHeight: t.capHeight).approxWidth;
      rows += wrap > 0 && lw > wrap ? (lw / wrap).ceil() : 1;
      w = math.max(w, wrap > 0 ? math.min(lw, wrap) : lw);
    }
    width = w;
    height = rows * em * 1.18;
    left = -w * t.alignX / 2;
    // Igual que al pintarlo.
    top = switch (t.alignY) {
      TextAnchor.baseline => em * 0.93,
      TextAnchor.bottom => height,
      TextAnchor.middle => t.multiline ? height / 2 : em * 0.57,
      TextAnchor.top => em * 0.21,
    };
  }
  final DrawingText t;
  late final double left, top, width, height;

  bool contains(Pt q, double margin) {
    final a = -t.rotation * math.pi / 180;
    final dx = q.$1 - t.x, dy = q.$2 - t.y;
    final x = dx * math.cos(a) - dy * math.sin(a), y = dx * math.sin(a) + dy * math.cos(a);
    return x >= left - margin && x <= left + width + margin && y <= top + margin && y >= top - height - margin;
  }

  List<Pt> get corners {
    final a = t.rotation * math.pi / 180;
    return [
      for (final (x, y) in [(left, top), (left + width, top), (left + width, top - height), (left, top - height)])
        (t.x + x * math.cos(a) - y * math.sin(a), t.y + x * math.sin(a) + y * math.cos(a)),
    ];
  }
}

String snapName(SnapKind k) => switch (k) {
  SnapKind.endpoint => tr('Extremo'),
  SnapKind.intersection => tr('Intersección'),
  SnapKind.midpoint => tr('Punto medio'),
  SnapKind.centre => tr('Centro'),
  SnapKind.onLine => tr('Sobre la línea'),
  SnapKind.free => tr('Punto libre'),
};

String _typeName(String type) => switch (type) {
  'LINE' => tr('Línea'),
  'CIRCLE' => tr('Círculo'),
  'ARC' => tr('Arco'),
  'ELLIPSE' => tr('Elipse'),
  'LWPOLYLINE' || 'POLYLINE' => tr('Polilínea'),
  'SPLINE' => tr('Curva'),
  'SOLID' || 'TRACE' => tr('Relleno sólido'),
  '3DFACE' => tr('Cara'),
  'HATCH' => tr('Sombreado'),
  'DIMENSION' => tr('Cota'),
  'POINT' => tr('Punto'),
  'TEXT' || 'MTEXT' => tr('Texto'),
  'ATTRIB' || 'ATTDEF' => tr('Atributo'),
  _ => tr('Objeto'),
};

/// Marcas de lo medido y de lo consultado sobre el plano.
class PlanOverlay extends CustomPainter {
  PlanOverlay(this.cam, this.c, Listenable repaint) : super(repaint: Listenable.merge([repaint, c]));
  final OrbitCamera cam;
  final PlanController c;

  @override
  void paint(Canvas canvas, Size size) {
    final m = cam.projection(size.width / size.height) * cam.viewMatrix();
    Offset at(Pt q) {
      final v = vm.Vector4(q.$1, q.$2, 0, 1)..applyMatrix4(m);
      return Offset((v.x / v.w * 0.5 + 0.5) * size.width, (1 - (v.y / v.w * 0.5 + 0.5)) * size.height);
    }

    Paint stroke(Color color, double w) => Paint()
      ..color = color
      ..strokeWidth = w
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final pxPerUnit = size.height / (2 * cam.distance * math.tan(cam.fovY / 2));
    final g = c.geo;
    Path trace(Iterable<int> prims) {
      final path = Path();
      var n = 0;
      for (final i in prims) {
        if (++n > 5000) break;
        if (g.type(i) == kCentre) continue;
        final from = at(g.start(i));
        path.moveTo(from.dx, from.dy);
        if (g.type(i) == kArc) {
          final k = i * 5;
          final r = g.p[k + 2], a0 = g.p[k + 3], s = g.p[k + 4];
          final steps = (s.abs() * math.sqrt(r * pxPerUnit)).ceil().clamp(2, 180);
          for (var j = 1; j <= steps; j++) {
            final a = a0 + s * j / steps;
            final q = at((g.p[k] + r * math.cos(a), g.p[k + 1] + r * math.sin(a)));
            path.lineTo(q.dx, q.dy);
          }
        } else {
          final to = at(g.end(i));
          path.lineTo(to.dx, to.dy);
        }
      }
      return path;
    }

    Path polygon(List<Pt> pts, {bool close = false}) {
      final path = Path();
      for (var i = 0; i < pts.length; i++) {
        final q = at(pts[i]);
        i == 0 ? path.moveTo(q.dx, q.dy) : path.lineTo(q.dx, q.dy);
      }
      if (close) path.close();
      return path;
    }

    final o = c.object;
    if (o != null && o.count > 0) {
      canvas.drawPath(trace([for (var i = o.first; i < o.first + o.count; i++) i]), stroke(DT.orange, 3.5));
    }
    final t = c.selectedText;
    if (t != null) canvas.drawPath(polygon(_TextBox(t).corners, close: true), stroke(DT.orange, 2));

    if (c.searching) {
      Rect around(DrawingText t) {
        var r = Rect.fromPoints(at(_TextBox(t).corners[0]), at(_TextBox(t).corners[2]));
        for (final q in _TextBox(t).corners) {
          r = r.expandToInclude(Rect.fromCircle(center: at(q), radius: 0));
        }
        return r.inflate(5);
      }

      var n = 0;
      for (final f in c.found) {
        if (++n > 500) break;
        canvas.drawRect(around(f), stroke(DT.orange.withValues(alpha: 0.45), 1.2));
      }
      if (c.foundAt >= 0) {
        final r = RRect.fromRectAndRadius(around(c.found[c.foundAt]), const Radius.circular(6));
        canvas.drawRRect(r, Paint()..color = DT.orange.withValues(alpha: 0.14));
        canvas.drawRRect(r, stroke(DT.orange, 3));
      }
    }

    if (c.measuring) {
      final line = stroke(DT.mint, 2.5);
      final fill = Paint()..color = DT.mint.withValues(alpha: 0.18);
      final r = c.points.isEmpty ? c.result : null;
      if (r != null) {
        if (r.prims.isNotEmpty) canvas.drawPath(trace(r.prims), stroke(DT.mint, 3.5));
        if (r.mode == PlanMode.radius) {
          final k = r.prims.first * 5;
          final a = g.p[k + 3] + g.p[k + 4] / 2;
          final edge = (g.p[k] + g.p[k + 2] * math.cos(a), g.p[k + 1] + g.p[k + 2] * math.sin(a));
          canvas.drawLine(at(r.points.first), at(edge), line);
        } else if (r.points.length > 1) {
          final path = polygon(r.points, close: r.mode == PlanMode.area);
          if (r.mode == PlanMode.area) canvas.drawPath(path, fill);
          canvas.drawPath(path, line);
        }
        for (final q in r.points) {
          canvas.drawCircle(at(q), 5, line);
        }
        if (r.mode == PlanMode.distance) {
          // Por encima de la línea, para no tapar los puntos marcados.
          final mid = (at(r.points[0]) + at(r.points[1])) / 2;
          _label(canvas, c.len(r.length, r.view), mid.translate(0, -26));
        }
      }
      if (c.points.isNotEmpty) {
        if (c.mode == PlanMode.area && !c.calibrating && c.points.length > 2) {
          canvas.drawPath(polygon(c.points, close: true), fill);
        }
        canvas.drawPath(polygon(c.points), line);
        for (final q in c.points) {
          canvas.drawCircle(at(q), 6, line);
        }
      }
    }

    if (c.spots.isNotEmpty) {
      final q = at(c.spots[c.spot]);
      canvas.drawCircle(q, 26, stroke(DT.orange, 3));
      canvas.drawCircle(q, 3, Paint()..color = DT.orange);
    }

    final aim = c.aim;
    if (aim != null) {
      final q = at((aim.x, aim.y));
      final mark = stroke(DT.orange, 2.5);
      switch (aim.kind) {
        case SnapKind.endpoint:
          canvas.drawRect(Rect.fromCircle(center: q, radius: 8), mark);
        case SnapKind.midpoint:
          canvas.drawPath(
            Path()
              ..moveTo(q.dx, q.dy - 9)
              ..lineTo(q.dx + 9, q.dy + 7)
              ..lineTo(q.dx - 9, q.dy + 7)
              ..close(),
            mark,
          );
        case SnapKind.centre:
          canvas.drawCircle(q, 9, mark);
        case SnapKind.intersection:
          canvas.drawLine(q.translate(-8, -8), q.translate(8, 8), mark);
          canvas.drawLine(q.translate(-8, 8), q.translate(8, -8), mark);
        case SnapKind.onLine || SnapKind.free:
          canvas.drawLine(q.translate(-10, 0), q.translate(10, 0), mark);
          canvas.drawLine(q.translate(0, -10), q.translate(0, 10), mark);
      }
    }
  }

  void _label(Canvas canvas, String text, Offset where) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(color: DT.mint, fontSize: 13, fontWeight: FontWeight.w700),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final box = Rect.fromCenter(center: where, width: tp.width + 14, height: tp.height + 6);
    canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(8)), Paint()..color = const Color(0xE6101B1F));
    tp.paint(canvas, box.topLeft + const Offset(7, 3));
  }

  @override
  bool shouldRepaint(covariant PlanOverlay old) => true;
}

/// Lupa encima del dedo, con el nombre del punto al que se engancha.
class PlanLoupe extends StatelessWidget {
  const PlanLoupe({super.key, required this.cam, required this.c});
  final OrbitCamera cam;
  final PlanController c;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final aim = c.aim, finger = c.finger;
        if (aim == null || finger == null) return const SizedBox.shrink();
        const size = 136.0;
        final m = cam.projection(box.maxWidth / box.maxHeight) * cam.viewMatrix();
        final v = vm.Vector4(aim.x, aim.y, 0, 1)..applyMatrix4(m);
        final target = Offset((v.x / v.w * 0.5 + 0.5) * box.maxWidth, (1 - (v.y / v.w * 0.5 + 0.5)) * box.maxHeight);
        // Encima del dedo; si no cabe, debajo.
        final centre = Offset(
          finger.dx.clamp(size / 2, box.maxWidth - size / 2),
          finger.dy > size + 60 ? finger.dy - 120 : finger.dy + 120,
        );
        return Stack(
          children: [
            Positioned(
              left: centre.dx - size / 2,
              top: centre.dy - size / 2,
              child: IgnorePointer(
                child: RawMagnifier(
                  size: const Size.square(size),
                  magnificationScale: 2.5,
                  focalPointOffset: target - centre,
                  decoration: const MagnifierDecoration(
                    shape: CircleBorder(side: BorderSide(color: DT.mint, width: 2)),
                  ),
                ),
              ),
            ),
            Positioned(
              left: centre.dx - 100,
              width: 200,
              top: centre.dy + size / 2 - 22,
              child: IgnorePointer(
                child: Center(
                  child: Glass(
                    radius: 12,
                    color: const Color(0xF2101B1F),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    child: Text(aim.prim >= 0 && c.geo.objectOf(aim.prim).type == 'POINT' ? tr('Punto') : snapName(aim.kind), style: const TextStyle(fontSize: 12.5, color: DT.mint)),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

/// Tarjeta inferior: la herramienta de medir o lo que se ha tocado.
class PlanCard extends StatelessWidget {
  const PlanCard({super.key, required this.c, required this.onLayers});
  final PlanController c;

  /// Tras encender o apagar capas desde la tarjeta.
  final VoidCallback onLayers;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([c, c.units]),
    builder: (context, _) {
      if (!c.measuring && !c.hasSelection && c.spots.isEmpty) return const SizedBox.shrink();
      return Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: Glass(
            radius: 22,
            color: const Color(0xF0101B1F),
            padding: const EdgeInsets.fromLTRB(14, 8, 8, 10),
            child: c.measuring
                ? _measure(context)
                : c.spots.isNotEmpty
                ? _spot()
                : _selection(context),
          ),
        ),
      );
    },
  );

  Widget _close(VoidCallback onTap) => IconButton(
    onPressed: onTap,
    tooltip: tr('Cerrar'),
    visualDensity: VisualDensity.compact,
    icon: const Icon(Icons.close_rounded, size: 20),
  );

  Widget _spot() => Row(
    children: [
      Expanded(
        child: Text(
          '${c.spotsTitle}  ·  ${tr('{i} de {n}', {'i': c.spot + 1, 'n': c.spots.length})}',
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: DT.orangeSoft),
        ),
      ),
      if (c.spots.length > 1) ...[
        IconButton(
          onPressed: () => c.goSpot(c.spot - 1),
          tooltip: tr('Anterior'),
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        IconButton(
          onPressed: () => c.goSpot(c.spot + 1),
          tooltip: tr('Siguiente'),
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
      _close(c.closeSpots),
    ],
  );

  Widget _measure(BuildContext context) {
    final r = c.points.isEmpty && !c.calibrating ? c.result : null;
    final names = [tr('Distancia'), tr('Continua'), tr('Área'), tr('Radio'), tr('Ángulo'), tr('Punto')];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final m in PlanMode.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(names[m.index]),
                          showCheckmark: false,
                          selected: !c.calibrating && c.mode == m,
                          onSelected: (_) => c.setMode(m),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            _close(c.toggle),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6, right: 6),
          child: Text(
            r != null ? c.describe(r) : c.note ?? c.hint,
            style: TextStyle(
              color: r == null && c.note != null ? DT.orangeSoft : DT.mint,
              fontSize: 14,
              fontWeight: FontWeight.w600,
              height: 1.35,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        if (r != null && c.note != null) Text(c.note!, style: const TextStyle(color: DT.orangeSoft, fontSize: 13)),
        if (c.scale != 1)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(c.scaleText, style: const TextStyle(color: DT.orangeSoft, fontSize: 12.5)),
          ),
        Wrap(
          spacing: 4,
          children: [
            if (c.canFinish)
              FilledButton.tonal(
                onPressed: c.finish,
                child: Text(c.mode == PlanMode.area ? tr('Cerrar contorno') : tr('Hecho')),
              ),
            if (c.points.isNotEmpty) TextButton(onPressed: c.undo, child: Text(tr('Deshacer'))),
            if (!c.calibrating)
              TextButton(onPressed: c.calibrate, child: Text(tr('Comprobar escala'))),
            if (c.calibrating) TextButton(onPressed: c.cancelScale, child: Text(tr('Cancelar'))),
            if (c.scale != 1) TextButton(onPressed: c.resetScale, child: Text(tr('Quitar escala'))),
            if (c.saved.isNotEmpty)
              TextButton(
                onPressed: () => _showList(context),
                child: Text(tr('Medidas ({n})', {'n': c.saved.length})),
              ),
          ],
        ),
      ],
    );
  }

  Future<void> _showList(BuildContext context) => showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Medidas ({n})', {'n': c.saved.length})),
      content: SizedBox(width: 520, child: SingleChildScrollView(child: SelectableText(c.listText))),
      actions: [
        TextButton(
          onPressed: () {
            c.clearSaved();
            Navigator.pop(ctx);
          },
          child: Text(tr('Borrar todas')),
        ),
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: c.listText));
            if (ctx.mounted) Navigator.pop(ctx);
          },
          child: Text(tr('Copiar')),
        ),
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cerrar'))),
      ],
    ),
  );

  Widget _selection(BuildContext context) {
    final g = c.geo;
    final o = c.object;
    final text = c.selectedText;
    final dim = o?.dim;
    final facts = <String>[];
    // Textos que lleva el objeto tocado (en una cota, el número que se ve).
    final written = o == null
        ? text?.text ?? ''
        : [for (final t in c.doc.texts) if (t.object == c.selected) t.text].join('\n');
    if (o != null && o.count > 0) {
      final prims = [for (var i = o.first; i < o.first + o.count; i++) i];
      final approx = prims.any((i) => g.type(i) == kChord) ? '≈ ' : '';
      final v = o.viewport;
      if ((o.type == 'CIRCLE' || o.type == 'ARC') && g.type(o.first) == kArc) {
        facts.add(tr('Radio {r}  ·  diámetro {d}', {
          'r': c.len(g.p[o.first * 5 + 2], v),
          'd': c.len(g.p[o.first * 5 + 2] * 2, v),
        }));
      }
      if (o.type == 'POINT') {
        final (x, y) = c.coordinates((g.p[o.first * 5], g.p[o.first * 5 + 1]), v);
        facts.add('X $x  ·  Y $y');
      }
      if (const {'LINE', 'CIRCLE', 'ARC', 'ELLIPSE', 'LWPOLYLINE', 'POLYLINE', 'SPLINE'}.contains(o.type)) {
        facts.add('$approx${tr('Longitud {l}', {'l': c.len(g.objectLength(o), v)})}');
        final closed = g.closedObject(o, math.max(c.doc.lines.bounds.radius * 2e-6, 1e-9));
        if (closed != null) facts.add('$approx${tr('Área {a}', {'a': c.area(closed.area, v)})}');
      }
      if (c.doc.sheet >= 0 && facts.isNotEmpty) {
        facts.add(c.onPaper(v) ? tr('Medida sobre la hoja') : tr('Medida en el modelo'));
        if (o.clipped) facts.add(tr('Solo la parte que enseña la ventana'));
      }
    }
    String? measured;
    if (dim != null) {
      final real = dim.real;
      if (real != null) {
        final scaled = !dim.angular && dim.factor > 0 && dim.factor != 1;
        measured = dim.angular
            ? c.deg(real)
            : scaled
            ? tr('{v} (escala de cotas × {k})', {
                'v': LengthUnit.numText(real, 2),
                'k': LengthUnit.numText(dim.factor, 4),
              })
            // Una cota puesta sobre la hoja no dice en qué unidad está su número.
            : c.onPaper(o!.viewport)
            ? LengthUnit.numText(real, 2)
            : c._plain(real);
      }
    }
    const style = TextStyle(fontSize: 13.5, height: 1.35, fontFeatures: [FontFeature.tabularFigures()]);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                _typeName(o?.type ?? 'TEXT'),
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: DT.orangeSoft),
              ),
            ),
            _close(c.clearSelection),
          ],
        ),
        if (c.selectedLayer != null) Text(tr('Capa: {c}', {'c': c.selectedLayer!}), style: style),
        if (o != null && o.block.isNotEmpty) Text(tr('Bloque: {b}', {'b': o.block}), style: style),
        for (final f in facts) Text(f, style: style),
        if (c.scale != 1 && facts.isNotEmpty)
          Text(c.scaleText, style: const TextStyle(color: DT.orangeSoft, fontSize: 12.5)),
        if (dim != null) ...[
          if (written.isNotEmpty) Text(tr('Pone: {t}', {'t': written}), style: style),
          if (measured != null) Text(tr('Mide: {m}', {'m': measured}), style: style),
          if (dim.mismatch)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                tr('Ojo: el texto de esta cota está escrito a mano y no coincide con lo que mide.'),
                style: style.copyWith(color: DT.orange, fontWeight: FontWeight.w600),
              ),
            ),
        ] else if (written.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 120),
            child: SingleChildScrollView(child: SelectableText(written, style: style)),
          ),
        if (c.selectedLayer != null)
          Wrap(
            spacing: 4,
            children: [
              TextButton(
                onPressed: () {
                  c.soloLayer();
                  onLayers();
                },
                child: Text(tr('Solo esta capa del plano')),
              ),
              TextButton(
                onPressed: () {
                  c.hideLayer();
                  onLayers();
                },
                child: Text(tr('Apagar capa')),
              ),
            ],
          ),
      ],
    );
  }
}

/// Número tecleado: «1.234,5», «1,234.5», «1 234,5» o «12,5». Con los dos signos, el último es el decimal.
double? parseTyped(String text) {
  var s = text.replaceAll(RegExp(r'\s'), '');
  final comma = s.lastIndexOf(','), dot = s.lastIndexOf('.');
  if (comma >= 0 && dot >= 0) s = s.replaceAll(comma > dot ? '.' : ',', '');
  return double.tryParse(s.replaceAll(',', '.'));
}

/// Pide la medida real tras marcar sus dos extremos.
Future<void> askRealLength(BuildContext context, PlanController c) async {
  final input = TextEditingController();
  final value = await showDialog<double>(
    context: context,
    builder: (ctx) {
      void accept() {
        final v = parseTyped(input.text);
        if (v != null) Navigator.pop(ctx, v);
      }
      return AlertDialog(
        title: Text(tr('¿Cuánto mide de verdad?')),
        content: TextField(
          controller: input,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onSubmitted: (_) => accept(),
          decoration: InputDecoration(
            suffixText: c.units.unitDeclared ? c.units.displayUnit.symbol : null,
            helperText: tr('El plano marca {d}', {
              'd': c.len(distance(c.points[0], c.points[1]), c.viewOf(c.points)),
            }),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancelar'))),
          TextButton(onPressed: accept, child: Text(tr('Aplicar'))),
        ],
      );
    },
  );
  value == null ? c.cancelScale() : c.applyScale(value);
}

String _capital(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

/// Mensaje para quien envió el plano: qué falta y cómo mandarlo completo.
String missingRequest(DrawingDocument d) {
  final v = d.info!;
  return [
    tr('He abierto el plano «{f}» y no se ve completo.', {'f': d.name}),
    if (v.missingFiles.isNotEmpty) tr('Archivos que faltan: {l}.', {'l': v.missingFiles.keys.join(', ')}),
    if (v.counts.isNotEmpty)
      tr('No se dibuja: {l}.', {'l': [for (final e in v.counts.entries) '${e.key} (${e.value})'].join(', ')}),
    if (v.missingFiles.isNotEmpty) tr('¿Puedes enviarlo empaquetado con ETRANSMIT, que incluye esos archivos?'),
    if (v.counts.containsKey(tr('objetos de otro programa (proxy)')))
      tr('Para los objetos de otro programa: guárdalo con PROXYGRAPHICS en 1 o, si es de AutoCAD Architecture o MEP, expórtalo con EXPORTTOAUTOCAD.'),
  ].join('\n');
}

/// Hoja «Qué no se ve» de un plano: lo que no se dibuja, lo que no viene, lo que su autor
/// dejó oculto y qué archivo es.
bool hasSheetChoice(DrawingDocument d) => d.sheets.length + (d.hasModel ? 1 : 0) > 1;

String sheetName(DrawingDocument d, int i) => i < 0 || i >= d.sheets.length ? tr('Modelo') : d.sheets[i];

/// El modelo (-1) y cada presentación.
Future<void> showSheetsSheet(BuildContext context, DrawingDocument d, void Function(int) onPick) => dovexaSheet(
  context,
  Builder(
    builder: (context) => Material(
      type: MaterialType.transparency,
      child: ListView(
        shrinkWrap: true,
        children: [
          Text(tr('Presentaciones'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          for (var i = d.hasModel ? -1 : 0; i < d.sheets.length; i++)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(i < 0 ? Icons.grid_4x4_rounded : Icons.article_outlined),
              title: Text(sheetName(d, i)),
              trailing: i == d.sheet ? const Icon(Icons.check_rounded, color: DT.mint) : null,
              onTap: () {
                Navigator.pop(context);
                onPick(i);
              },
            ),
        ],
      ),
    ),
  ),
);

Future<void> showMissingSheet(BuildContext context, PlanController c, VoidCallback onLayers) {
  final d = c.doc, v = d.info;
  if (v == null) return Future.value();
  const muted = TextStyle(color: DT.muted, fontSize: 12.5);
  const link = TextStyle(color: DT.mint, fontWeight: FontWeight.w700);
  final hidden = [for (final l in d.layers) if (l.off || l.frozen) l];
  final off = hidden.any((l) => !l.on);

  return dovexaSheet(
    context,
    Builder(
      builder: (context) {
        void see(String title, List<(double, double)> at) {
          Navigator.pop(context);
          c.showSpots(title, at);
        }

        Widget row(String name, {String? sub, Widget? end}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [Text(name), if (sub != null) Text(sub, style: muted)],
                  ),
                ),
                const SizedBox(width: 12),
                ?end,
              ],
            ),
          ),
        );

        Widget seeButton(String title, List<(double, double)> at) =>
            TextButton(onPressed: () => see(title, at), child: Text(tr('Ver'), style: link));

        final files = [
          for (final e in v.missingFiles.entries)
            row(
              e.key,
              sub: switch (e.value) {
                'xref' => tr('referencia externa'),
                'image' => tr('imagen'),
                _ => tr('calco'),
              },
              end: Text(tr('falta'), style: const TextStyle(color: DT.orangeSoft, fontWeight: FontWeight.w600)),
            ),
          for (final f in v.fonts) row(f, sub: tr('fuente'), end: Text(tr('sustituida'), style: muted)),
        ];
        final complete = v.counts.isEmpty && v.missingFiles.isEmpty;

        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              sheetTitle(tr('Qué no se ve')),
              if (d.truncated) Text(tr('El archivo está dañado o incompleto'), style: const TextStyle(color: DT.orangeSoft)),
              if (complete) Text(tr('Se ha dibujado todo lo que el lector ha encontrado.'), style: muted),
              if (v.counts.isNotEmpty) ...[
                sheetLabel(tr('SIN DIBUJAR')),
                for (final e in v.counts.entries)
                  row(
                    _capital(e.key),
                    end: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('${e.value}', style: muted),
                        if (v.places[e.key] != null) seeButton(_capital(e.key), v.places[e.key]!),
                      ],
                    ),
                  ),
              ],
              if (files.isNotEmpty) ...[sheetLabel(tr('EL PLANO LOS PIDE Y NO VIENEN')), ...files],
              if (v.far.isNotEmpty) ...[
                sheetLabel(tr('FUERA DEL ENCUADRE')),
                row(tr('Objetos sueltos lejos del plano'), end: seeButton(tr('Objetos sueltos lejos del plano'), v.far)),
              ],
              if (hidden.isNotEmpty) ...[
                sheetLabel(tr('CAPAS OCULTAS EN EL ARCHIVO')),
                row(
                  hidden.length == 1 ? tr('1 capa') : tr('{n} capas del plano', {'n': hidden.length}),
                  end: off
                      ? TextButton(
                          onPressed: () {
                            for (final l in hidden) {
                              l.on = true;
                            }
                            d.applyLayers();
                            c.layersChanged();
                            onLayers();
                            Navigator.pop(context);
                          },
                          child: Text(tr('Encender'), style: link),
                        )
                      : Text(tr('encendidas'), style: muted),
                ),
              ],
              if (d.viewsUnclipped > 0) ...[
                sheetLabel(tr('DISTINTO DEL ORIGINAL')),
                row(
                  tr('Ventanas con recorte no rectangular'),
                  sub: tr('Se recortan a su rectángulo'),
                  end: Text('${d.viewsUnclipped}', style: muted),
                ),
              ],
              sheetLabel(tr('SOBRE EL ARCHIVO')),
              if (v.generator != null) sheetRow(tr('Versión'), v.generator!),
              sheetRow(tr('Unidad'), c.units.unitDeclared ? c.units.unit.name : tr('sin indicar')),
              for (final (key, label) in [
                ('title', tr('Título')),
                ('subject', tr('Asunto')),
                ('author', tr('Autor')),
                ('keywords', tr('Palabras clave')),
                ('comments', tr('Comentarios')),
                ('savedby', tr('Guardado por')),
              ])
                if (v.about[key] case final value?) sheetRow(label, value),
              if (v.saved case final day?) sheetRow(tr('Modificado'), MaterialLocalizations.of(context).formatCompactDate(day)),
              if (!complete) ...[
                const SizedBox(height: 14),
                OutlinedButton(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: missingRequest(d)));
                    if (!context.mounted) return;
                    final messenger = ScaffoldMessenger.of(context);
                    Navigator.pop(context);
                    messenger.showSnackBar(SnackBar(content: Text(tr('Mensaje copiado'))));
                  },
                  child: Text(tr('Copiar para pedirlo')),
                ),
                const SizedBox(height: 6),
                Text(tr('Prepara el mensaje para quien te envió el plano.'), style: muted),
              ],
            ],
          ),
        );
      },
    ),
  );
}

/// Barra de «Buscar texto»: ocupa el sitio de la cabecera mientras se busca.
class PlanSearchBar extends StatefulWidget {
  const PlanSearchBar({super.key, required this.c, required this.onLayers});
  final PlanController c;
  final VoidCallback onLayers;

  @override
  State<PlanSearchBar> createState() => _PlanSearchBarState();
}

class _PlanSearchBarState extends State<PlanSearchBar> {
  late final _text = TextEditingController(text: widget.c.query);
  final _focus = FocusNode();

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// El teclado tapa medio plano: se quita antes de enseñar el sitio.
  void _go(int i) {
    _focus.unfocus();
    widget.c.goMatch(i);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.c,
    builder: (context, _) {
      final c = widget.c;
      final n = c.found.length;
      final hidden = c.foundAt < 0 ? const <String>[] : c.hiddenLayersOf(c.found[c.foundAt]);
      return Glass(
        radius: 22,
        color: const Color(0xF0101B1F),
        padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.search_rounded, size: 20, color: DT.muted),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _text,
                    focusNode: _focus,
                    autofocus: c.query.isEmpty,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(hintText: tr('Buscar texto'), border: InputBorder.none),
                    onChanged: c.search,
                    onSubmitted: (_) => _go(c.foundAt + 1),
                  ),
                ),
                if (c.query.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Text(
                      n == 0
                          ? tr('Sin resultados')
                          : c.foundAt >= 0
                          ? tr('{i} de {n}', {'i': c.foundAt + 1, 'n': n})
                          : n == 1
                          ? tr('1 resultado')
                          : tr('{n} resultados', {'n': n}),
                      style: const TextStyle(color: DT.orangeSoft, fontSize: 13.5),
                    ),
                  ),
                IconButton(
                  onPressed: n == 0 ? null : () => _go(c.foundAt < 0 ? n - 1 : c.foundAt - 1),
                  tooltip: tr('Anterior'),
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
                IconButton(
                  onPressed: n == 0 ? null : () => _go(c.foundAt + 1),
                  tooltip: tr('Siguiente'),
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
                IconButton(onPressed: c.closeSearch, tooltip: tr('Cerrar'), icon: const Icon(Icons.close_rounded, size: 20)),
              ],
            ),
            if (hidden.isNotEmpty)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      tr('En una capa apagada: {c}', {'c': hidden.join(', ')}),
                      style: const TextStyle(color: DT.orangeSoft, fontSize: 13),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      c.turnOn(hidden);
                      widget.onLayers();
                    },
                    child: Text(tr('Encender')),
                  ),
                ],
              ),
            if (n == 0 && c.query.trim().isNotEmpty && hasSheetChoice(c.doc))
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  tr('Se busca solo en lo que se está viendo: {v}.', {'v': sheetName(c.doc, c.doc.sheet)}),
                  style: const TextStyle(color: DT.muted, fontSize: 13),
                ),
              ),
          ],
        ),
      );
    },
  );
}
