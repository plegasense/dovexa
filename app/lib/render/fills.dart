import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:vector_math/vector_math.dart' as vm;

import '../model/document.dart';
import '../model/lines.dart';

/// Contorno de un relleno, relativo a su primer vértice para no perder precisión al acercar.
class _Shape {
  _Shape(DrawingFill f) : x = f.loops.first[0], y = f.loops.first[1] {
    for (final l in f.loops) {
      path.addPolygon([for (var i = 0; i + 1 < l.length; i += 2) Offset(l[i] - x, l[i + 1] - y)], true);
    }
    box = path.getBounds();
  }
  final double x, y;
  final path = Path()..fillType = PathFillType.evenOdd;
  late final Rect box;
}

/// De espacio del dibujo a pantalla: x' = a·x + c·y + e, y' = b·x + d·y + f.
(double, double, double, double, double, double) _affine(Size size, vm.Matrix4 m) {
  final s = m.storage, w = size.width / 2, h = size.height / 2;
  return (s[0] * w, -s[1] * h, s[4] * w, -s[5] * h, (s[12] + 1) * w, (1 - s[13]) * h);
}

/// Imagen de una vista, pintada en la zona [area] de una pantalla de tamaño [size], que al mover
/// la vista se recoloca en vez de volver a pintarse.
class ViewImage {
  ViewImage(this.image, this.area, this.size, vm.Matrix4 m, [this.shown = 0]) : view = _affine(size, m);
  final Image image;
  final Rect area;
  final Size size;
  final int shown;
  final (double, double, double, double, double, double) view;

  /// De la pantalla de entonces a la de ahora, con la misma forma que [_affine].
  (double, double, double, double, double, double) _to(vm.Matrix4 m) {
    final (a, b, c, d, e, f) = view;
    final (a2, b2, c2, d2, e2, f2) = _affine(size, m);
    final det = a * d - b * c;
    final k = (a2 * d - c2 * b) / det, l = (b2 * d - d2 * b) / det;
    final n = (c2 * a - a2 * c) / det, o = (d2 * a - b2 * c) / det;
    return (k, l, n, o, e2 - k * e - n * f, f2 - l * e - o * f);
  }

  /// Todavía sirve: tapa la pantalla y no se ha ampliado ni reducido tanto que se note.
  bool covers(Size now, vm.Matrix4 m) {
    if (now != size) return false;
    final (k, l, n, o, p, q) = _to(m);
    final det = k * o - l * n, area2 = det.abs();
    if (area2 < 1 / 2.56 || area2 > 2.56) return false;
    return [(0.0, 0.0), (now.width, 0.0), (0.0, now.height), (now.width, now.height)].every((corner) {
      final x = corner.$1 - p, y = corner.$2 - q;
      return area.contains(Offset((o * x - n * y) / det, (k * y - l * x) / det));
    });
  }

  void draw(Canvas canvas, vm.Matrix4 m) {
    final (k, l, n, o, p, q) = _to(m);
    canvas
      ..save()
      ..transform(Float64List(16)
        ..[0] = k
        ..[1] = l
        ..[4] = n
        ..[5] = o
        ..[10] = 1
        ..[12] = p
        ..[13] = q
        ..[15] = 1)
      ..drawImageRect(image, Offset.zero & Size(image.width.toDouble(), image.height.toDouble()), area,
          Paint()..filterQuality = FilterQuality.low)
      ..restore();
  }
}

/// El fondo de un plano: de ese color se pintan sus máscaras.
const planBackground = Color(0xFF0A1214);

/// A partir de aquí, pintar los rellenos uno a uno en cada fotograma no es fluido.
const _manyFills = 2000;

/// Como [paintFills]; con muchos rellenos, mientras se mueve la vista ([moving]) se reutiliza
/// su última imagen, que se hizo con un margen alrededor de la pantalla.
void paintPlanFills(Canvas canvas, Size size, vm.Matrix4 m, DrawingDocument doc, double dpr, bool moving) {
  if (doc.fills.length < _manyFills) return paintFills(canvas, size, m, doc.fills);
  var last = doc.fillImage as ViewImage?;
  final shown = Object.hashAll([for (final f in doc.fills) f.visible]);
  // Quieta, la imagen es la de esta vista exacta; en movimiento vale la que haya.
  if (last == null || last.shown != shown || !moving && (last.size != size || last.view != _affine(size, m))) {
    final mx = (size.width * dpr / 4).floor(), my = (size.height * dpr / 4).floor();
    final width = (size.width * dpr).round() + 2 * mx, height = (size.height * dpr).round() + 2 * my;
    final area = Rect.fromLTWH(-mx / dpr, -my / dpr, width / dpr, height / dpr);
    final recorder = PictureRecorder();
    final c = Canvas(recorder)
      ..scale(dpr)
      ..translate(-area.left, -area.top);
    paintFills(c, size, m, doc.fills, area);
    final picture = recorder.endRecording();
    last?.image.dispose();
    doc.fillImage = last = ViewImage(picture.toImageSync(width, height), area, size, m, shown);
    picture.dispose();
  }
  last.draw(canvas, m);
}

/// Pinta los rellenos y puntos visibles de un plano; [m] es la proyección (paralela) de la vista
/// y [area], la zona que se pinta (la pantalla, si no se dice otra).
void paintFills(Canvas canvas, Size size, vm.Matrix4 m, List<DrawingFill> fills, [Rect? area]) {
  final (a, b, c, d, e, f) = _affine(size, m);
  final transform = Float64List(16)
    ..[0] = a
    ..[1] = b
    ..[4] = c
    ..[5] = d
    ..[10] = 1
    ..[15] = 1;
  final view = area ?? Offset.zero & size;
  final paint = Paint();
  for (final fill in fills) {
    if (!fill.visible || fill.loops.isEmpty) continue;
    paint.color = fill.mask ? planBackground : Color(fill.alpha << 24 | fill.color);
    final window = fill.clip;
    if (fill.isPoint) {
      final p = fill.loops.first;
      final q = Offset(a * p[0] + c * p[1] + e, b * p[0] + d * p[1] + f);
      if (view.contains(q)) canvas.drawCircle(q, 1.4, paint);
      continue;
    }
    final shape = (fill.path ??= _Shape(fill)) as _Shape;
    final tx = a * shape.x + c * shape.y + e, ty = b * shape.x + d * shape.y + f;
    final r = shape.box;
    // Caja en pantalla (vale con la vista girada).
    final cx = a * r.center.dx + c * r.center.dy + tx, cy = b * r.center.dx + d * r.center.dy + ty;
    final rx = (a.abs() * r.width + c.abs() * r.height) / 2, ry = (b.abs() * r.width + d.abs() * r.height) / 2;
    if (cx + rx < view.left || cx - rx > view.right || cy + ry < view.top || cy - ry > view.bottom) continue;
    if (math.max(rx, ry) < 0.25) continue; // menos de medio píxel: ya se ve su contorno
    transform
      ..[12] = tx
      ..[13] = ty;
    canvas
      ..save()
      ..transform(transform);
    if (window != null) {
      canvas.clipRect(Rect.fromLTRB(window.$1 - shape.x, window.$2 - shape.y, window.$3 - shape.x, window.$4 - shape.y));
    }
    canvas
      ..drawPath(shape.path, paint)
      ..restore();
  }
}
