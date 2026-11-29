/// Geometría de los rellenos de un plano: contornos de sombreado, sus rayas y las polilíneas
/// con anchura. Todo en coordenadas del dibujo; las listas son x, y, x, y…
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Rayas de un sombreado: ángulo (grados), base, separación y trazos (negativos: huecos).
class HatchLine {
  HatchLine(this.angle);
  final double angle;
  double bx = 0, by = 0, ox = 0, oy = 0;
  final List<double> dashes = [];
}

/// Más trazos que estos en un solo sombreado y se deja en su contorno.
const maxHatchSegments = 20000;

/// Une los trozos de un contorno (cada borde por separado) en un solo camino cerrado.
Float64List hatchLoop(List<List<double>> pieces) {
  final out = <double>[];
  double gap(double x, double y, List<double> p, bool atEnd) {
    final i = atEnd ? p.length - 2 : 0;
    return (p[i] - x) * (p[i] - x) + (p[i + 1] - y) * (p[i + 1] - y);
  }

  List<double> back(List<double> p) => [
    for (var i = p.length - 2; i >= 0; i -= 2) ...[p[i], p[i + 1]],
  ];

  final real = [for (final p in pieces) if (p.length >= 2) p];
  for (var n = 0; n < real.length; n++) {
    var p = real[n];
    if (n == 0 && real.length > 1) {
      // El primero se recorre hacia el lado por el que sigue el segundo.
      final next = real[1];
      double near(double x, double y) => math.min(gap(x, y, next, false), gap(x, y, next, true));
      if (near(p[0], p[1]) < near(p[p.length - 2], p[p.length - 1])) p = back(p);
    } else if (n > 0) {
      final x = out[out.length - 2], y = out[out.length - 1];
      if (gap(x, y, p, true) < gap(x, y, p, false)) p = back(p);
    }
    out.addAll(p);
  }
  return Float64List.fromList(out);
}

/// Si caben cientos de rayas de lado a lado de algún contorno: visto entero parece macizo.
bool denseHatch(List<HatchLine> defs, List<Float64List> loops, List<double> m) {
  final [a, b, c, d, _, _] = m;
  var size = 0.0;
  for (final l in loops) {
    var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    for (var i = 0; i + 1 < l.length; i += 2) {
      x0 = math.min(x0, l[i]);
      x1 = math.max(x1, l[i]);
      y0 = math.min(y0, l[i + 1]);
      y1 = math.max(y1, l[i + 1]);
    }
    size = math.max(size, math.max(x1 - x0, y1 - y0));
  }
  return defs.any((def) {
    final r = def.angle * math.pi / 180;
    final ux = a * math.cos(r) + c * math.sin(r), uy = b * math.cos(r) + d * math.sin(r);
    final ox = a * def.ox + c * def.oy, oy = b * def.ox + d * def.oy;
    final step = (ux * oy - uy * ox).abs() / math.sqrt(ux * ux + uy * uy);
    return size > 200 * step;
  });
}

/// Las rayas de [defs] dentro de [loops] (regla par-impar), como segmentos x0, y0, x1, y1.
/// [m] es la transformación (a b c d e f) de las coordenadas del sombreado a las del dibujo.
/// Null si no se pueden dibujar (datos imposibles o más de [most] trazos).
List<double>? hatchLines(List<HatchLine> defs, List<Float64List> loops, List<double> m, [int most = maxHatchSegments]) {
  final [a, b, c, d, e, f] = m;
  final out = <double>[];
  var crossings = 0;
  for (final def in defs) {
    final r = def.angle * math.pi / 180;
    var ux = a * math.cos(r) + c * math.sin(r), uy = b * math.cos(r) + d * math.sin(r);
    final k = math.sqrt(ux * ux + uy * uy); // lo que se estira a lo largo de la raya
    if (!(k > 1e-12)) return null;
    ux /= k;
    uy /= k;
    final bx = a * def.bx + c * def.by + e, by = b * def.bx + d * def.by + f;
    final ox = a * def.ox + c * def.oy, oy = b * def.ox + d * def.oy;
    final nx = -uy, ny = ux;
    final step = nx * ox + ny * oy; // distancia entre rayas
    final slide = ux * ox + uy * oy; // lo que se corre cada una respecto a la anterior
    if (!(step.abs() > 1e-12) || !slide.isFinite) return null;
    final period = k * def.dashes.fold(0.0, (s, v) => s + v.abs());
    final broken = def.dashes.any((v) => v < 0);
    if (broken && !(period > 1e-12)) return null;

    final hits = <int, List<double>>{};
    for (final l in loops) {
      for (var i = 0; i + 1 < l.length; i += 2) {
        final j = (i + 2) % l.length;
        final px = l[i] - bx, py = l[i + 1] - by, qx = l[j] - bx, qy = l[j + 1] - by;
        final d0 = (nx * px + ny * py) / step, d1 = (nx * qx + ny * qy) / step;
        if (!d0.isFinite || !d1.isFinite) return null;
        final lo = math.min(d0, d1).ceilToDouble(), hi = math.max(d0, d1).ceilToDouble();
        if (hi - lo > maxHatchSegments || (crossings += (hi - lo).toInt()) > maxHatchSegments * 4) return null;
        for (var n = lo.toInt(); n < hi.toInt(); n++) {
          final t = (n - d0) / (d1 - d0);
          (hits[n] ??= []).add(ux * (px + (qx - px) * t) + uy * (py + (qy - py) * t));
        }
      }
    }

    for (final MapEntry(key: n, value: at) in hits.entries) {
      at.sort();
      final cx = bx + nx * step * n, cy = by + ny * step * n;
      bool stroke(double from, double to) {
        out
          ..add(cx + ux * from)
          ..add(cy + uy * from)
          ..add(cx + ux * to)
          ..add(cy + uy * to);
        return out.length <= most * 4;
      }

      for (var i = 0; i + 1 < at.length; i += 2) {
        final from = at[i], to = at[i + 1];
        if (to <= from) continue;
        if (!broken) {
          if (!stroke(from, to)) return null;
          continue;
        }
        final start = slide * n; // donde empieza el patrón en esta raya
        final first = ((from - start) / period).floorToDouble();
        final turns = (to - from) / period + 2;
        if (!first.isFinite || !(turns * def.dashes.length <= maxHatchSegments)) return null;
        for (var turn = 0; turn < turns; turn++) {
          var t = start + (first + turn) * period;
          for (final v in def.dashes) {
            if (v >= 0) {
              final u = math.max(t, from), w = math.min(t + (v > 0 ? v * k : period * 0.02), to); // un punto: diminuto
              if (w > u && !stroke(u, w)) return null;
            }
            t += v.abs() * k;
          }
        }
      }
    }
  }
  return out;
}

/// Contorno del tramo [p] de una polilínea cuya anchura va de [w0] a [w1]; null si no tiene.
Float64List? wideSegment(List<double> p, double w0, double w1) {
  final n = p.length ~/ 2;
  if (n < 2 || !(w0 > 0 || w1 > 0) || w0 < 0 || w1 < 0 || !(w0 + w1).isFinite) return null;
  final along = <double>[0];
  for (var i = 1; i < n; i++) {
    final dx = p[i * 2] - p[i * 2 - 2], dy = p[i * 2 + 1] - p[i * 2 - 1];
    along.add(along.last + math.sqrt(dx * dx + dy * dy));
  }
  final total = along.last;
  if (!(total > 0)) return null;
  final out = Float64List(n * 4);
  for (var i = 0; i < n; i++) {
    final a = math.max(i - 1, 0) * 2, z = math.min(i + 1, n - 1) * 2;
    var dx = p[z] - p[a], dy = p[z + 1] - p[a + 1];
    final l = math.sqrt(dx * dx + dy * dy);
    if (l > 0) {
      dx /= l;
      dy /= l;
    }
    final h = (w0 + (w1 - w0) * along[i] / total) / 2;
    final right = n * 4 - 2 - i * 2; // el otro lado, de vuelta
    out[i * 2] = p[i * 2] - dy * h;
    out[i * 2 + 1] = p[i * 2 + 1] + dx * h;
    out[right] = p[i * 2] + dy * h;
    out[right + 1] = p[i * 2 + 1] - dx * h;
  }
  return out;
}

/// Relleno de las esquinas entre el tramo que llega ([before]) y el que sale ([after]) de un
/// vértice, con anchura [width] los dos: los dos lados del inglete.
List<Float64List> wideJoint(List<double> before, List<double> after, double width) {
  (double, double)? normal(List<double> p, int from) {
    final dx = p[from + 2] - p[from], dy = p[from + 3] - p[from + 1];
    final l = math.sqrt(dx * dx + dy * dy);
    return l > 0 ? (-dy / l, dx / l) : null;
  }

  if (!(width > 0) || before.length < 4 || after.length < 4) return const [];
  final a = normal(before, before.length - 4), b = normal(after, 0);
  if (a == null || b == null) return const [];
  final cos = a.$1 * b.$1 + a.$2 * b.$2;
  // Sin esquina, o tan cerrada que el inglete se dispararía.
  if (cos > 0.9999 || 1 + cos < 0.2) return const [];
  final x = after[0], y = after[1], h = width / 2, k = h / (1 + cos);
  return [
    for (final s in const [1.0, -1.0])
      Float64List.fromList([
        x, y, //
        x + a.$1 * h * s, y + a.$2 * h * s,
        x + (a.$1 + b.$1) * k * s, y + (a.$2 + b.$2) * k * s,
        x + b.$1 * h * s, y + b.$2 * h * s,
      ]),
  ];
}
