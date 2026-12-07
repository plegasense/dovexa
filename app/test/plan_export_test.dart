import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dovexa/io/dxf_writer.dart';
import 'package:dovexa/model/document.dart';
import 'package:dovexa/model/lines.dart';
import 'package:dovexa/model/mesh.dart' show Bounds;
import 'package:dovexa/model/plan_export.dart';
import 'package:dovexa/render/camera.dart';
import 'package:dovexa/ui/plan_share.dart' show wholeView;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' as vm;

/// Dos capas: una línea roja visible (con un texto) y una apagada; y otra línea fuera de la vista.
DrawingDocument _doc() {
  List<double> v(double x, double y) => [x, y, 0, 1, 0, 0];
  final lines = LineSet(
    vertices: Float32List.fromList([
      ...v(0, 0), ...v(10, 0), ...v(500, 500), ...v(600, 500), //
      ...v(0, 5), ...v(10, 5),
    ]),
    bounds: Bounds([0, 0, 0], [600, 500, 0]),
    groups: [LineGroup('Ve', 0, 4), LineGroup('No', 4, 2)],
  );
  final doc = DrawingDocument(
    'p.dwg',
    lines,
    [
      DrawingText(1, 1, 2, 90, 'dentro', layer: 'Ve'),
      DrawingText(1, 2, 2, 0, 'apagado', layer: 'No'),
    ],
    4,
  )..layers = [DrawingLayer('Ve'), DrawingLayer('No', off: true)];
  return doc..applyLayers();
}

/// Un punto del dibujo es un punto de pantalla; (0, 0) en el centro de 100 × 100.
Map<String, Object> _export(DrawingDocument doc, {bool paper = false, List<ExportMark> marks = const []}) => buildExport(
  doc,
  matrix: vm.Matrix4.diagonal3Values(0.02, 0.02, 1),
  width: 100,
  height: 100,
  pxPerUnit: 1,
  marks: marks,
  paper: paper,
);

void _near(Object? got, List<num> want) {
  final values = (got! as List).cast<num>();
  expect(values, hasLength(want.length));
  for (var i = 0; i < want.length; i++) {
    expect(values[i], closeTo(want[i], 1e-4));
  }
}

void main() {
  test('sale lo que se ve: ni capas apagadas ni lo que cae fuera', () {
    final ops = _export(_doc())['ops'] as List<Map<String, Object>>;
    expect(ops.map((o) => o['t']), ['lines', 'text']);
    _near(ops[0]['p'], [50, 50, 60, 50]);
    expect(ops[0]['c'], 0xFFFF0000);
    expect(ops[1]['s'], 'dentro');
    _near([ops[1]['x'], ops[1]['y'], ops[1]['a']], [51, 49, -90]);
  });

  test('con el plano girado, los textos giran con él', () {
    final ops = buildExport(
      _doc(),
      matrix: vm.Matrix4.rotationZ(math.pi / 2) * vm.Matrix4.diagonal3Values(0.02, 0.02, 1) as vm.Matrix4,
      width: 100,
      height: 100,
      pxPerUnit: 1,
    )['ops'] as List<Map<String, Object>>;
    final text = ops.singleWhere((o) => o['t'] == 'text');
    // Girado 90° en el dibujo y otros 90° la vista: queda boca abajo.
    _near([text['x'], text['y'], text['a']], [49, 49, -180]);
  });

  test('sin márgenes vacíos: se recorta a lo dibujado', () {
    final out = _export(_doc());
    final left = out['left'] as double, top = out['top'] as double;
    final right = left + (out['width'] as double), bottom = top + (out['height'] as double);
    expect(left, inInclusiveRange(20, 50));
    expect(top, inInclusiveRange(15, 49));
    expect(right, inInclusiveRange(75.9, 90));
    expect(bottom, inInclusiveRange(66, 85));
  });

  // En una presentación hay rótulos del modelo que caen fuera de su ventana gráfica.
  test('un rótulo recortado por su ventana no ensancha la imagen', () {
    String box(DrawingDocument doc) {
      final out = _export(doc);
      return [for (final k in ['left', 'top', 'width', 'height']) (out[k] as double).toStringAsFixed(3)].join(' ');
    }

    final doc = _doc();
    doc.texts.addAll([
      DrawingText(-45, -45, 2, 0, 'fuera', layer: 'Ve')..clip = (30, 30, 40, 40),
      DrawingText(0, 0, 300, 0, 'enorme', layer: 'Ve')..clip = (0, 0, 10, 5),
    ]);
    expect(box(doc), box(_doc()));
  });

  test('en papel blanco lo claro se oscurece', () {
    expect(paperColor(0xFFFFFF), 0x000000);
    expect(paperColor(0xB7CACD), lessThan(0x808080));
    expect(paperColor(0xFF0000), 0xFF0000);
    expect(paperColor(0xFFFF00), isNot(0xFFFF00));
    expect(paperColor(0x0000FF), 0x0000FF);
    expect(paperColor(0x00FF00) >> 8 & 255, lessThan(200));
  });

  test('en papel blanco los rellenos conservan su color, salvo el blanco', () {
    final square = [Float64List.fromList([0, 0, 5, 0, 5, 5])];
    final doc = _doc()
      ..fills = [DrawingFill('Ve', '', 0xD4D4D4, square), DrawingFill('Ve', '', 0xFFFFFF, square)];
    final ops = _export(doc, paper: true)['ops'] as List<Map<String, Object>>;
    expect([for (final o in ops) if (o['t'] == 'area') o['c']], [0xFFD4D4D4, 0xFF000000]);
  });

  test('las medidas van encima, con su rótulo', () {
    final ops = _export(
      _doc(),
      marks: const [
        ExportMark(
          paths: [
            [(0, 0), (10, 0), (10, 10)],
          ],
          dots: [(0, 0)],
          label: ((5, 0), '10 mm', 26),
        ),
      ],
    )['ops'] as List<Map<String, Object>>;
    expect(ops.map((o) => o['t']), ['lines', 'text', 'lines', 'dot', 'label']);
    _near(ops[2]['p'], [50, 50, 60, 50, 60, 50, 60, 40]);
    _near([ops.last['x'], ops.last['y']], [55, 24]);
    expect(ops.last['s'], '10 mm');
  });

  test('el DXF lleva solo las capas visibles y las unidades de lo que se ve', () {
    final doc = _doc();
    String dxf() => utf8.decode(writeDxf(doc));
    expect(dxf(), contains('dentro'));
    expect(dxf(), isNot(contains('apagado')));
    expect(dxf(), contains('\$INSUNITS\n 70\n4\n'));
    doc
      ..sheet = 0
      ..paperUnit = 0;
    expect(dxf(), contains('\$INSUNITS\n 70\n1\n'));
  });

  test('el PDF de todo el dibujo recoge también lo que no está en pantalla', () {
    final doc = _doc();
    // Vista de plano muy acercada a la primera línea.
    final close = OrbitCamera()
      ..ortho = true
      ..yaw = -math.pi / 2
      ..pitch = math.pi / 2 - 0.001
      ..distance = 5;
    final (cam, view) = wholeView(doc, close);
    expect(view.longestSide, 1000);
    final out = buildExport(
      doc,
      matrix: cam.projection(view.width / view.height) * cam.viewMatrix(),
      width: view.width,
      height: view.height,
      pxPerUnit: view.height / (2 * cam.distance * math.tan(cam.fovY / 2)),
      paper: true,
    );
    final p = [
      for (final o in out['ops'] as List<Map<String, Object>>)
        if (o['t'] == 'lines') ...(o['p'] as Float32List),
    ];
    // Las dos líneas de la capa visible, enteras y dentro de la hoja.
    expect(p, hasLength(8));
    for (var i = 0; i < p.length; i += 2) {
      expect(p[i], inInclusiveRange(0, view.width));
      expect(p[i + 1], inInclusiveRange(0, view.height));
    }
  });

  for (final plan in [true, false]) {
    test('el PDF de todo el dibujo alcanza los rótulos de fuera (plano: $plan)', () {
      final doc = _doc();
      if (!plan) doc.layers = [];
      doc.texts.add(DrawingText(0, -40, 4, 0, 'VISTA FRONTAL', layer: 'Ve'));
      final top = OrbitCamera()
        ..ortho = true
        ..yaw = -math.pi / 2
        ..pitch = math.pi / 2 - 0.001;
      final (cam, view) = wholeView(doc, top);
      final out = buildExport(
        doc,
        matrix: cam.projection(view.width / view.height) * cam.viewMatrix(),
        width: view.width,
        height: view.height,
        pxPerUnit: view.height / (2 * cam.distance * math.tan(cam.fovY / 2)),
        paper: true,
      );
      final o = (out['ops'] as List<Map<String, Object>>).firstWhere((o) => o['s'] == 'VISTA FRONTAL');
      expect(o['x'], inInclusiveRange(0, view.width));
      expect(o['y'], inInclusiveRange(0, view.height));
    });
  }
}
