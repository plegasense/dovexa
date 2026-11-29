import 'dart:convert';
import 'dart:typed_data';

import 'package:dovexa/io/dxf_fills.dart';
import 'package:dovexa/io/dxf_loader.dart';
import 'package:dovexa/io/dxf_writer.dart';
import 'package:dovexa/model/document.dart';
import 'package:dovexa/model/plan_export.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' as vm;

/// Entidades escritas como «código|valor».
DxfData _dxf(List<String> entities, {bool plan = true, List<String> head = const []}) => parseDxfBytes(
  Uint8List.fromList(
    utf8.encode(
      [
        ...head, '0|SECTION', '2|ENTITIES', ...entities, '0|ENDSEC', '0|EOF', //
      ].map((p) => '${p.split('|')[0]}\n${p.split('|')[1]}\n').join(),
    ),
  ),
  't.dxf',
  plan: plan,
);

DrawingDocument _doc(DxfData d) {
  final (lines, texts) = d.build();
  return DrawingDocument('t.dwg', lines, texts, d.insUnits, d.truncated)
    ..layers = d.planLayers
    ..fills = d.fills
    ..geometry = d.geometry
    ..applyLayers();
}

List<String> _square(int flags, num a, num b) => [
  '92|$flags', '72|0', '73|1', '93|4', //
  '10|$a', '20|$a', '10|$b', '20|$a', '10|$b', '20|$b', '10|$a', '20|$b', '97|0',
];

List<String> _hatch({required bool solid, bool hole = false, List<String> pattern = const []}) => [
  '0|HATCH', '8|muro', '2|P', '70|${solid ? 1 : 0}', '71|0', '91|${hole ? 2 : 1}', //
  ..._square(3, 0, 10),
  if (hole) ..._square(2, 3, 7),
  '75|0', '76|1', if (pattern.isNotEmpty) ...['52|0', '41|1', '77|0', '78|1', ...pattern], '98|0',
];

/// Rayas horizontales separadas 1.
const _flat = ['53|0', '43|0', '44|0', '45|0', '46|1', '79|0'];

void main() {
  test('los bordes sueltos de un sombreado se encadenan aunque vengan al revés', () {
    final loop = hatchLoop([
      [1, 0, 0, 0],
      [1, 0, 1, 1],
      [0, 0, 1, 1],
    ]);
    expect(loop, [0, 0, 1, 0, 1, 0, 1, 1, 1, 1, 0, 0]);
  });

  test('un sombreado imposible de dibujar a rayas se queda sin ellas', () {
    final square = [
      Float64List.fromList([0, 0, 10, 0, 10, 10, 0, 10]),
    ];
    final dense = HatchLine(0)..oy = 1e-6;
    expect(hatchLines([dense], square, [1, 0, 0, 1, 0, 0]), isNull);
  });

  test('un sombreado macizo se rellena y respeta su isla', () {
    final d = _dxf(_hatch(solid: true, hole: true));
    final doc = _doc(d);
    expect(doc.fills.single.loops, hasLength(2));
    expect(doc.lines.vertexCount ~/ 2, 8);
    expect(doc.info?.counts ?? const {}, isEmpty);
  });

  test('un sombreado que no cabe a rayas se enseña como tono', () {
    final data = _dxf(_hatch(solid: false, pattern: ['53|0', '43|0', '44|0', '45|0', '46|0.000001', '79|0']));
    final d = _doc(data);
    expect(d.lines.vertexCount ~/ 2, 4);
    expect(d.fills.single.alpha, 200); // tupido: casi macizo
    expect(data.hatchOutlines, 1);
  });

  test('un sombreado se tiene por tupido por sus rayas, no por su tamaño', () {
    final square = [
      Float64List.fromList([0, 0, 10, 0, 10, 10, 0, 10]),
    ];
    const unit = <double>[1, 0, 0, 1, 0, 0];
    expect(denseHatch([HatchLine(45)..oy = 0.01], square, unit), isTrue);
    expect(denseHatch([HatchLine(0)..oy = 1], square, unit), isFalse);
  });

  test('los sombreados tupidos no dejan sin rayas a los demás', () {
    final dense = _hatch(solid: false, pattern: ['53|0', '43|0', '44|0', '45|0', '46|0.001', '79|0']);
    final sparse = [for (final p in _hatch(solid: false, pattern: _flat)) p == '8|muro' ? '8|poco' : p];
    final data = _dxf([for (var i = 0; i < 25; i++) ...dense, ...sparse]);
    expect(data.hatchOutlines, greaterThan(0));
    expect(data.fills.where((f) => f.layer == 'poco'), isEmpty);
  });

  test('las rayas de un sombreado se pintan y no se exportan', () {
    final d = _doc(_dxf(_hatch(solid: false, pattern: _flat)));
    expect(d.lines.vertexCount ~/ 2, 10);
    expect(d.lines.unbroken.vertexCount ~/ 2, 4);
    expect(d.fills, isEmpty);
  });

  test('las rayas con trazos y huecos se cortan', () {
    final d = _doc(_dxf(_hatch(solid: false, pattern: [..._flat.take(5), '79|2', '49|2', '49|-1'])));
    // De 0 a 10 con periodo 3: trazos en 0-2, 3-5, 6-8 y 9-10.
    expect(d.lines.vertexCount ~/ 2, 40);
  });

  test('una polilínea con anchura se rellena', () {
    final d = _doc(_dxf(['0|LWPOLYLINE', '8|0', '90|2', '70|0', '43|2', '10|0', '20|0', '10|10', '20|0']));
    expect(d.fills.single.loops.single, [0, 1, 10, 1, 10, -1, 0, -1]);
  });

  test('las líneas y trazos de los DXF antiguos se dibujan, el trazo sin cruzarse', () {
    final d = _doc(
      _dxf([
        '0|3DLINE', '8|0', '10|0', '20|0', '11|10', '21|0', //
        '0|TRACE', '8|0', '10|0', '20|1', '11|0', '21|2', '12|5', '22|1', '13|5', '23|2',
      ]),
    );
    expect(d.lines.vertexCount ~/ 2, 5);
    expect(d.fills.single.loops.single, [0, 1, 0, 2, 5, 2, 5, 1]);
  });

  test('un punto se ve, va a la imagen y al DXF exportado', () {
    final d = _doc(
      _dxf([
        '0|LINE', '8|0', '10|0', '20|0', '11|10', '21|0', //
        '0|POINT', '8|0', '10|5', '20|5',
        ..._hatch(solid: true),
      ]),
    );
    expect(d.fills.where((f) => f.isPoint), hasLength(1));
    final out = buildExport(
      d,
      matrix: vm.makeOrthographicMatrix(-1, 11, -1, 11, -1, 1),
      width: 120,
      height: 120,
      pxPerUnit: 10,
    );
    final kinds = [for (final op in out['ops'] as List) (op as Map)['t']];
    expect(kinds.where((k) => k == 'point'), hasLength(1));
    expect(kinds.where((k) => k == 'area'), hasLength(1));
    expect(kinds.indexOf('area'), lessThan(kinds.indexOf('lines')));
    final dxf = utf8.decode(writeDxf(d));
    expect('AcDbPoint'.allMatches(dxf), hasLength(1));
    expect(dxf, isNot(contains('HATCH')));
  });

  test('la marca de un punto (PDMODE, PDSIZE) se dibuja y no cuenta como geometría', () {
    List<String> point(int mode) => ['0|POINT', '8|0', '10|5', '20|5', '70|$mode', '40|2'];
    // 35: aspa de lado 2·tamaño y círculo de diámetro el tamaño; el punto queda debajo.
    final d = _doc(_dxf(point(35)));
    final b = d.lines.bounds;
    expect([b.min[0], b.min[1], b.max[0], b.max[1]], [3, 3, 7, 7]);
    expect(d.lines.segmentCount, 2 + 32);
    expect(d.fills.single.isPoint, isTrue);
    // 65: sin punto, solo el cuadrado.
    final square = _doc(_dxf(point(65)));
    expect(square.lines.segmentCount, 4);
    expect(square.fills, isEmpty);
  });

  test('una máscara (WIPEOUT) tapa lo anterior, no lo posterior, y no cambia lo que se mide', () {
    List<String> line(int y) => ['0|LINE', '8|0', '10|0', '20|$y', '11|10', '21|$y'];
    // Rectángulo de 2×2 con la esquina en (4, 4).
    final d = _doc(
      _dxf([
        ...line(5), //
        '0|WIPEOUT', '8|0', '10|4', '20|4', '11|2', '21|0', '12|0', '22|2', '13|1', '23|1', //
        '14|-0.5', '24|-0.5', '14|0.5', '24|0.5',
        ...line(6),
      ]),
    );
    final (mask, cover) = d.masks.single;
    final l = mask.loops.single;
    final o = d.lines.origin;
    expect({for (var i = 0; i < l.length; i += 2) ((l[i] + o.$1).round(), (l[i + 1] + o.$2).round())}, {
      (4, 4), (6, 4), (6, 6), (4, 6), //
    });
    expect(cover.vertexCount, 6);
    expect([for (final g in d.lines.groups) g.level], [0, 1]);
    expect(d.lines.segmentCount, 2);
    expect(d.geometry!.length, 2);
    // En la imagen: el hueco se abre, se pinta lo tapado, se cierra y se pinta lo demás.
    final out = buildExport(
      d,
      matrix: vm.makeOrthographicMatrix(-1, 11, -1, 11, -1, 1),
      width: 120,
      height: 120,
      pxPerUnit: 10,
      paper: true,
    );
    final ops = out['ops'] as List;
    expect([for (final op in ops) (op as Map)['t']], ['area', 'hole', 'lines', 'unhole', 'lines']);
    expect((ops.first as Map)['c'], 0xFFFFFFFF);
    expect(RegExp(r'AcDbLine\b').allMatches(utf8.decode(writeDxf(d))), hasLength(2));
  });

  test('los grosores se ven si el autor los dejó a la vista: por objeto, por capa y por bloque', () {
    List<String> line(String layer, int y, [int? weight]) => [
      '0|LINE', '8|$layer', if (weight != null) '370|$weight', '10|0', '20|$y', '11|10', '21|$y', //
    ];
    DrawingDocument open(int display) => _doc(
      _dxf(
        [
          ...line('0', 1), // la de serie
          ...line('muro', 2), // la de su capa: 0,50
          ...line('0', 3, 100),
          '0|INSERT', '8|0', '370|35', '2|b', '10|0', '20|0',
        ],
        head: [
          '0|SECTION', '2|HEADER', '9|\$LWDISPLAY', '290|$display', '0|ENDSEC', //
          '0|SECTION', '2|TABLES', '0|TABLE', '2|LAYER', '0|LAYER', '2|muro', '370|50', '0|ENDTAB', '0|ENDSEC',
          '0|SECTION', '2|BLOCKS', '0|BLOCK', '2|b', ...line('0', 4, -2), '0|ENDBLK', '0|ENDSEC',
        ],
      ),
    );
    final doc = open(1);
    final v = doc.lines.vertices;
    final origin = doc.lines.origin.$2;
    final seen = {
      for (final g in doc.lines.groups)
        for (var i = g.firstVertex; i < g.firstVertex + g.vertexCount; i += 2)
          (v[i * 6 + 1] + origin).round(): (g.name, g.weight),
    };
    expect(seen, {1: ('0', 0), 2: ('muro', 2), 3: ('0', 3), 4: ('0', 1)});
    final ops = buildExport(
      doc,
      matrix: vm.makeOrthographicMatrix(-1, 11, -1, 11, -1, 1),
      width: 120,
      height: 120,
      pxPerUnit: 10,
      paper: true,
    )['ops'] as List;
    expect({for (final op in ops) (op as Map)['k']}, {null, 2, 3, 4});
    expect(open(0).lines.groups.map((g) => g.weight).toSet(), {0});
  });

  test('un DXF que no es plano no cambia: ni rellenos ni puntos', () {
    final d = _dxf([
      '0|POINT', '8|0', '10|5', '20|5', //
      ..._hatch(solid: true),
    ], plan: false);
    expect(d.fills, isEmpty);
  });
}
