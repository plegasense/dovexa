/// Geometría exacta de un plano (DWG) para medir y para saber qué se toca.
/// En doble precisión y relativa a [LineSet.origin], como las líneas que se pintan.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'lines.dart';

typedef Pt = (double, double);

const kLine = 0; // x0, y0, x1, y1
const kArc = 1; // cx, cy, radio, ángulo inicial, barrido (con signo)
const kChord = 2; // trozo recto de una curva (elipse, spline): x0, y0, x1, y1
const kCentre = 3; // centro de una curva sin arco exacto: x, y
const kStartsCurve = 4, kEndsCurve = 8; // extremos reales de una curva en cuerdas

const _full = 2 * math.pi - 1e-9;

/// Rectángulo (x0, y0, x1, y1).
typedef Box = (double, double, double, double);

bool inBox(Box r, double x, double y, [double tol = 0]) =>
    x >= r.$1 - tol && x <= r.$3 + tol && y >= r.$2 - tol && y <= r.$4 + tol;

/// La parte del segmento que cae dentro de [r] (Liang-Barsky); null si ninguna.
(double, double, double, double)? clipLine(Box r, double x0, double y0, double x1, double y1) {
  final dx = x1 - x0, dy = y1 - y0;
  var a = 0.0, b = 1.0;
  for (final (p, q) in [(-dx, x0 - r.$1), (dx, r.$3 - x0), (-dy, y0 - r.$2), (dy, r.$4 - y0)]) {
    if (p == 0) {
      if (q < 0) return null;
      continue;
    }
    final t = q / p;
    if (p < 0) {
      if (t > a) a = t;
    } else if (t < b) {
      b = t;
    }
  }
  if (a > b) return null;
  return (
    a > 0 ? x0 + dx * a : x0,
    a > 0 ? y0 + dy * a : y0,
    b < 1 ? x0 + dx * b : x1,
    b < 1 ? y0 + dy * b : y1,
  );
}

/// La parte del polígono que cae dentro de [r] (Sutherland-Hodgman); vacía si ninguna.
List<Pt> clipPolygon(Box r, List<Pt> pts) {
  var out = pts;
  for (var side = 0; side < 4 && out.isNotEmpty; side++) {
    double inside((double, double) p) => switch (side) {
      0 => p.$1 - r.$1,
      1 => r.$3 - p.$1,
      2 => p.$2 - r.$2,
      _ => r.$4 - p.$2,
    };
    final next = <Pt>[];
    for (var i = 0; i < out.length; i++) {
      final a = out[(i + out.length - 1) % out.length], b = out[i];
      final da = inside(a), db = inside(b);
      if ((da < 0) != (db < 0)) {
        final t = da / (da - db);
        next.add((a.$1 + (b.$1 - a.$1) * t, a.$2 + (b.$2 - a.$2) * t));
      }
      if (db >= 0) next.add(b);
    }
    out = next;
  }
  return out;
}

/// Ventana gráfica de una presentación: dónde está en la hoja y a qué escala enseña el modelo.
class PlanViewport {
  PlanViewport(this.box, this.scale, [this.m = const [1, 0, 0, 1, 0, 0]]);
  Box box;

  /// Unidades de la hoja por cada unidad del modelo.
  final double scale;

  /// Del modelo a la hoja, en coordenadas del archivo: x' = a·x + c·y + e, y' = b·x + d·y + f
  /// (guardado como [a, b, c, d, e, f]).
  final List<double> m;

  Pt toModel(Pt paper) {
    final [a, b, c, d, e, f] = m;
    final det = a * d - b * c, x = paper.$1 - e, y = paper.$2 - f;
    return ((d * x - c * y) / det, (a * y - b * x) / det);
  }
}

/// Lo que dice una cota y lo que mide.
class PlanDim {
  PlanDim(this.type, this.measurement, this.factor, this.text);

  /// Tipo de DXF: 0 girada, 1 alineada, 2 y 5 angular, 3 diámetro, 4 radio, 6 ordenada.
  final int type;

  /// Medida guardada por el programa (unidades del dibujo; radianes en las angulares). 0: no la trae.
  final double measurement;

  /// Factor de escala de las cotas (DIMLFAC).
  final double factor;

  /// Texto puesto a mano en lugar de la medida; vacío si la cota enseña la medida.
  final String text;

  bool get angular => type == 2 || type == 5;

  /// La medida real tal como la debe escribir la cota (grados en las angulares).
  double? get real {
    if (!measurement.isFinite || measurement <= 0) return null;
    if (angular) return measurement * 180 / math.pi;
    // Un factor negativo solo vale en las presentaciones.
    return measurement * (factor > 0 ? factor : 1);
  }

  /// El texto puesto a mano lleva números y ninguno es la medida.
  bool get mismatch {
    final r = real;
    if (r == null || text.isEmpty || text.contains('<>')) return false;
    var any = false;
    for (final m in RegExp(r'\d+(?:[.,]\d+)?').allMatches(text)) {
      final s = m[0]!.replaceAll(',', '.');
      final dot = s.indexOf('.');
      // Media unidad de la última cifra escrita.
      final slack = 0.5 * math.pow(10, dot < 0 ? 0 : dot - s.length + 1);
      if ((double.parse(s) - r).abs() <= slack + 1e-9) return false;
      any = true;
    }
    return any;
  }
}

/// Objeto del plano al que pertenecen unas primitivas y textos.
class PlanObject {
  PlanObject(this.type, this.layer, this.gate, {this.block = '', this.dim});
  final String type, layer;

  /// Ver [LineGroup.gate].
  final String gate;

  /// Bloque insertado del que forma parte (vacío si va suelto o el bloque es anónimo).
  final String block;
  final PlanDim? dim;

  /// Sus primitivas: [first] y las [count] - 1 siguientes.
  int first = 0, count = 0;

  /// Ventana gráfica por la que se ve (índice en [PlanGeometry.viewports]); -1: va suelto.
  int viewport = -1;

  /// La ventana lo recorta: lo que hay es solo la parte que se ve.
  bool clipped = false;
}

/// Va acumulando la geometría mientras se lee el plano.
class PlanBuilder {
  // Por primitiva: sus cinco números, su clase y su objeto.
  final Doubles _p = Doubles();
  final List<PlanObject> objects = [];
  final List<PlanViewport> viewports = [];

  /// La ventana por la que se está dibujando; -1: ninguna. Lo que cae fuera se recorta.
  int viewport = -1;
  Box? get clip => viewport < 0 ? null : viewports[viewport].box;

  int begin(PlanObject o) {
    o
      ..first = _p.length ~/ 7
      ..viewport = viewport;
    objects.add(o);
    return objects.length - 1;
  }

  void _add(int kind, double a, double b, double c, double d, double e) {
    if (objects.isEmpty) return;
    final k = _p.take(7);
    final d7 = _p.data;
    d7[k] = a;
    d7[k + 1] = b;
    d7[k + 2] = c;
    d7[k + 3] = d;
    d7[k + 4] = e;
    d7[k + 5] = kind.toDouble();
    d7[k + 6] = objects.length - 1.0;
    objects.last.count++;
  }

  void line(double x0, double y0, double x1, double y1) => _segment(kLine, x0, y0, x1, y1);

  void _segment(int kind, double x0, double y0, double x1, double y1) {
    final r = clip;
    if (r != null) {
      final c = clipLine(r, x0, y0, x1, y1);
      final cutStart = c == null || c.$1 != x0 || c.$2 != y0;
      final cutEnd = c == null || c.$3 != x1 || c.$4 != y1;
      if ((cutStart || cutEnd) && objects.isNotEmpty) objects.last.clipped = true;
      if (c == null) return;
      // Un extremo cortado por la ventana no es un extremo de la curva.
      if (cutStart) kind &= ~kStartsCurve;
      if (cutEnd) kind &= ~kEndsCurve;
      (x0, y0, x1, y1) = c;
    }
    if (x0 != x1 || y0 != y1) _add(kind, x0, y0, x1, y1, 0);
  }

  void arc(double cx, double cy, double r, double a0, double sweep) {
    if (!(r > 0) || sweep == 0) return;
    final box = clip;
    if (box == null) {
      _add(kArc, cx, cy, r, a0, sweep);
      return;
    }
    // Se parte donde cruza los lados de la ventana y se queda lo de dentro, como arcos exactos.
    final span = math.min(sweep.abs(), 2 * math.pi), way = sweep.sign;
    final cuts = <double>[0, span];
    void cut(double angle) {
      final t = ((angle - a0) * way) % (2 * math.pi);
      if (t > 1e-12 && t < span - 1e-12) cuts.add(t);
    }

    for (final x in [box.$1, box.$3]) {
      final c = (x - cx) / r;
      if (c.abs() <= 1) {
        cut(math.acos(c));
        cut(-math.acos(c));
      }
    }
    for (final y in [box.$2, box.$4]) {
      final c = (y - cy) / r;
      if (c.abs() <= 1) {
        cut(math.asin(c));
        cut(math.pi - math.asin(c));
      }
    }
    cuts.sort();
    double? from;
    var kept = 0.0;
    for (var i = 0; i + 1 < cuts.length; i++) {
      final mid = a0 + way * (cuts[i] + cuts[i + 1]) / 2;
      final inside = inBox(box, cx + r * math.cos(mid), cy + r * math.sin(mid));
      if (inside) from ??= cuts[i];
      if (from != null && (!inside || i + 2 == cuts.length)) {
        final to = inside ? cuts[i + 1] : cuts[i];
        if (to > from) _add(kArc, cx, cy, r, a0 + way * from, way * (to - from));
        kept += to - from;
        from = null;
      }
    }
    if (kept < span - 1e-9 && objects.isNotEmpty) objects.last.clipped = true;
  }

  void centre(double x, double y) {
    final r = clip;
    if (r == null || inBox(r, x, y)) _add(kCentre, x, y, 0, 0, 0);
  }

  /// [pts] (x, y, x, y…) son cuerdas de una misma curva.
  void curve(List<double> pts) {
    final n = pts.length ~/ 2;
    if (n < 2) return;
    final closed = (pts[0] - pts[n * 2 - 2]).abs() + (pts[1] - pts[n * 2 - 1]).abs() < 1e-9;
    for (var i = 0; i + 1 < n; i++) {
      var k = kChord;
      if (!closed && i == 0) k |= kStartsCurve;
      if (!closed && i == n - 2) k |= kEndsCurve;
      _segment(k, pts[i * 2], pts[i * 2 + 1], pts[i * 2 + 2], pts[i * 2 + 3]);
    }
  }

  /// Termina, restando el origen local (ox, oy).
  PlanGeometry build(double ox, double oy) {
    final all = _p.values, n = _p.length ~/ 7;
    final p = Float64List(n * 5), kind = Uint8List(n), obj = Int32List(n);
    for (var i = 0; i < n; i++) {
      final from = i * 7, k = i * 5;
      kind[i] = all[from + 5].toInt();
      obj[i] = all[from + 6].toInt();
      final ends = (kind[i] & 3) == kLine || (kind[i] & 3) == kChord;
      p[k] = all[from] - ox;
      p[k + 1] = all[from + 1] - oy;
      p[k + 2] = all[from + 2] - (ends ? ox : 0);
      p[k + 3] = all[from + 3] - (ends ? oy : 0);
      p[k + 4] = all[from + 4];
    }
    for (final v in viewports) {
      final (x0, y0, x1, y1) = v.box;
      v.box = (x0 - ox, y0 - oy, x1 - ox, y1 - oy);
    }
    return PlanGeometry(p, kind, obj, objects, viewports);
  }
}

enum SnapKind { endpoint, intersection, midpoint, centre, onLine, free }

class Snap {
  const Snap(this.x, this.y, this.kind, [this.prim = -1]);
  final double x, y;
  final SnapKind kind;
  final int prim;
}

/// Contorno cerrado: área, perímetro y las primitivas que lo forman.
class Contour {
  const Contour(this.area, this.perimeter, this.prims, this.approx);
  final double area, perimeter;
  final List<int> prims;

  /// Lleva curvas medidas por cuerdas.
  final bool approx;
}

double distance(Pt a, Pt b) => math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2));

/// Área y perímetro de un polígono dado por sus esquinas.
(double, double) polygonArea(List<Pt> p) {
  var a = 0.0, l = 0.0;
  for (var i = 0; i < p.length; i++) {
    final q = p[(i + 1) % p.length];
    a += p[i].$1 * q.$2 - q.$1 * p[i].$2;
    l += distance(p[i], q);
  }
  return (a.abs() / 2, l);
}

/// Ángulo en [v] entre los lados hacia [a] y [b], de 0 a 180 grados.
double angleAt(Pt a, Pt v, Pt b) {
  final x1 = a.$1 - v.$1, y1 = a.$2 - v.$2, x2 = b.$1 - v.$1, y2 = b.$2 - v.$2;
  return math.atan2((x1 * y2 - y1 * x2).abs(), x1 * x2 + y1 * y2) * 180 / math.pi;
}

class PlanGeometry {
  PlanGeometry(this.p, this.kind, this.obj, this.objects, [this.viewports = const []]);
  final List<PlanViewport> viewports;
  final Float64List p;
  final Uint8List kind;
  final Int32List obj;
  final List<PlanObject> objects;
  int get length => kind.length;

  int type(int i) => kind[i] & 3;
  PlanObject objectOf(int i) => objects[obj[i]];

  /// La ventana más pequeña que contiene todos los [points]; -1 si ninguna.
  int viewportOf(Iterable<Pt> points, double tol) {
    var best = -1;
    var area = double.infinity;
    for (var i = 0; i < viewports.length; i++) {
      final r = viewports[i].box;
      final a = (r.$3 - r.$1) * (r.$4 - r.$2);
      if (a < area && points.every((q) => inBox(r, q.$1, q.$2, tol))) {
        best = i;
        area = a;
      }
    }
    return best;
  }

  Pt _onArc(int i, double a) => (p[i * 5] + p[i * 5 + 2] * math.cos(a), p[i * 5 + 1] + p[i * 5 + 2] * math.sin(a));

  Pt start(int i) => type(i) == kArc ? _onArc(i, p[i * 5 + 3]) : (p[i * 5], p[i * 5 + 1]);

  Pt end(int i) => switch (type(i)) {
    kArc => _onArc(i, p[i * 5 + 3] + p[i * 5 + 4]),
    kCentre => (p[i * 5], p[i * 5 + 1]),
    _ => (p[i * 5 + 2], p[i * 5 + 3]),
  };

  double lengthOf(int i) => switch (type(i)) {
    kArc => p[i * 5 + 2] * p[i * 5 + 4].abs(),
    kCentre => 0,
    _ => distance(start(i), end(i)),
  };

  double objectLength(PlanObject o) {
    var l = 0.0;
    for (var i = o.first; i < o.first + o.count; i++) {
      l += lengthOf(i);
    }
    return l;
  }

  /// El ángulo [a] cae dentro del arco [i].
  bool _inSweep(int i, double a) {
    final a0 = p[i * 5 + 3], s = p[i * 5 + 4];
    if (s.abs() >= _full) return true;
    var d = (s > 0 ? a - a0 : a0 - a) % (2 * math.pi);
    if (d > 2 * math.pi - 1e-9) d = 0;
    return d <= s.abs() + 1e-9;
  }

  /// Punto de la primitiva [i] más cercano a (x, y); null en las que no son trazo.
  Pt? nearest(int i, double x, double y) {
    final k = i * 5;
    switch (type(i)) {
      case kArc:
        final a = math.atan2(y - p[k + 1], x - p[k]);
        if (_inSweep(i, a)) return _onArc(i, a);
        final s = start(i), e = end(i);
        return distance(s, (x, y)) < distance(e, (x, y)) ? s : e;
      case kCentre:
        // Un punto del plano se puede tocar; el centro de una curva, no.
        return objectOf(i).type == 'POINT' ? (p[k], p[k + 1]) : null;
      default:
        final dx = p[k + 2] - p[k], dy = p[k + 3] - p[k + 1];
        final l2 = dx * dx + dy * dy;
        final t = l2 == 0 ? 0.0 : (((x - p[k]) * dx + (y - p[k + 1]) * dy) / l2).clamp(0.0, 1.0);
        return (p[k] + dx * t, p[k + 1] + dy * t);
    }
  }

  /// Descarte rápido: la primitiva no pasa a menos de [r] de (x, y).
  bool _far(int i, double x, double y, double r) {
    final k = i * 5;
    switch (type(i)) {
      case kArc:
        final reach = p[k + 2] + r;
        final dx = x - p[k], dy = y - p[k + 1];
        return dx.abs() > reach || dy.abs() > reach;
      case kCentre:
        return (x - p[k]).abs() > r || (y - p[k + 1]).abs() > r;
      default:
        final x0 = p[k], y0 = p[k + 1], x1 = p[k + 2], y1 = p[k + 3];
        return x < (x0 < x1 ? x0 : x1) - r ||
            x > (x0 > x1 ? x0 : x1) + r ||
            y < (y0 < y1 ? y0 : y1) - r ||
            y > (y0 > y1 ? y0 : y1) + r;
    }
  }

  /// La primitiva visible que pasa más cerca de (x, y), a menos de [r]; -1 si ninguna.
  int hit(double x, double y, double r, bool Function(PlanObject) visible) {
    var best = -1;
    var d = r;
    for (var i = 0; i < length; i++) {
      if (_far(i, x, y, d) || !visible(objectOf(i))) continue;
      final q = nearest(i, x, y);
      if (q == null) continue;
      final e = distance(q, (x, y));
      if (e <= d) {
        d = e;
        best = i;
      }
    }
    return best;
  }

  /// A qué se engancha un toque en (x, y) con un margen [r].
  Snap snap(double x, double y, double r, bool Function(PlanObject) visible) {
    final at = (x, y);
    // Lo dibujado manda sobre las cotas y sombreados: sus líneas empiezan a un pelo de la
    // esquina real y darían una medida casi buena.
    final geometry = <Snap>[], notes = <Snap>[];
    bool isNote(int i) => const {'DIMENSION', 'HATCH'}.contains(objectOf(i).type);
    final touching = <(double, int)>[];
    var line = const Snap(0, 0, SnapKind.free);
    var lineD = r;
    var lineNote = true;
    void offer(Pt q, SnapKind k, int i, [bool? note]) {
      if (distance(q, at) <= r) ((note ?? isNote(i)) ? notes : geometry).add(Snap(q.$1, q.$2, k, i));
    }

    for (var i = 0; i < length; i++) {
      if (_far(i, x, y, r) || !visible(objectOf(i))) continue;
      final t = type(i), k = i * 5;
      if (t == kCentre) {
        offer((p[k], p[k + 1]), SnapKind.centre, i);
        continue;
      }
      if (t == kArc) {
        offer((p[k], p[k + 1]), SnapKind.centre, i);
        if (p[k + 4].abs() < _full) {
          offer(start(i), SnapKind.endpoint, i);
          offer(end(i), SnapKind.endpoint, i);
          offer(_onArc(i, p[k + 3] + p[k + 4] / 2), SnapKind.midpoint, i);
        }
      } else if (t == kLine) {
        offer(start(i), SnapKind.endpoint, i);
        offer(end(i), SnapKind.endpoint, i);
        offer(((p[k] + p[k + 2]) / 2, (p[k + 1] + p[k + 3]) / 2), SnapKind.midpoint, i);
      } else {
        if (kind[i] & kStartsCurve != 0) offer(start(i), SnapKind.endpoint, i);
        if (kind[i] & kEndsCurve != 0) offer(end(i), SnapKind.endpoint, i);
      }
      final q = nearest(i, x, y)!;
      final d = distance(q, at);
      if (d <= r) {
        touching.add((d, i));
        final note = isNote(i);
        if (lineNote && !note || lineNote == note && d <= lineD) {
          lineNote = note;
          lineD = d;
          line = Snap(q.$1, q.$2, SnapKind.onLine, i);
        }
      }
    }
    // Cruces solo entre lo que pasa bajo el dedo (los 60 trazos más cercanos).
    touching.sort((a, b) => a.$1.compareTo(b.$1));
    final n = math.min(60, touching.length);
    for (var a = 0; a < n; a++) {
      for (var b = a + 1; b < n; b++) {
        final i = touching[a].$2, j = touching[b].$2;
        if (type(i) == kChord && type(j) == kChord && obj[i] == obj[j]) continue;
        for (final q in intersections(i, j)) {
          offer(q, SnapKind.intersection, i, isNote(i) || isNote(j));
        }
      }
    }
    final found = geometry.isEmpty ? notes : geometry;
    if (found.isEmpty) return line.kind == SnapKind.free ? Snap(x, y, SnapKind.free) : line;
    // El más cercano; entre casi iguales manda el orden de SnapKind.
    var near = double.infinity;
    for (final s in found) {
      near = math.min(near, distance((s.x, s.y), at));
    }
    Snap? best;
    for (final s in found) {
      if (distance((s.x, s.y), at) > near + r * 0.15) continue;
      if (best == null ||
          s.kind.index < best.kind.index ||
          s.kind == best.kind && distance((s.x, s.y), at) < distance((best.x, best.y), at)) {
        best = s;
      }
    }
    return best!;
  }

  /// Puntos en los que se cruzan dos trazos.
  List<Pt> intersections(int i, int j) {
    final ai = type(i) == kArc, aj = type(j) == kArc;
    if (ai && !aj) return intersections(j, i);
    final a = i * 5, b = j * 5;
    if (!ai && !aj) {
      final rx = p[a + 2] - p[a], ry = p[a + 3] - p[a + 1];
      final sx = p[b + 2] - p[b], sy = p[b + 3] - p[b + 1];
      final den = rx * sy - ry * sx;
      if (den.abs() <= 1e-12 * (rx.abs() + ry.abs()) * (sx.abs() + sy.abs())) return const [];
      final qx = p[b] - p[a], qy = p[b + 1] - p[a + 1];
      final t = (qx * sy - qy * sx) / den, u = (qx * ry - qy * rx) / den;
      if (t < -1e-9 || t > 1 + 1e-9 || u < -1e-9 || u > 1 + 1e-9) return const [];
      return [(p[a] + rx * t, p[a + 1] + ry * t)];
    }
    if (!ai) {
      // Recta i con arco j.
      final dx = p[a + 2] - p[a], dy = p[a + 3] - p[a + 1];
      final fx = p[a] - p[b], fy = p[a + 1] - p[b + 1], r = p[b + 2];
      final qa = dx * dx + dy * dy, qb = 2 * (fx * dx + fy * dy), qc = fx * fx + fy * fy - r * r;
      if (qa == 0) return const [];
      var disc = qb * qb - 4 * qa * qc;
      if (disc < -1e-9 * qa * r * r) return const [];
      disc = math.sqrt(math.max(0, disc));
      return [
        for (final t in {(-qb - disc) / (2 * qa), (-qb + disc) / (2 * qa)})
          if (t >= -1e-9 && t <= 1 + 1e-9 && _inSweep(j, math.atan2(fy + dy * t, fx + dx * t)))
            (p[a] + dx * t, p[a + 1] + dy * t),
      ];
    }
    final dx = p[b] - p[a], dy = p[b + 1] - p[a + 1], r0 = p[a + 2], r1 = p[b + 2];
    final d = math.sqrt(dx * dx + dy * dy);
    if (d < 1e-12 || d > r0 + r1 + 1e-9 * d || d < (r0 - r1).abs() - 1e-9 * d) return const [];
    final l = (r0 * r0 - r1 * r1 + d * d) / (2 * d);
    final h = math.sqrt(math.max(0, r0 * r0 - l * l));
    final mx = p[a] + dx * l / d, my = p[a + 1] + dy * l / d;
    return [
      for (final q in {(mx - dy * h / d, my + dx * h / d), (mx + dy * h / d, my - dx * h / d)})
        if (_inSweep(i, math.atan2(q.$2 - p[a + 1], q.$1 - p[a])) &&
            _inSweep(j, math.atan2(q.$2 - p[b + 1], q.$1 - p[b])))
          q,
    ];
  }

  /// Área de las primitivas [prims] recorridas en orden; [flipped] marca las recorridas al revés.
  Contour _measure(List<int> prims, List<bool> flipped) {
    var area = 0.0, length = 0.0;
    var approx = false;
    for (var n = 0; n < prims.length; n++) {
      final i = prims[n];
      final a = flipped[n] ? end(i) : start(i), b = flipped[n] ? start(i) : end(i);
      area += (a.$1 * b.$2 - b.$1 * a.$2) / 2;
      if (type(i) == kArc) {
        // Lo que sobresale (o falta) entre la cuerda y el arco.
        final r = p[i * 5 + 2], s = (flipped[n] ? -1 : 1) * p[i * 5 + 4];
        area += r * r * (s - math.sin(s)) / 2;
      }
      if (type(i) == kChord) approx = true;
      length += lengthOf(i);
    }
    return Contour(area.abs(), length, prims, approx);
  }

  /// El objeto [o] si por sí solo es un contorno cerrado (con un margen [tol]).
  Contour? closedObject(PlanObject o, double tol) {
    final prims = [
      for (var i = o.first; i < o.first + o.count; i++)
        if (type(i) != kCentre) i,
    ];
    if (prims.isEmpty) return null;
    for (var n = 0; n < prims.length; n++) {
      if (distance(end(prims[n]), start(prims[(n + 1) % prims.length])) > tol) return null;
    }
    final c = _measure(prims, List.filled(prims.length, false));
    return c.area > tol * tol ? c : null;
  }

  /// El contorno cerrado del que forma parte la primitiva [first], siguiendo trazos que se
  /// tocan por los extremos; null si se abre o se bifurca.
  Contour? contour(int first, double tol, bool Function(PlanObject) visible) {
    final own = closedObject(objectOf(first), tol);
    if (own != null) return own;
    final cell = <(int, int), List<(int, bool)>>{};
    (int, int) key(Pt q) => ((q.$1 / tol).floor(), (q.$2 / tol).floor());
    // Sombreados y cotas repiten o rozan los contornos: solo cuentan si se ha tocado uno,
    // y entonces solo el suyo.
    final alone = const {'HATCH', 'DIMENSION'}.contains(objectOf(first).type);
    for (var i = 0; i < length; i++) {
      final o = objectOf(i);
      if (alone ? obj[i] != obj[first] : o.type == 'HATCH' || o.type == 'DIMENSION') continue;
      if (o.viewport != objectOf(first).viewport) continue;
      if (type(i) == kCentre || !visible(o)) continue;
      if (type(i) == kArc && p[i * 5 + 4].abs() >= _full) continue;
      cell.putIfAbsent(key(start(i)), () => []).add((i, false));
      cell.putIfAbsent(key(end(i)), () => []).add((i, true));
    }
    // Mismo trazo dibujado dos veces: cuenta como uno.
    bool same(int i, int j) {
      if (type(i) != type(j)) return false;
      final ends = distance(start(i), start(j)) <= tol && distance(end(i), end(j)) <= tol ||
          distance(start(i), end(j)) <= tol && distance(end(i), start(j)) <= tol;
      if (!ends) return false;
      if (type(i) != kArc) return true;
      return distance(_onArc(i, p[i * 5 + 3] + p[i * 5 + 4] / 2), _onArc(j, p[j * 5 + 3] + p[j * 5 + 4] / 2)) <= tol;
    }

    List<(int, bool)> at(Pt q, int not) {
      final (cx, cy) = key(q);
      final out = <(int, bool)>[];
      for (var dx = -1; dx <= 1; dx++) {
        for (var dy = -1; dy <= 1; dy++) {
          for (final c in cell[(cx + dx, cy + dy)] ?? const <(int, bool)>[]) {
            if (c.$1 == not || same(c.$1, not) || out.any((o) => same(o.$1, c.$1))) continue;
            if (distance(c.$2 ? end(c.$1) : start(c.$1), q) <= tol) out.add(c);
          }
        }
      }
      return out;
    }

    final prims = [first];
    final flipped = [false];
    final origin = start(first);
    var tip = end(first);
    final seen = {first};
    while (distance(tip, origin) > tol || prims.length == 1) {
      final next = at(tip, prims.last);
      if (next.length != 1 || !seen.add(next[0].$1)) return null;
      final (i, atEnd) = next[0];
      prims.add(i);
      flipped.add(atEnd);
      tip = atEnd ? start(i) : end(i);
    }
    final c = _measure(prims, flipped);
    return c.area > tol * tol ? c : null;
  }
}
