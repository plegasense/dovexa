import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart' as vm;

import 'document.dart';
import 'pointcloud.dart';
import 'toolpath.dart';

/// Familia de un archivo a efectos de comparar: solo dentro de la misma hay diferencia con sentido.
enum CompareKind { plan, solid, path }

CompareKind kindOf(Document d) => switch (d) {
  DrawingDocument() => CompareKind.plan,
  ToolpathDocument() => CompareKind.path,
  _ => CompareKind.solid,
};

/// Zona donde A y B difieren: caja, cuántos elementos y de qué lado (1 solo en A, 2 solo en B).
class Zone {
  Zone(this.side, this.count, this.min, this.max);
  final int side, count;
  final List<double> min, max;
  List<double> get center => [for (var i = 0; i < 3; i++) (min[i] + max[i]) / 2];
  double get size => [for (var i = 0; i < 3; i++) max[i] - min[i]].reduce(math.max);
}

/// Rótulo de un dibujo, en coordenadas absolutas (alto = cuerpo de la letra; ay: 0 línea base, 1 abajo, 2 medio, 3 arriba).
class Txt {
  Txt(this.x, this.y, this.h, this.rot, this.s, this.color, this.ax, this.ay);
  final double x, y, h, rot;
  final String s;
  final int? color;
  final int ax, ay;
  Txt shifted(double dx, double dy) => Txt(x + dx, y + dy, h, rot, s, color, ax, ay);
  String get norm => s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Superficie rellena de un dibujo (contornos absolutos; se rellena lo que queda dentro de un número impar).
class Fil {
  Fil(this.loops, this.color, this.alpha);
  final List<Float64List> loops;
  final int color, alpha;
  Fil shifted(double dx, double dy) => Fil([
    for (final l in loops)
      Float64List.fromList([for (var i = 0; i + 1 < l.length; i += 2) ...[l[i] + dx, l[i + 1] + dy]]),
  ], color, alpha);
  (double, double, double, double) get box {
    var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    for (final l in loops) {
      for (var i = 0; i + 1 < l.length; i += 2) {
        if (l[i] < x0) x0 = l[i];
        if (l[i] > x1) x1 = l[i];
        if (l[i + 1] < y0) y0 = l[i + 1];
        if (l[i + 1] > y1) y1 = l[i + 1];
      }
    }
    return (x0, y0, x1, y1);
  }
}

/// Segmentos 2D absolutos (x0 y0 x1 y1) con su color 0xRRGGBB.
class Segs {
  Segs(this.xy, this.color, this.layers);
  final Float64List xy;
  final Uint32List color;
  final int layers;
  int get count => color.length;
  List<Txt> texts = const [];
  List<Fil> fills = const [];

  /// Por trazo: capa o herramienta (`tag`), profundidad media (`zs`) y avance (`feeds`). Dos trazos solo se emparejan si coinciden.
  Int32List? tag;
  Float32List? zs, feeds;

  /// Impresión 3D: capas de otra altura no son una diferencia hasta esta distancia (en unidades del archivo).
  double zMin = 0;

  /// Caja para encuadrar y centrar si no es la de todos los trazos (ignora purgas y viajes lejanos).
  (double, double, double, double)? fit;
  (double, double, double, double) get fitBox => fit ?? box;

  (double, double, double, double) get box {
    var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    for (var i = 0; i < xy.length; i += 2) {
      if (xy[i] < x0) x0 = xy[i];
      if (xy[i] > x1) x1 = xy[i];
      if (xy[i + 1] < y0) y0 = xy[i + 1];
      if (xy[i + 1] > y1) y1 = xy[i + 1];
    }
    return count == 0 ? (0, 0, 1, 1) : (x0, y0, x1, y1);
  }

  Segs shifted(double dx, double dy) {
    if (dx == 0 && dy == 0) return this;
    final o = Float64List(xy.length);
    for (var i = 0; i < xy.length; i += 2) {
      o[i] = xy[i] + dx;
      o[i + 1] = xy[i + 1] + dy;
    }
    final f = fit;
    return Segs(o, color, layers)
      ..tag = tag
      ..zs = zs
      ..zMin = zMin
      ..feeds = feeds
      ..fit = f == null ? null : (f.$1 + dx, f.$2 + dy, f.$3 + dx, f.$4 + dy)
      ..texts = [for (final t in texts) t.shifted(dx, dy)]
      ..fills = [for (final f in fills) f.shifted(dx, dy)];
  }

  /// Cambia la escala respecto al origen (para comparar dos archivos en unidades distintas).
  Segs scaled(double k) {
    if (k == 1) return this;
    final o = Float64List.fromList([for (final v in xy) v * k]);
    final f = fit;
    return Segs(o, color, layers)
      ..tag = tag
      ..zs = zs == null ? null : Float32List.fromList([for (final v in zs!) v * k])
      ..zMin = zMin * k
      ..feeds = feeds
      ..fit = f == null ? null : (f.$1 * k, f.$2 * k, f.$3 * k, f.$4 * k)
      ..texts = [for (final t in texts) Txt(t.x * k, t.y * k, t.h * k, t.rot, t.s, t.color, t.ax, t.ay)]
      ..fills = [
        for (final f in fills)
          Fil([for (final l in f.loops) Float64List.fromList([for (final v in l) v * k])], f.color, f.alpha),
      ];
  }
}

/// Los trazos de una trayectoria vistos desde arriba. En CNC cada trazo lleva su profundidad, avance y herramienta.
Segs segsOfPath(Toolpath t) {
  final ls = t.paths;
  final v = ls.vertices;
  final total = ls.vertexCount ~/ 2;
  final xy = Float64List(total * 4);
  final col = Uint32List(total);
  final zs = Float32List(total);
  int c(double f) => (f.clamp(0.0, 1.0) * 255).round();
  for (var k = 0; k < total; k++) {
    final a = k * 12, b = a + 6;
    xy[k * 4] = v[a] + ls.origin.$1;
    xy[k * 4 + 1] = v[a + 1] + ls.origin.$2;
    xy[k * 4 + 2] = v[b] + ls.origin.$1;
    xy[k * 4 + 3] = v[b + 1] + ls.origin.$2;
    zs[k] = (v[a + 2] + v[b + 2]) / 2;
    col[k] = (c(v[a + 3]) << 16) | (c(v[a + 4]) << 8) | c(v[a + 5]);
  }
  final s = Segs(xy, col, 1);
  final fb = t.fitBounds;
  s.fit = (fb.min[0] + ls.origin.$1, fb.min[1] + ls.origin.$2, fb.max[0] + ls.origin.$1, fb.max[1] + ls.origin.$2);
  if (t.isFdm) {
    s.zs = zs;
    s.zMin = 0.5;
  } else if (t.feed.length >= total && t.tool.length >= total) {
    s.zs = zs;
    s.feeds = Float32List.fromList(t.feed.sublist(0, total));
    s.tag = Int32List.fromList([for (var i = 0; i < total; i++) t.tool[i]]);
  }
  return s;
}

/// Los trazos que se ven ahora en un dibujo.
Segs segsOf(DrawingDocument d) {
  final ls = d.lines;
  final v = ls.vertices;
  const n = 6;
  final ranges = ls.groups.isEmpty
      ? [(0, ls.vertexCount)]
      : [for (final g in ls.groups) if (g.visible) (g.firstVertex, g.firstVertex + g.vertexCount - g.dashVertices)];
  final names = <String>{for (final g in ls.groups) if (g.visible) g.name};
  var total = 0;
  for (final r in ranges) {
    total += (r.$2 - r.$1) ~/ 2;
  }
  final xy = Float64List(total * 4);
  final col = Uint32List(total);
  var s = 0;
  for (final r in ranges) {
    for (var i = r.$1; i + 1 < r.$2; i += 2) {
      final a = i * n, b = (i + 1) * n;
      xy[s * 4] = v[a] + ls.origin.$1;
      xy[s * 4 + 1] = v[a + 1] + ls.origin.$2;
      xy[s * 4 + 2] = v[b] + ls.origin.$1;
      xy[s * 4 + 3] = v[b + 1] + ls.origin.$2;
      int c(double f) => (f.clamp(0.0, 1.0) * 255).round();
      col[s] = (c(v[a + 3]) << 16) | (c(v[a + 4]) << 8) | c(v[a + 5]);
      s++;
    }
  }
  final on = {for (final l in d.layers) if (l.on) l.name};
  bool seen(String? layer, String gate) =>
      !d.isPlan || layer == null || on.contains(layer) && (gate.isEmpty || gate.split('\n').every(on.contains));
  final ox = ls.origin.$1, oy = ls.origin.$2;
  final texts = [
    for (final t in d.texts)
      if (t.text.trim().isNotEmpty && seen(t.layer, t.gate))
        Txt(t.x + ox, t.y + oy, t.emHeight, t.rotation, t.text, t.color, t.alignX, t.alignY.index),
  ];
  final fills = [
    for (final f in d.fills)
      if (f.visible && !f.mask && !f.isPoint && f.loops.isNotEmpty)
        Fil([
          for (final l in f.loops)
            Float64List.fromList([for (var i = 0; i + 1 < l.length; i += 2) ...[l[i] + ox, l[i + 1] + oy]]),
        ], f.color, f.alpha),
  ];
  return Segs(xy, col, names.length)
    ..texts = texts
    ..fills = fills;
}

class Diff {
  Diff(this.aOnly, this.bOnly, this.zones, this.tol, {Uint8List? aTxt, Uint8List? bTxt, Uint8List? aFil, Uint8List? bFil})
    : aTxt = aTxt ?? Uint8List(0),
      bTxt = bTxt ?? Uint8List(0),
      aFil = aFil ?? Uint8List(0),
      bFil = bFil ?? Uint8List(0);
  final Uint8List aOnly, bOnly, aTxt, bTxt, aFil, bFil;
  final List<Zone> zones;
  final double tol;
  static int _n(Uint8List l) => l.fold(0, (a, b) => a + b);
  int get aCount => _n(aOnly) + _n(aTxt) + _n(aFil);
  int get bCount => _n(bOnly) + _n(bTxt) + _n(bFil);
  int get aText => _n(aTxt);
  int get bText => _n(bTxt);
  int get aFill => _n(aFil);
  int get bFill => _n(bFil);
}

int _key(int x, int y) => x * 1000003 + y;

/// Compara dos conjuntos de segmentos (B ya movido a la alineación elegida).
Diff diffPlans(Segs a, Segs b, double tol) {
  final (ax0, ay0, ax1, ay1) = a.box;
  final (bx0, by0, bx1, by1) = b.box;
  final ext = math.max(math.max(ax1, bx1) - math.min(ax0, bx0), math.max(ay1, by1) - math.min(ay0, by0));
  final cell = math.max(tol * 2, ext / 1500);
  Uint8List only(Segs from, Segs to) {
    final grid = <int, List<int>>{};
    for (var s = 0; s < to.count; s++) {
      final x0 = to.xy[s * 4], y0 = to.xy[s * 4 + 1], x1 = to.xy[s * 4 + 2], y1 = to.xy[s * 4 + 3];
      final len = math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
      final steps = math.max(1, (len / (cell / 2)).ceil());
      var last = -1;
      for (var k = 0; k <= steps; k++) {
        final t = k / steps;
        final cx = ((x0 + (x1 - x0) * t) / cell).floor(), cy = ((y0 + (y1 - y0) * t) / cell).floor();
        final key = _key(cx, cy);
        if (key == last) continue;
        last = key;
        (grid[key] ??= []).add(s);
      }
    }
    final tf = from.tag, tt = to.tag;
    final zf = from.zs, zt = to.zs, ff = from.feeds, ft = to.feeds;
    final zTol = math.max(tol, from.zMin);
    bool compat(int fi, int ti) {
      if (tf != null && tt != null && tf[fi] != tt[ti]) return false;
      if (zf != null && zt != null && (zf[fi] - zt[ti]).abs() > zTol) return false;
      if (ff != null && ft != null) {
        final u = ff[fi], w = ft[ti];
        if ((u - w).abs() > 0.02 * math.max(u, w) + 1e-6) return false;
      }
      return true;
    }

    bool near(double px, double py, int fi) {
      final cx = (px / cell).floor(), cy = (py / cell).floor();
      for (var dx = -1; dx <= 1; dx++) {
        for (var dy = -1; dy <= 1; dy++) {
          final l = grid[_key(cx + dx, cy + dy)];
          if (l == null) continue;
          for (final s in l) {
            if (!compat(fi, s)) continue;
            final x0 = to.xy[s * 4], y0 = to.xy[s * 4 + 1], x1 = to.xy[s * 4 + 2], y1 = to.xy[s * 4 + 3];
            final vx = x1 - x0, vy = y1 - y0;
            final L = vx * vx + vy * vy;
            var t = L == 0 ? 0.0 : ((px - x0) * vx + (py - y0) * vy) / L;
            t = t.clamp(0.0, 1.0);
            final ex = x0 + vx * t - px, ey = y0 + vy * t - py;
            if (ex * ex + ey * ey <= tol * tol) return true;
          }
        }
      }
      return false;
    }

    final out = Uint8List(from.count);
    for (var s = 0; s < from.count; s++) {
      final x0 = from.xy[s * 4], y0 = from.xy[s * 4 + 1], x1 = from.xy[s * 4 + 2], y1 = from.xy[s * 4 + 3];
      final len = math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
      final n = (len / (tol * 1.2)).ceil().clamp(2, 1500) + 1;
      var miss = 0;
      for (var k = 0; k < n; k++) {
        final t = k / (n - 1);
        if (!near(x0 + (x1 - x0) * t, y0 + (y1 - y0) * t, s)) miss++;
      }
      // Un tramo que alarga o acorta a otro también cuenta: se mide la longitud sin pareja.
      if (miss > n * 0.25 || miss > 0 && miss * len / (n - 1) > tol * 1.3) out[s] = 1;
    }
    return out;
  }

  final ao = only(a, b), bo = only(b, a);
  final at = _textsOnly(a.texts, b.texts, tol, ext), bt = _textsOnly(b.texts, a.texts, tol, ext);
  final (af, bf) = _fillsOnly(a.fills, b.fills, tol);
  List<double> mids(Segs s, Uint8List f, Uint8List ft, Uint8List ff) => [
    for (var i = 0; i < s.count; i++)
      if (f[i] == 1) ...[(s.xy[i * 4] + s.xy[i * 4 + 2]) / 2, (s.xy[i * 4 + 1] + s.xy[i * 4 + 3]) / 2, 0.0],
    for (var i = 0; i < ft.length; i++)
      if (ft[i] == 1) ...[s.texts[i].x, s.texts[i].y, 0.0],
    for (var i = 0; i < ff.length; i++)
      if (ff[i] == 1) ...[
        (s.fills[i].box.$1 + s.fills[i].box.$3) / 2,
        (s.fills[i].box.$2 + s.fills[i].box.$4) / 2,
        0.0,
      ],
  ];
  final zc = math.max(ext / 40, tol * 4);
  // Cajas de los rótulos (estimadas) y rellenos señalados, para que su zona los abarque enteros.
  List<(double, double, double, double, double, double)> boxes(Segs s, Uint8List f, Uint8List ft, Uint8List ff) => [
    for (var i = 0; i < s.count; i++)
      if (f[i] == 1)
        (
          (s.xy[i * 4] + s.xy[i * 4 + 2]) / 2,
          (s.xy[i * 4 + 1] + s.xy[i * 4 + 3]) / 2,
          math.min(s.xy[i * 4], s.xy[i * 4 + 2]),
          math.min(s.xy[i * 4 + 1], s.xy[i * 4 + 3]),
          math.max(s.xy[i * 4], s.xy[i * 4 + 2]),
          math.max(s.xy[i * 4 + 1], s.xy[i * 4 + 3]),
        ),
    for (var i = 0; i < ft.length; i++)
      if (ft[i] == 1)
        _textBox(s.texts[i]),
    for (var i = 0; i < ff.length; i++)
      if (ff[i] == 1)
        ((s.fills[i].box.$1 + s.fills[i].box.$3) / 2, (s.fills[i].box.$2 + s.fills[i].box.$4) / 2, s.fills[i].box.$1, s.fills[i].box.$2, s.fills[i].box.$3, s.fills[i].box.$4),
  ];
  List<Zone> grown(List<Zone> zs, List<(double, double, double, double, double, double)> bs) {
    for (final b in bs) {
      final cx = b.$1, cy = b.$2;
      for (final z in zs) {
        if (cx >= z.min[0] - tol && cx <= z.max[0] + tol && cy >= z.min[1] - tol && cy <= z.max[1] + tol) {
          z.min[0] = math.min(z.min[0], b.$3);
          z.min[1] = math.min(z.min[1], b.$4);
          z.max[0] = math.max(z.max[0], b.$5);
          z.max[1] = math.max(z.max[1], b.$6);
          break;
        }
      }
    }
    return zs;
  }

  final zones = [
    ...grown(clusterZones(mids(a, ao, at, af), 1, zc), boxes(a, ao, at, af)),
    ...grown(clusterZones(mids(b, bo, bt, bf), 2, zc), boxes(b, bo, bt, bf)),
  ]..sort((p, q) => q.count.compareTo(p.count));
  return Diff(ao, bo, zones, tol, aTxt: at, bTxt: bt, aFil: af, bFil: bf);
}

/// Un rótulo es "solo en su lado" si en el otro no hay uno con el mismo texto, casi la misma altura y a menos de su distancia.
Uint8List _textsOnly(List<Txt> from, List<Txt> to, double tol, double ext) {
  final cell = math.max(tol * 2, ext / 100);
  final grid = <int, List<int>>{};
  for (var i = 0; i < to.length; i++) {
    (grid[_key((to[i].x / cell).floor(), (to[i].y / cell).floor())] ??= []).add(i);
  }
  final out = Uint8List(from.length);
  for (var i = 0; i < from.length; i++) {
    final t = from[i];
    final r = math.min(math.max(tol, t.h * 0.5), cell);
    final cx = (t.x / cell).floor(), cy = (t.y / cell).floor();
    var found = false;
    final norm = t.norm;
    for (var dx = -1; dx <= 1 && !found; dx++) {
      for (var dy = -1; dy <= 1 && !found; dy++) {
        for (final j in grid[_key(cx + dx, cy + dy)] ?? const <int>[]) {
          final u = to[j];
          if ((u.x - t.x) * (u.x - t.x) + (u.y - t.y) * (u.y - t.y) > r * r) continue;
          if ((u.h - t.h).abs() > 0.1 * math.max(u.h, t.h) + 1e-12) continue;
          if (u.norm == norm) {
            found = true;
            break;
          }
        }
      }
    }
    if (!found) out[i] = 1;
  }
  return out;
}

/// Pinta en una trama los pixeles cuyo centro cae dentro del relleno (par-impar) y avisa de cada uno.
void _scan(Fil f, double x0, double y0, double cell, int w, int h, void Function(int x, int y) cb) {
  final (bx0, by0, bx1, by1) = f.box;
  final j0 = math.max(0, ((by0 - y0) / cell - 0.5).floor()), j1 = math.min(h - 1, ((by1 - y0) / cell - 0.5).ceil());
  for (var j = j0; j <= j1; j++) {
    final yc = y0 + (j + 0.5) * cell;
    final xs = <double>[];
    for (final l in f.loops) {
      final n = l.length ~/ 2;
      for (var i = 0; i < n; i++) {
        final ax = l[i * 2], ay = l[i * 2 + 1], k = (i + 1) % n, bx = l[k * 2], by = l[k * 2 + 1];
        if ((ay <= yc) == (by <= yc)) continue;
        xs.add(ax + (yc - ay) / (by - ay) * (bx - ax));
      }
    }
    xs.sort();
    for (var q = 0; q + 1 < xs.length; q += 2) {
      final i0 = math.max(0, ((xs[q] - x0) / cell - 0.5).ceil()), i1 = math.min(w - 1, ((xs[q + 1] - x0) / cell - 0.5).floor());
      for (var i = i0; i <= i1; i++) {
        cb(i, j);
      }
    }
  }
}

/// Un relleno es "solo en su lado" si más de un 3 % de su superficie no está cubierta por los del otro (con la tolerancia). Compara la cobertura, no el color.
(Uint8List, Uint8List) _fillsOnly(List<Fil> a, List<Fil> b, double tol) {
  if (a.isEmpty && b.isEmpty) return (Uint8List(0), Uint8List(0));
  var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
  for (final f in [...a, ...b]) {
    final bb = f.box;
    x0 = math.min(x0, bb.$1);
    y0 = math.min(y0, bb.$2);
    x1 = math.max(x1, bb.$3);
    y1 = math.max(y1, bb.$4);
  }
  final cell = math.max(tol, math.max(x1 - x0, y1 - y0) / 1000);
  if (!(cell > 0) || cell.isInfinite) return (Uint8List(a.length), Uint8List(b.length));
  final w = ((x1 - x0) / cell).ceil() + 1, h = ((y1 - y0) / cell).ceil() + 1;
  final r = math.min(20, math.max(1, (tol / cell).ceil()));
  Uint8List cover(List<Fil> fs) {
    final c = Uint8List(w * h);
    for (final f in fs) {
      _scan(f, x0, y0, cell, w, h, (i, j) => c[j * w + i] = 1);
    }
    // dilatación por cuadrado de radio r (separable)
    final t = Uint8List(w * h), o = Uint8List(w * h);
    for (var j = 0; j < h; j++) {
      for (var i = 0; i < w; i++) {
        if (c[j * w + i] == 0) continue;
        for (var k = math.max(0, i - r); k <= math.min(w - 1, i + r); k++) {
          t[j * w + k] = 1;
        }
      }
    }
    for (var j = 0; j < h; j++) {
      for (var i = 0; i < w; i++) {
        if (t[j * w + i] == 0) continue;
        for (var k = math.max(0, j - r); k <= math.min(h - 1, j + r); k++) {
          o[k * w + i] = 1;
        }
      }
    }
    return o;
  }

  Uint8List only(List<Fil> from, Uint8List otherCover) {
    final out = Uint8List(from.length);
    for (var n = 0; n < from.length; n++) {
      var total = 0, miss = 0;
      _scan(from[n], x0, y0, cell, w, h, (i, j) {
        total++;
        if (otherCover[j * w + i] == 0) miss++;
      });
      if (total > 0 && miss > total * 0.03) out[n] = 1;
    }
    return out;
  }

  return (only(a, cover(b)), only(b, cover(a)));
}

/// Agrupa puntos (x y z planos) en zonas por vecindad de celdas.
List<Zone> clusterZones(List<double> p, int side, double cell) {
  final n = p.length ~/ 3;
  if (n == 0) return const [];
  final id = <int, int>{};
  final parent = <int>[];
  int find(int x) {
    while (parent[x] != x) {
      parent[x] = parent[parent[x]];
      x = parent[x];
    }
    return x;
  }

  int k3(int x, int y, int z) => (x * 73856093) ^ (y * 19349663) ^ (z * 83492791);
  final cells = <int, (int, int, int)>{};
  for (var i = 0; i < n; i++) {
    final c = (
      (p[i * 3] / cell).floor(),
      (p[i * 3 + 1] / cell).floor(),
      (p[i * 3 + 2] / cell).floor(),
    );
    final key = k3(c.$1, c.$2, c.$3);
    if (!id.containsKey(key)) {
      id[key] = parent.length;
      parent.add(parent.length);
      cells[key] = c;
    }
  }
  for (final e in cells.entries) {
    final c = e.value;
    for (var dx = -1; dx <= 1; dx++) {
      for (var dy = -1; dy <= 1; dy++) {
        for (var dz = -1; dz <= 1; dz++) {
          final o = id[k3(c.$1 + dx, c.$2 + dy, c.$3 + dz)];
          if (o != null) parent[find(o)] = find(id[e.key]!);
        }
      }
    }
  }
  final groups = <int, List<double>>{};
  for (var i = 0; i < n; i++) {
    final key = k3((p[i * 3] / cell).floor(), (p[i * 3 + 1] / cell).floor(), (p[i * 3 + 2] / cell).floor());
    final r = find(id[key]!);
    final g = groups[r] ??= [1e300, 1e300, 1e300, -1e300, -1e300, -1e300, 0];
    for (var j = 0; j < 3; j++) {
      g[j] = math.min(g[j], p[i * 3 + j]);
      g[3 + j] = math.max(g[3 + j], p[i * 3 + j]);
    }
    g[6]++;
  }
  return [for (final g in groups.values) Zone(side, g[6].toInt(), g.sublist(0, 3), g.sublist(3, 6))];
}

/// Puntos de la superficie de un sólido o de una nube, absolutos, planos (x y z) y con su color 0xRRGGBB.
class Cloud3 {
  Cloud3(this.xyz, this.color, this.area, this.triangles);
  final Float32List xyz;
  final Uint32List color;

  /// Superficie estimada (0 en nubes) y triángulos de origen.
  final double area;
  final int triangles;
  int get count => color.length;

  List<double> get min {
    final m = [1e300, 1e300, 1e300];
    for (var i = 0; i < xyz.length; i += 3) {
      for (var j = 0; j < 3; j++) {
        if (xyz[i + j] < m[j]) m[j] = xyz[i + j];
      }
    }
    return m;
  }

  List<double> get max {
    final m = [-1e300, -1e300, -1e300];
    for (var i = 0; i < xyz.length; i += 3) {
      for (var j = 0; j < 3; j++) {
        if (xyz[i + j] > m[j]) m[j] = xyz[i + j];
      }
    }
    return m;
  }

  double get diag {
    final a = min, b = max;
    return math.sqrt(math.pow(b[0] - a[0], 2) + math.pow(b[1] - a[1], 2) + math.pow(b[2] - a[2], 2));
  }

  /// Separación media entre puntos: por debajo de ella no se distingue una diferencia real del muestreo.
  double? _spacing;
  double get spacing => _spacing ??= _measureSpacing();

  double _measureSpacing() {
    if (area > 0) return math.sqrt(area / count);
    if (count < 8) return diag;
    // Nube: se mide la distancia al vecino más cercano en una muestra y se corrige por la parte que se ha quitado.
    final m = math.min(count, 20000), stride = count / m;
    final idx = [for (var i = 0; i < m; i++) (i * stride).floor()];
    var step = math.max(1, m ~/ 120);
    final d = <double>[];
    for (var a = 0; a < m; a += step) {
      final ia = idx[a] * 3;
      var best = double.infinity;
      for (var b = 0; b < m; b++) {
        if (b == a) continue;
        final ib = idx[b] * 3;
        final dx = xyz[ia] - xyz[ib], dy = xyz[ia + 1] - xyz[ib + 1], dz = xyz[ia + 2] - xyz[ib + 2];
        final q = dx * dx + dy * dy + dz * dz;
        if (q < best) best = q;
      }
      d.add(math.sqrt(best));
    }
    d.sort();
    // Mediana del vecino más cercano ≈ la mitad de la separación media; la muestra es más rala en sqrt(stride) (superficie).
    return d[d.length ~/ 2] * 2 / math.sqrt(stride);
  }

  Cloud3 scaled(double k) {
    if (k == 1) return this;
    final o = Float32List(xyz.length);
    for (var i = 0; i < xyz.length; i++) {
      o[i] = xyz[i] * k;
    }
    return Cloud3(o, color, area * k * k, triangles);
  }

  Cloud3 shifted(double dx, double dy, double dz) {
    if (dx == 0 && dy == 0 && dz == 0) return this;
    final o = Float32List(xyz.length);
    for (var i = 0; i < xyz.length; i += 3) {
      o[i] = xyz[i] + dx;
      o[i + 1] = xyz[i + 1] + dy;
      o[i + 2] = xyz[i + 2] + dz;
    }
    return Cloud3(o, color, area, triangles);
  }
}

const int kSamples = 400000;

/// Origen (doble precisión) de un documento de nube: los puntos de ambos lados se expresan respecto a un mismo origen para no perder precisión en float32.
List<double> cloudOrigin(Document d) => d is PointCloudDocument ? [...d.cloud.origin] : const [0, 0, 0];

typedef SolidSrc = List<(Float32List, Uint32List?, vm.Matrix4, int)>;

/// Solo mallas y matrices (cabe en un mensaje a otro hilo; el documento entero, con su B-rep, no).
SolidSrc solidSource(ModelDocument d) {
  final tris = <(Float32List, Uint32List?, vm.Matrix4, int)>[];
  var count = 0;
  for (final inst in d.scene.instances()) {
    final m = inst.part.mesh;
    tris.add((m.vertices, m.indices, inst.world, count));
    count += m.triangleCount;
  }
  return tris;
}

Cloud3 sampleSolid(Document d, {int n = kSamples, List<double> ref = const [0, 0, 0]}) {
  if (d is PointCloudDocument) return _sampleCloud(d.cloud, n, ref);
  return sampleSource(solidSource(d as ModelDocument), n);
}

Cloud3 sampleSource(SolidSrc tris, [int n = kSamples]) {
  var cum = <double>[];
  var bx0 = 1e300, by0 = 1e300, bz0 = 1e300, bx1 = -1e300, by1 = -1e300, bz1 = -1e300;
  var total = 0.0, count = 0;
  for (final (v, idx, w, _) in tris) {
    final tc = (idx?.length ?? v.length ~/ 6) ~/ 3;
    for (var t = 0; t < tc; t++) {
      final i0 = idx == null ? t * 3 : idx[t * 3], i1 = idx == null ? t * 3 + 1 : idx[t * 3 + 1];
      final i2 = idx == null ? t * 3 + 2 : idx[t * 3 + 2];
      final a = w.transformed3(vm.Vector3(v[i0 * 6], v[i0 * 6 + 1], v[i0 * 6 + 2]));
      final b = w.transformed3(vm.Vector3(v[i1 * 6], v[i1 * 6 + 1], v[i1 * 6 + 2]));
      final c = w.transformed3(vm.Vector3(v[i2 * 6], v[i2 * 6 + 1], v[i2 * 6 + 2]));
      total += (b - a).cross(c - a).length / 2;
      cum.add(total);
      for (final q in [a, b, c]) {
        bx0 = math.min(bx0, q.x); bx1 = math.max(bx1, q.x);
        by0 = math.min(by0, q.y); by1 = math.max(by1, q.y);
        bz0 = math.min(bz0, q.z); bz1 = math.max(bz1, q.z);
      }
    }
    count += tc;
  }
  if (count == 0) return Cloud3(Float32List(0), Uint32List(0), 0, 0);
  // Piezas pequeñas no necesitan tantos puntos: la separación objetivo es diag/500.
  final dg = math.sqrt((bx1 - bx0) * (bx1 - bx0) + (by1 - by0) * (by1 - by0) + (bz1 - bz0) * (bz1 - bz0));
  if (dg > 0) n = (total * 250000 / (dg * dg)).round().clamp(40000, n);
  final rnd = math.Random(7);
  final out = Float32List(n * 3);
  final col = Uint32List(n);
  var inst = 0;
  // Los triángulos se numeran seguidos entre instancias: se busca por área acumulada.
  final starts = [for (final t in tris) t.$4];
  for (var k = 0; k < n; k++) {
    final target = rnd.nextDouble() * total;
    var lo = 0, hi = cum.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (cum[mid] < target) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    while (inst + 1 < starts.length && starts[inst + 1] <= lo) {
      inst++;
    }
    while (inst > 0 && starts[inst] > lo) {
      inst--;
    }
    final (v, idx, w, st) = tris[inst];
    final t = lo - st;
    final i0 = idx == null ? t * 3 : idx[t * 3], i1 = idx == null ? t * 3 + 1 : idx[t * 3 + 1];
    final i2 = idx == null ? t * 3 + 2 : idx[t * 3 + 2];
    vm.Vector3 p(int i) => w.transformed3(vm.Vector3(v[i * 6], v[i * 6 + 1], v[i * 6 + 2]));
    var r1 = rnd.nextDouble(), r2 = rnd.nextDouble();
    if (r1 + r2 > 1) {
      r1 = 1 - r1;
      r2 = 1 - r2;
    }
    final a = p(i0), b = p(i1), c = p(i2);
    final q = a + (b - a) * r1 + (c - a) * r2;
    out[k * 3] = q.x;
    out[k * 3 + 1] = q.y;
    out[k * 3 + 2] = q.z;
    // Sombreado por la normal (luz fija): sin él una pieza maciza se ve como una mancha plana.
    final nrm = (b - a).cross(c - a);
    final ln = nrm.length;
    final sh = ln == 0 ? 0.7 : 0.3 + 0.7 * (nrm.dot(vm.Vector3(0.35, -0.5, 0.79).normalized()).abs() / ln);
    int ch(int base) => (base * sh).round().clamp(0, 255);
    col[k] = (ch(0xB4) << 16) | (ch(0xC0) << 8) | ch(0xC4);
  }
  cum = const [];
  return Cloud3(out, col, total, count);
}

Cloud3 _sampleCloud(PointCloud c, int n, List<double> ref) {
  final ls = c.points;
  final v = ls.vertices;
  final total = ls.vertexCount;
  final take = math.min(n, total);
  final out = Float32List(take * 3);
  final col = Uint32List(take);
  for (var k = 0; k < take; k++) {
    final i = (k * total ~/ take) * 6;
    out[k * 3] = v[i] + (c.origin[0] - ref[0]);
    out[k * 3 + 1] = v[i + 1] + (c.origin[1] - ref[1]);
    out[k * 3 + 2] = v[i + 2] + (c.origin[2] - ref[2]);
    int f(double x) => (x.clamp(0.0, 1.0) * 255).round();
    col[k] = (f(v[i + 3]) << 16) | (f(v[i + 4]) << 8) | f(v[i + 5]);
  }
  return Cloud3(out, col, 0, total);
}

class Diff3 {
  Diff3(this.aOnly, this.bOnly, this.zones, this.tol, this.floorTol);
  final Uint8List aOnly, bOnly;
  final List<Zone> zones;
  final double tol, floorTol;
  int get aCount => aOnly.fold(0, (a, b) => a + b);
  int get bCount => bOnly.fold(0, (a, b) => a + b);
}

Diff3 diffSolids(Cloud3 a, Cloud3 b, double tol) {
  final floor = math.max(a.spacing, b.spacing) * 2.0;
  final t = math.max(tol, floor);
  final cell = t;
  Uint8List only(Cloud3 from, Cloud3 to) {
    final grid = <int, List<int>>{};
    int k3(int x, int y, int z) => (x * 73856093) ^ (y * 19349663) ^ (z * 83492791);
    // Una sola muestra por vóxel fino: acota el coste cuando una pieza es mucho menor que la otra.
    final fine = t / 8, seen = <int>{};
    for (var i = 0; i < to.count; i++) {
      final x = to.xyz[i * 3], y = to.xyz[i * 3 + 1], z = to.xyz[i * 3 + 2];
      if (!seen.add((((x / fine).floor() & 0x1FFFFF) << 42) | (((y / fine).floor() & 0x1FFFFF) << 21) | ((z / fine).floor() & 0x1FFFFF))) continue;
      (grid[k3((x / cell).floor(), (y / cell).floor(), (z / cell).floor())] ??= []).add(i);
    }
    final out = Uint8List(from.count);
    final t2 = t * t;
    for (var i = 0; i < from.count; i++) {
      final x = from.xyz[i * 3], y = from.xyz[i * 3 + 1], z = from.xyz[i * 3 + 2];
      final cx = (x / cell).floor(), cy = (y / cell).floor(), cz = (z / cell).floor();
      var hit = false;
      search:
      for (var dx = -1; dx <= 1; dx++) {
        for (var dy = -1; dy <= 1; dy++) {
          for (var dz = -1; dz <= 1; dz++) {
            final l = grid[k3(cx + dx, cy + dy, cz + dz)];
            if (l == null) continue;
            for (final j in l) {
              final ex = to.xyz[j * 3] - x, ey = to.xyz[j * 3 + 1] - y, ez = to.xyz[j * 3 + 2] - z;
              if (ex * ex + ey * ey + ez * ez <= t2) {
                hit = true;
                break search;
              }
            }
          }
        }
      }
      if (!hit) out[i] = 1;
    }
    // Un punto suelto no es una diferencia: se exigen al menos 3 vecinos marcados cerca.
    final fl = <int, List<int>>{};
    final cell2 = t * 2;
    for (var i = 0; i < from.count; i++) {
      if (out[i] == 1) {
        (fl[k3((from.xyz[i * 3] / cell2).floor(), (from.xyz[i * 3 + 1] / cell2).floor(), (from.xyz[i * 3 + 2] / cell2).floor())] ??= []).add(i);
      }
    }
    final keep = Uint8List.fromList(out);
    final r2 = cell2 * cell2;
    for (var i = 0; i < from.count; i++) {
      if (out[i] != 1) continue;
      final x = from.xyz[i * 3], y = from.xyz[i * 3 + 1], z = from.xyz[i * 3 + 2];
      final cx = (x / cell2).floor(), cy = (y / cell2).floor(), cz = (z / cell2).floor();
      var n = 0;
      // La celda propia primero y con tope por celda: si no, una pieza diminuta con todos los puntos en pocas celdas es cuadrática.
      for (var o = -1; o < 27 && n < 3; o++) {
        if (o == 13) continue;
        final dx = o < 0 ? 0 : o % 3 - 1, dy = o < 0 ? 0 : (o ~/ 3) % 3 - 1, dz = o < 0 ? 0 : o ~/ 9 - 1;
        final l = fl[k3(cx + dx, cy + dy, cz + dz)];
        if (l == null) continue;
        var seen2 = 0;
        for (final j in l) {
          if (j == i) continue;
          if (++seen2 > 256) break;
          final ex = from.xyz[j * 3] - x, ey = from.xyz[j * 3 + 1] - y, ez = from.xyz[j * 3 + 2] - z;
          if (ex * ex + ey * ey + ez * ez <= r2 && ++n >= 3) break;
        }
      }
      if (n < 3) keep[i] = 0;
    }
    return keep;
  }

  final ao = only(a, b), bo = only(b, a);
  List<double> pts(Cloud3 s, Uint8List f) => [
    for (var i = 0; i < s.count; i++)
      if (f[i] == 1) ...[s.xyz[i * 3], s.xyz[i * 3 + 1], s.xyz[i * 3 + 2]],
  ];
  final zc = math.max(math.max(a.diag, b.diag) / 25, t * 3);
  final zones = [...clusterZones(pts(a, ao), 1, zc), ...clusterZones(pts(b, bo), 2, zc)]
    ..sort((p, q) => q.count.compareTo(p.count));
  return Diff3(ao, bo, zones, t, floor);
}

/// Cocientes de tamaño que suelen indicar unidades distintas.
double? unitHint(double sizeA, double sizeB) {
  if (sizeA <= 0 || sizeB <= 0) return null;
  final r = math.max(sizeA, sizeB) / math.min(sizeA, sizeB);
  for (final f in const [25.4, 10.0, 100.0, 1000.0]) {
    if ((r / f - 1).abs() < 0.03) return f;
  }
  return null;
}

/// Caja estimada de un rótulo según su alineación (sin girar).
(double, double, double, double, double, double) _textBox(Txt t) {
  final w = t.h * 0.6 * t.s.length;
  final x0 = t.x - w * t.ax / 2;
  final y0 = switch (t.ay) { 2 => t.y - t.h / 2, 3 => t.y - t.h, _ => t.y };
  return (t.x, t.y, x0, y0, x0 + w, y0 + t.h);
}
