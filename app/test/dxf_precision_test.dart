import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dovexa/io/dxf_loader.dart';
import 'package:dovexa/io/dxf_writer.dart';
import 'package:dovexa/model/document.dart';
import 'package:dovexa/model/shapes.dart';
import 'package:flutter_test/flutter_test.dart';

/// Grupos escritos como «código|valor».
Uint8List _dxf(List<String> entities) => Uint8List.fromList(utf8.encode([
  '0|SECTION', '2|ENTITIES', ...entities, '0|ENDSEC', '0|EOF',
].map((p) => '${p.split('|')[0]}\n${p.split('|')[1]}\n').join()));

List<String> _line(double x0, double y0, double x1, double y1) =>
    ['0|LINE', '8|A', '10|$x0', '20|$y0', '11|$x1', '21|$y1'];

DrawingDocument _load(Uint8List bytes) {
  final data = parseDxfBytes(bytes, 't.dxf');
  final (lines, texts) = data.build();
  return DrawingDocument('t.dxf', lines, texts, data.insUnits);
}

/// Coordenadas del archivo de cada vértice.
List<(double, double)> _points(DrawingDocument d) {
  final v = d.lines.vertices;
  final (ox, oy) = d.lines.origin;
  return [for (var i = 0; i < v.length; i += 6) (v[i] + ox, v[i + 1] + oy)];
}

void main() {
  const x = 500000.123, y = 4500000.456; // UTM, en metros
  final utm = _dxf([
    ..._line(x, y, x + 10.001, y),
    ..._line(x, y + 0.002, x + 10.001, y + 0.002),
    '0|TEXT', '8|A', '10|${x + 1.5}', '20|${y + 2.25}', '40|1', '1|hola',
    // Un objeto suelto en el origen no debe arrastrar la precisión del plano.
    ..._line(0, 0, 1, 0),
  ]);

  test('en coordenadas UTM se conservan los milímetros', () {
    final d = _load(utm);
    final p = _points(d);
    expect(p[0].$1, closeTo(x, 1e-4));
    expect(p[0].$2, closeTo(y, 1e-4));
    expect(p[1].$1 - p[0].$1, closeTo(10.001, 1e-4));
    expect(p[2].$2 - p[0].$2, closeTo(0.002, 1e-4));
    final (ox, oy) = d.lines.origin;
    expect(d.texts.single.x + ox, closeTo(x + 1.5, 1e-4));
    expect(d.texts.single.y + oy, closeTo(y + 2.25, 1e-4));
    expect(d.lines.bounds.max[1] + oy, closeTo(y + 0.002, 1e-4));
    expect(buildShapes(d.lines).any((s) => (s.length - 10.001).abs() < 1e-4), isTrue);
  });

  test('exportar devuelve las coordenadas del archivo', () {
    final d = _load(utm), again = _load(writeDxf(d));
    final a = _points(d), b = _points(again);
    expect(b.length, a.length);
    for (var i = 0; i < a.length; i++) {
      expect(b[i].$1, closeTo(a[i].$1, 1e-4));
      expect(b[i].$2, closeTo(a[i].$2, 1e-4));
    }
    expect(again.texts.single.x + again.lines.origin.$1, closeTo(x + 1.5, 1e-4));
  });

  test('al exportar, un polígono no se vuelve círculo y un círculo sigue siéndolo', () {
    final d = _load(_dxf([
      '0|LWPOLYLINE', '8|A', '90|13', '70|1',
      for (var i = 0; i < 13; i++) ...['10|${900 * math.cos(2 * math.pi * i / 13)}', '20|${900 * math.sin(2 * math.pi * i / 13)}'],
      '0|CIRCLE', '8|A', '10|3000', '20|0', '40|900',
      '0|CIRCLE', '8|A', '10|5', '20|0', '40|0.05',
    ]));
    final kinds = [for (final s in buildShapes(d.lines)) s.kind];
    expect(kinds, [ShapeKind.polygon, ShapeKind.circle, ShapeKind.circle]);
    final out = utf8.decode(writeDxf(d));
    expect('\nCIRCLE\n'.allMatches(out).length, 2);
    expect('\nLWPOLYLINE\n'.allMatches(out).length, 1);
  });

  test('un dibujo cerca del origen no se desplaza', () {
    expect(_load(_dxf(_line(10, 20, 110, 20))).lines.origin, (0.0, 0.0));
  });
}
