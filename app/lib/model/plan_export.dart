/// Lo que se ve de un plano, como lista de dibujo para hacer una imagen o un PDF.
/// Las coordenadas son las de la pantalla (puntos lógicos); quien pinta es `PlanExport.kt`.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart' as vm;

import 'document.dart';
import 'lines.dart';

/// Una medida: trazos, relleno, puntos y rótulo, en unidades del dibujo.
class ExportMark {
  const ExportMark({this.paths = const [], this.fill = const [], this.dots = const [], this.label});
  final List<List<(double, double)>> paths;
  final List<(double, double)> fill, dots;

  /// Dónde va, qué dice y cuántos puntos de pantalla se levanta.
  final ((double, double), String, double)? label;
}

/// Color de un trazo sobre papel blanco: lo claro, pensado para fondo oscuro, se oscurece.
int paperColor(int rgb) {
  var r = rgb >> 16 & 255, g = rgb >> 8 & 255, b = rgb & 255;
  if (math.max(r, math.max(g, b)) - math.min(r, math.min(g, b)) < 30) {
    r = math.min(r, 255 - r);
    g = math.min(g, 255 - g);
    b = math.min(b, 255 - b);
  } else {
    final luma = (0.299 * r + 0.587 * g + 0.114 * b) / 255;
    // El verde puro (0,59) sobre blanco apenas se leía.
    if (luma > 0.45) {
      r = (r * 0.45 / luma).round();
      g = (g * 0.45 / luma).round();
      b = (b * 0.45 / luma).round();
    }
  }
  return r << 16 | g << 8 | b;
}

/// El resultado se recorta a lo dibujado ('left', 'top', 'width', 'height').
/// [matrix] es la de la cámara; [pxPerUnit], los puntos de pantalla por unidad del dibujo.
/// [foot] es una línea al pie (la escala comprobada). [paper]: colores para papel blanco.
Map<String, Object> buildExport(
  DrawingDocument doc, {
  required vm.Matrix4 matrix,
  required double width,
  required double height,
  required double pxPerUnit,
  List<ExportMark> marks = const [],
  String? foot,
  bool paper = false,
}) {
  final m = matrix.storage;
  (double, double) at(double x, double y, [double z = 0]) {
    final w = m[3] * x + m[7] * y + m[11] * z + m[15];
    return (
      ((m[0] * x + m[4] * y + m[8] * z + m[12]) / w * 0.5 + 0.5) * width,
      (0.5 - (m[1] * x + m[5] * y + m[9] * z + m[13]) / w * 0.5) * height,
    );
  }

  // El color de las medidas; sobre blanco, uno que se lea.
  final mint = paper ? 0x0F766E : 0x5EEAD4;
  int ink(int rgb, [int alpha = 255]) => alpha << 24 | (paper ? paperColor(rgb) : rgb);
  Float32List flat(Iterable<(double, double)> pts) => Float32List.fromList([
    for (final p in pts) ...[at(p.$1, p.$2).$1, at(p.$1, p.$2).$2],
  ]);

  final ops = <Map<String, Object>>[];
  // La caja de lo dibujado, para no sacar los márgenes vacíos de la pantalla.
  var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
  void take(double x, double y) {
    x0 = math.min(x0, x.clamp(0, width));
    y0 = math.min(y0, y.clamp(0, height));
    x1 = math.max(x1, x.clamp(0, width));
    y1 = math.max(y1, y.clamp(0, height));
  }

  // Apunta lo que de una caja asoma por la ventana que la recorta; false si no asoma nada.
  bool takeBox(double left, double top, double right, double bottom, Float32List? window) {
    if (window != null) {
      final xs = [for (var i = 0; i < 8; i += 2) window[i]], ys = [for (var i = 1; i < 8; i += 2) window[i]];
      left = math.max(left, xs.reduce(math.min));
      top = math.max(top, ys.reduce(math.min));
      right = math.min(right, xs.reduce(math.max));
      bottom = math.min(bottom, ys.reduce(math.max));
    }
    if (right < 0 || left > width || bottom < 0 || top > height || right < left || bottom < top) return false;
    take(left, top);
    take(right, bottom);
    return true;
  }

  // Rellenos y puntos, debajo de los trazos.
  for (final f in doc.fills) {
    if (!f.visible || f.loops.isEmpty) continue;
    if (f.isPoint) {
      final q = at(f.loops.first[0], f.loops.first[1]);
      if (q.$1 < 0 || q.$1 > width || q.$2 < 0 || q.$2 > height) continue;
      take(q.$1, q.$2);
      ops.add({'t': 'point', 'c': ink(f.color), 'x': q.$1, 'y': q.$2});
      continue;
    }
    final loops = [
      for (final l in f.loops) flat([for (var i = 0; i + 1 < l.length; i += 2) (l[i], l[i + 1])]),
    ];
    var left = double.infinity, top = double.infinity, right = -double.infinity, bottom = -double.infinity;
    for (final l in loops) {
      for (var i = 0; i + 1 < l.length; i += 2) {
        left = math.min(left, l[i]);
        top = math.min(top, l[i + 1]);
        right = math.max(right, l[i]);
        bottom = math.max(bottom, l[i + 1]);
      }
    }
    // Una máscara es del color del fondo y no ensancha el recorte.
    if (f.mask) {
      ops.add({'t': 'area', 'c': paper ? 0xFFFFFFFF : 0xFF0A1214, 'loops': loops});
      continue;
    }
    final w = f.clip;
    final window = w == null ? null : flat([(w.$1, w.$2), (w.$3, w.$2), (w.$3, w.$4), (w.$1, w.$4)]);
    if (!takeBox(left, top, right, bottom, window)) continue;
    // Sobre papel, un relleno conserva su color (oscurecido tapa lo que lleva encima);
    // solo el blanco, que no se vería, sale negro, como al imprimir.
    final rgb = paper && f.color == 0xFFFFFF ? 0 : f.color;
    ops.add({'t': 'area', 'c': f.alpha << 24 | rgb, 'loops': loops, 'clip': ?window});
  }

  // Trazos visibles, en el mismo orden que en pantalla (agruparlos por color pondría unos
  // encima de otros); los seguidos del mismo color van juntos.
  var run = <double>[];
  var tone = 0, weight = 0;
  void flush() {
    if (run.isEmpty) return;
    // 'k': cuántas veces el trazo fino (ver [LineGroup.weight]).
    ops.add({'t': 'lines', 'c': ink(tone), 'p': Float32List.fromList(run), if (weight > 0) 'k': weight + 1});
    run = [];
  }

  // Cada máscara es además un hueco para los trazos y rótulos anteriores a ella: se abren
  // todos (el de la primera, el último) y se van cerrando al pasar cada nivel.
  final holes = [
    for (var k = 0; k < doc.masks.length; k++)
      if (doc.masks[k].$1.visible) (k, doc.masks[k].$1.loops.first),
  ];
  for (final (_, l) in holes.reversed) {
    ops.add({'t': 'hole', 'p': flat([for (var i = 0; i + 1 < l.length; i += 2) (l[i], l[i + 1])])});
  }
  var closed = 0;
  void reach(int level) {
    while (closed < holes.length && holes[closed].$1 < level) {
      flush();
      ops.add({'t': 'unhole'});
      closed++;
    }
  }

  final v = doc.lines.vertices;
  const n = LineSet.floatsPerVertex;
  void segments(int first, int count) {
    for (var k = first * n; k + 2 * n <= (first + count) * n; k += 2 * n) {
      final a = at(v[k], v[k + 1], v[k + 2]), b = at(v[k + n], v[k + n + 1], v[k + n + 2]);
      if (a.$1 < 0 && b.$1 < 0 || a.$1 > width && b.$1 > width) continue;
      if (a.$2 < 0 && b.$2 < 0 || a.$2 > height && b.$2 > height) continue;
      final rgb = (v[k + 3] * 255).round() << 16 | (v[k + 4] * 255).round() << 8 | (v[k + 5] * 255).round();
      take(a.$1, a.$2);
      take(b.$1, b.$2);
      if (rgb != tone) flush();
      tone = rgb;
      run
        ..add(a.$1)
        ..add(a.$2)
        ..add(b.$1)
        ..add(b.$2);
    }
  }

  // Grados que está girada la vista: los textos giran con ella.
  final view = math.atan2(-m[1] * height, m[0] * width) * 180 / math.pi;
  final hidden = {
    for (final g in doc.lines.groups)
      if (!g.visible) (g.name, g.gate),
  };
  void text(DrawingText t) {
    if (hidden.contains((t.layer, t.gate))) return;
    final px = t.emHeight * pxPerUnit;
    if (t.height * pxPerUnit < 0.2 || px > 20000) return;
    final o = at(t.x, t.y);
    final wrap = t.wrapWidth * pxPerUnit * 1.1;
    final wide = math.max(wrap, px * (t.text.length + 2) * math.max(1, t.widthFactor));
    if (o.$1 < -wide || o.$1 > width + wide || o.$2 < -wide || o.$2 > height + wide) return;
    // Caja aproximada del texto, girada con él.
    final rows = t.text.split('\n');
    final longest = rows.fold(0, (n, r) => math.max(n, r.length)) * px * t.widthFactor;
    final tw = wrap > 0 ? math.min(wrap, longest * 0.75) : longest * 0.75;
    final th = px * 1.4 * math.max(rows.length, wrap > 0 ? (longest * 0.6 / wrap).ceil() : 1);
    final turn = (view - t.rotation) * math.pi / 180;
    final cos = math.cos(turn), sin = math.sin(turn);
    final xs = <double>[], ys = <double>[];
    for (final x in [-tw * t.alignX / 2, tw * (1 - t.alignX / 2)]) {
      for (final y in [-th, th]) {
        xs.add(o.$1 + x * cos - y * sin);
        ys.add(o.$2 + x * sin + y * cos);
      }
    }
    final c = t.clip;
    final window = c == null ? null : flat([(c.$1, c.$2), (c.$3, c.$2), (c.$3, c.$4), (c.$1, c.$4)]);
    // Un rótulo fuera de su ventana no se ve: tampoco ensancha el recorte.
    if (window != null) {
      takeBox(xs.reduce(math.min), ys.reduce(math.min), xs.reduce(math.max), ys.reduce(math.max), window);
    } else {
      for (var i = 0; i < 4; i++) {
        take(xs[i], ys[i]);
      }
    }
    ops.add({
      't': 'text',
      's': t.text,
      'x': o.$1,
      'y': o.$2,
      'a': view - t.rotation,
      'h': t.paintEm * pxPerUnit,
      'k': t.paintStretch,
      'cap': t.face?.cap ?? 0.72,
      if (t.face != null) 'font': 'assets/fonts/${t.face!.family}.ttf',
      'ax': t.alignX,
      'ay': t.alignY.name,
      'wrap': wrap,
      'multi': t.multiline,
      'c': ink(t.color ?? 0xB7CACD),
      'clip': ?window,
    });
  }

  // Los rótulos van encima de los trazos de su nivel.
  var next = 0;
  void textsBelow(int level) {
    while (next < doc.texts.length && doc.texts[next].level < level) {
      final t = doc.texts[next++];
      flush();
      reach(t.level);
      text(t);
    }
  }

  if (doc.lines.groups.isEmpty) {
    segments(0, doc.lines.vertexCount);
  } else {
    for (final g in doc.lines.groups) {
      if (!g.visible) continue;
      textsBelow(g.level);
      reach(g.level);
      if (g.weight != weight) {
        flush();
        weight = g.weight;
      }
      segments(g.firstVertex, g.vertexCount);
    }
  }
  textsBelow(doc.masks.length + 1);
  flush();
  reach(doc.masks.length + 1);

  for (final k in marks) {
    if (k.fill.length > 2) ops.add({'t': 'fill', 'c': ink(mint, 46), 'p': flat(k.fill)});
    for (final point in [...k.fill, ...k.dots, for (final path in k.paths) ...path]) {
      final q = at(point.$1, point.$2);
      take(q.$1, q.$2);
    }
    for (final path in k.paths) {
      final p = flat(path);
      ops.add({
        't': 'lines',
        'c': ink(mint),
        'w': 2.5,
        'p': Float32List.fromList([
          for (var i = 0; i + 3 < p.length; i += 2) ...[p[i], p[i + 1], p[i + 2], p[i + 3]],
        ]),
      });
    }
    for (final d in k.dots) {
      final q = at(d.$1, d.$2);
      ops.add({'t': 'dot', 'c': ink(mint), 'x': q.$1, 'y': q.$2});
    }
  }
  // Los rótulos, encima de todas las medidas.
  Map<String, Object> label(String s, double x, double y) => {
    't': 'label',
    's': s,
    'x': x,
    'y': y,
    'c': ink(mint),
    'bg': paper ? 0xEBFFFFFF : 0xE6101B1F,
    // En papel, halo alrededor de las letras: una caja taparía el dibujo.
    'halo': paper,
  };
  for (final k in marks) {
    final l = k.label;
    if (l == null) continue;
    final q = at(l.$1.$1, l.$1.$2);
    if (q.$1 < 0 || q.$1 > width || q.$2 < 0 || q.$2 > height) continue;
    final y = q.$2 - l.$3, half = _cols(l.$2) * 4.5 + 7;
    take(q.$1 - half, y - 11);
    take(q.$1 + half, y + 11);
    ops.add(label(l.$2, q.$1, y));
  }
  if (x1 < x0) {
    (x0, y0, x1, y1) = (0, 0, width, height);
  } else {
    (x0, y0, x1, y1) = (math.max(0, x0 - 16), math.max(0, y0 - 16), math.min(width, x1 + 16), math.min(height, y1 + 16));
  }
  if (foot != null) {
    x1 = math.max(x1, x0 + _cols(foot) * 9 + 38);
    y1 += 30;
    ops.add({...label(foot, x0 + 12, y1 - 18), 'left': true});
  }

  return {'left': x0, 'top': y0, 'width': x1 - x0, 'height': y1 - y0, 'pdf': paper, 'ops': ops};
}

/// Ancho de un rótulo en letras latinas: los ideogramas y el hangul ocupan casi el doble.
int _cols(String s) => s.runes.fold(0, (n, r) => n + (r >= 0x2E80 ? 2 : 1));
