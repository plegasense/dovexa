import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dovexa/io/dxf_loader.dart';
import 'package:dovexa/model/plan_geometry.dart';
import 'package:flutter_test/flutter_test.dart';

/// Entidades escritas como «código|valor»; los bloques, aparte.
DxfData _plan(List<String> entities, {List<String> blocks = const []}) => parseDxfBytes(
  Uint8List.fromList(
    utf8.encode(
      [
        if (blocks.isNotEmpty) ...['0|SECTION', '2|BLOCKS', ...blocks, '0|ENDSEC'],
        '0|SECTION', '2|ENTITIES', ...entities, '0|ENDSEC', '0|EOF', //
      ].map((p) => '${p.split('|')[0]}\n${p.split('|').sublist(1).join('|')}\n').join(),
    ),
  ),
  't.dxf',
  plan: true,
);

List<String> _line(num x0, num y0, num x1, num y1, [String layer = '0']) => [
  '0|LINE', '8|$layer', '10|$x0', '20|$y0', '11|$x1', '21|$y1', //
];

List<String> _square(num x, num y, num s) => [
  ..._line(x, y, x + s, y),
  ..._line(x + s, y, x + s, y + s),
  ..._line(x + s, y + s, x, y + s),
  ..._line(x, y + s, x, y),
];

bool _all(PlanObject o) => true;

/// Coordenadas relativas al origen local del plano.
(PlanGeometry, Pt Function(num, num)) _open(DxfData d) {
  final (lines, _) = d.build();
  final (ox, oy) = (lines.origin.$1, lines.origin.$2);
  return (d.geometry!, (x, y) => (x - ox, y - oy));
}

void main() {
  test('engancha a extremo, punto medio, cruce, centro y sobre la línea', () {
    final (g, at) = _open(
      _plan([
        ..._line(0, 0, 10, 0),
        ..._line(3, -2, 3, 5),
        '0|CIRCLE', '8|0', '10|20', '20|0', '40|2', //
      ]),
    );
    Snap snap(num x, num y) {
      final q = at(x, y);
      return g.snap(q.$1, q.$2, 0.4, _all);
    }

    expect(snap(10.1, 0.1).kind, SnapKind.endpoint);
    expect(snap(5.1, 0.1).kind, SnapKind.midpoint);
    expect(snap(3.1, 0.1).kind, SnapKind.intersection);
    expect(snap(20.1, 0.1).kind, SnapKind.centre);
    expect(snap(7.5, 0.1).kind, SnapKind.onLine);
    expect(snap(7.5, 3).kind, SnapKind.free);
    final end = snap(10.1, 0.1);
    expect((end.x, end.y), at(10, 0));
  });

  test('la esquina del dibujo manda sobre la línea de cota que empieza a un pelo', () {
    final (g, at) = _open(
      _plan(
        [..._line(0, 0, 10, 0), '0|DIMENSION', '8|0', '2|D', '70|0', '42|10'],
        blocks: ['0|BLOCK', '2|D', '10|0', '20|0', ..._line(0, 0.6, 0, 5), '0|ENDBLK'],
      ),
    );
    final q = at(0, 0.5);
    final s = g.snap(q.$1, q.$2, 1, _all);
    expect((s.x, s.y), at(0, 0));
    // Lejos de lo dibujado, la cota sí engancha.
    final top = at(0, 5.1);
    final t = g.snap(top.$1, top.$2, 1, _all);
    expect((t.x, t.y), at(0, 5));
  });

  test('lo apagado ni se toca ni engancha', () {
    final (g, at) = _open(_plan(_line(0, 0, 10, 0, 'B')));
    final q = at(10, 0);
    expect(g.hit(q.$1, q.$2, 1, (o) => o.layer != 'B'), -1);
    expect(g.snap(q.$1, q.$2, 1, (o) => o.layer != 'B').kind, SnapKind.free);
  });

  test('contorno cerrado de líneas sueltas, aunque una se repita; abierto no', () {
    final (g, _) = _open(_plan([..._square(0, 0, 4), ..._line(4, 0, 4, 4), ..._line(10, 0, 12, 0)]));
    final c = g.contour(0, 1e-6, _all)!;
    expect(c.area, closeTo(16, 1e-9));
    expect(c.perimeter, closeTo(16, 1e-9));
    expect(c.approx, isFalse);
    expect(g.contour(5, 1e-6, _all), isNull);
  });

  test('área con arco: semicírculo de polilínea y círculo', () {
    final (g, _) = _open(
      _plan([
        // Cuerda de 0 a 10 y vuelta por media circunferencia.
        '0|LWPOLYLINE', '8|0', '90|2', '70|1', '10|0', '20|0', '10|10', '20|0', '42|1', //
        '0|CIRCLE', '8|0', '10|50', '20|0', '40|3',
      ]),
    );
    final half = g.contour(0, 1e-6, _all)!;
    expect(half.area, closeTo(math.pi * 25 / 2, 1e-6));
    expect(half.perimeter, closeTo(10 + math.pi * 5, 1e-6));
    final circle = g.contour(g.length - 1, 1e-6, _all)!;
    expect(circle.area, closeTo(math.pi * 9, 1e-6));
  });

  test('un sombreado con arco horario queda cerrado', () {
    // Borde: lado de (10,0) a (0,0) y media circunferencia por arriba recorrida en horario.
    final (g, at) = _open(
      _plan([
        '0|HATCH', '8|0', '2|ANSI31', '70|0', '91|1', '92|1', '93|2', //
        '72|1', '10|10', '20|0', '11|0', '21|0',
        '72|2', '10|5', '20|0', '40|5', '50|180', '51|360', '73|0',
        '97|0', '75|0',
      ]),
    );
    final c = g.contour(0, 1e-6, _all)!;
    expect(c.area, closeTo(math.pi * 25 / 2, 1e-6));
    final top = at(5, 5);
    expect(g.hit(top.$1, top.$2, 0.01, _all), isNot(-1));
  });

  test('bloque escalado por igual conserva el arco; deformado pasa a cuerdas con centro', () {
    List<String> insert(num x, num sx, num sy) => ['0|INSERT', '8|0', '2|ROUND', '10|$x', '20|0', '41|$sx', '42|$sy'];
    final (g, at) = _open(
      _plan(
        [...insert(0, -2, 2), ...insert(100, 2, 1)],
        blocks: ['0|BLOCK', '2|ROUND', '10|0', '20|0', '0|CIRCLE', '8|0', '10|1', '20|0', '40|1', '0|ENDBLK'],
      ),
    );
    final round = g.objects.first;
    expect(round.block, 'ROUND');
    expect(g.type(round.first), kArc);
    expect(g.p[round.first * 5 + 2], closeTo(2, 1e-9));
    expect(g.start(round.first).$1 - at(-2, 0).$1, closeTo(-2, 1e-9));
    final oval = g.objects.last;
    expect(g.type(oval.first), kChord);
    final c = at(102, 0);
    expect(g.snap(c.$1, c.$2, 0.1, _all).kind, SnapKind.centre);
    expect(g.closedObject(oval, 1e-6)!.approx, isTrue);
  });

  test('lejos del origen no se pierde precisión', () {
    final (g, _) = _open(_plan(_line(4500000.001, 4400000, 4500000.004, 4400000)));
    expect(g.lengthOf(0), closeTo(0.003, 1e-8));
  });

  test('cota: lo que pone y lo que mide', () {
    PlanDim dim(String text, {num measure = 12.5, int type = 0, num factor = 1}) {
      final d = _plan([
        '0|DIMENSION', '8|0', '2|D', '70|$type', '1|$text', '42|$measure', '144|$factor', //
      ], blocks: ['0|BLOCK', '2|D', '10|0', '20|0', ..._line(0, 0, 1, 0), '0|ENDBLK']);
      d.build();
      expect(d.geometry!.objects.length, 1);
      return d.geometry!.objects.single.dim!;
    }

    expect(dim('').mismatch, isFalse);
    expect(dim('<> mm').mismatch, isFalse);
    expect(dim('12,5').mismatch, isFalse);
    expect(dim('13').mismatch, isFalse);
    expect(dim('15 APPROX').mismatch, isTrue);
    expect(dim('VER DETALLE').mismatch, isFalse);
    expect(dim('125', factor: 10).mismatch, isFalse);
    expect(dim('90', measure: math.pi / 2, type: 2).mismatch, isFalse);
    expect(dim('15', measure: 0).mismatch, isFalse);
  });

  test('lo que no se dibuja se apunta donde está, también dentro de un bloque', () {
    List<String> missing(num x, num y) => ['0|DVXMISSING', '8|0', '2|3DSOLID', '10|$x', '20|$y'];
    final d = _plan(
      [
        ..._line(0, 0, 10, 0),
        ...missing(5000, 5000),
        '0|INSERT', '8|0', '2|B', '10|100', '20|0', //
      ],
      blocks: ['0|BLOCK', '2|B', '10|0', '20|0', ...missing(1, 2), '0|ENDBLK'],
    );
    expect(d.missingAt['3DSOLID'], [(5000.0, 5000.0), (101.0, 2.0)]);
    // Ni dibuja nada, ni cuenta como objeto, ni agranda el encuadre.
    expect(d.geometry == null, isFalse);
    final (lines, _) = d.build();
    expect(lines.segmentCount, 1);
    expect(lines.bounds.max[0], 10);
  });

  test('objetos sueltos lejanos: un sitio por zona', () {
    final d = _plan([
      for (var i = 0; i < 200; i++) ..._line(i % 10, i ~/ 10, i % 10 + 1, i ~/ 10),
      ..._line(9000, 0, 9001, 0),
      ..._line(9001, 0, 9002, 0),
      ..._line(0, -7000, 1, -7000),
    ]);
    expect(d.farObjects, isTrue);
    expect(d.farAt, hasLength(2));
  });

  test('distancia, polígono y ángulo', () {
    expect(distance((0, 0), (3, 4)), 5);
    expect(polygonArea([(0, 0), (4, 0), (4, 3)]), (6.0, 12.0));
    expect(angleAt((1, 0), (0, 0), (0, 5)), closeTo(90, 1e-12));
  });
}
