import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dovexa/io/dxf_loader.dart';
import 'package:dovexa/model/lines.dart';
import 'package:flutter_test/flutter_test.dart';

/// Lo que escribe el conversor de DWG: el modelo y, detrás de cada marca, una presentación.
DxfData _read(List<String> entities, {int? sheet}) => parseDxfBytes(
  Uint8List.fromList(
    utf8.encode(
      [
        '0|SECTION', '2|ENTITIES', ...entities, '0|ENDSEC', '0|EOF', //
      ].map((p) => '${p.split('|')[0]}\n${p.split('|').sublist(1).join('|')}\n').join(),
    ),
  ),
  't.dxf',
  plan: true,
  sheet: sheet,
);

List<String> _line(num x0, num y0, num x1, num y1, [String layer = '0']) => [
  '0|LINE', '8|$layer', '10|$x0', '20|$y0', '11|$x1', '21|$y1', //
];

List<String> _sheet(String name, {int unit = 1}) => [
  '0|DVXSHEET', '2|$name', '70|$unit', //
  ..._viewport(centre: (100, 100), size: (200, 200), view: (100, 100), height: 200),
];

/// [centre] y [size] sobre la hoja; [view] y [height] en el modelo.
List<String> _viewport({
  (num, num) centre = (50, 50),
  (num, num) size = (40, 40),
  (num, num) view = (500, 500),
  num height = 400,
  num twist = 0,
  int status = 0,
  List<String> frozen = const [],
}) => [
  '0|DVXVIEWPORT', '8|MARCO', '10|${centre.$1}', '20|${centre.$2}', '40|${size.$1}', '41|${size.$2}', //
  '12|${view.$1}',
  '22|${view.$2}',
  '45|$height',
  '17|0',
  '27|0',
  '37|0',
  '16|0',
  '26|0',
  '36|1',
  '51|$twist',
  '90|$status',
  for (final f in frozen) '3|$f',
];

final _built = Expando<LineSet>();

/// Los trazos solo se pueden montar una vez.
LineSet _lines(DxfData d) => _built[d] ??= d.build().$1;

/// Cajas de los trazos de una capa, en coordenadas del archivo.
(double, double, double, double)? _extent(DxfData d, String layer) {
  final lines = _lines(d);
  final (ox, oy) = lines.origin;
  var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
  for (final g in lines.groups.where((g) => g.name == layer)) {
    for (var k = g.firstVertex * 6; k < (g.firstVertex + g.vertexCount) * 6; k += 6) {
      x0 = math.min(x0, lines.vertices[k] + ox);
      y0 = math.min(y0, lines.vertices[k + 1] + oy);
      x1 = math.max(x1, lines.vertices[k] + ox);
      y1 = math.max(y1, lines.vertices[k + 1] + oy);
    }
  }
  return x0.isFinite ? (x0, y0, x1, y1) : null;
}

void _near((double, double, double, double)? got, (num, num, num, num) want) {
  expect(got, isNotNull);
  expect(got!.$1, closeTo(want.$1, 1e-3));
  expect(got.$2, closeTo(want.$2, 1e-3));
  expect(got.$3, closeTo(want.$3, 1e-3));
  expect(got.$4, closeTo(want.$4, 1e-3));
}

void main() {
  // Modelo: una línea larga que cruza el centro de la vista, un texto dentro y otro fuera.
  final file = [
    ..._line(0, 500, 1000, 500, 'A'),
    ..._line(500, 450, 500, 550, 'B'),
    '0|TEXT', '8|A', '10|510', '20|510', '40|10', '1|dentro', //
    '0|TEXT', '8|A', '10|5000', '20|5000', '40|10', '1|fuera',
    ..._sheet('Plano 1'),
    ..._line(0, 0, 200, 0, 'HOJA'),
    ..._viewport(),
    ..._sheet('Plano 2', unit: 0),
    ..._line(0, 0, 10, 0, 'HOJA'),
  ];

  test('el modelo y cada presentación se leen por separado', () {
    final model = _read(file);
    expect(model.sheets, ['Plano 1', 'Plano 2']);
    expect(model.sheet, -1);
    expect(model.hasModel, isTrue);
    _near(_extent(model, 'A'), (0, 500, 1000, 500));
    expect(_extent(model, 'HOJA'), isNull);

    final second = _read(file, sheet: 1);
    expect(second.sheet, 1);
    expect(second.paperUnit, 0);
    _near(_extent(second, 'HOJA'), (0, 0, 10, 0));
    expect(_extent(second, 'A'), isNull);
  });

  test('la ventana enseña el modelo a su escala y recortado', () {
    // 400 unidades del modelo en 40 de hoja: 1:10, centrada en (500, 500) → (50, 50).
    final d = _read(file, sheet: 0);
    expect(d.paperUnit, 1);
    _near(_extent(d, 'A'), (30, 50, 70, 50));
    _near(_extent(d, 'B'), (50, 45, 50, 55));
    _near(_extent(d, 'MARCO'), (30, 30, 70, 70));
    expect(d.texts.map((t) => t.text), ['dentro']);
    final t = d.texts.single;
    expect(t.height, closeTo(1, 1e-9));
    expect(t.clip, isNotNull);
    final lines = _lines(d);
    final c = d.texts.single.clip!;
    expect(c.$1 + lines.origin.$1, closeTo(30, 1e-6));
    expect(c.$4 + lines.origin.$2, closeTo(70, 1e-6));
  });

  test('dentro de la ventana se mide el modelo; fuera, la hoja', () {
    final d = _read(file, sheet: 0);
    final lines = _lines(d);
    final (ox, oy) = lines.origin;
    final g = d.geometry!;
    final inside = g.viewportOf([(40 - ox, 50 - oy), (60 - ox, 50 - oy)], 1e-6);
    expect(inside, greaterThanOrEqualTo(0));
    expect(g.viewports[inside].scale, closeTo(0.1, 1e-12));
    final (x, y) = g.viewports[inside].toModel((60, 50));
    expect(x, closeTo(600, 1e-9));
    expect(y, closeTo(500, 1e-9));
    expect(g.viewportOf([(10 - ox, 10 - oy)], 1e-6), -1);
    expect(g.viewportOf([(40 - ox, 50 - oy), (10 - ox, 10 - oy)], 1e-6), -1);
  });

  test('vista girada 90°', () {
    final d = _read([
      ..._line(500, 500, 600, 500, 'A'),
      ..._sheet('P'),
      ..._viewport(view: (-500, 500), twist: 90),
    ], sheet: 0);
    _near(_extent(d, 'A'), (50, 50, 50, 60));
    final (x, y) = d.geometry!.viewports.last.toModel((50, 60));
    expect(x, closeTo(600, 1e-9));
    expect(y, closeTo(500, 1e-9));
  });

  test('capas congeladas en la ventana, ventana apagada y recorte con forma', () {
    final frozen = _read([
      ..._line(0, 500, 1000, 500, 'A'),
      ..._line(500, 450, 500, 550, 'B'),
      ..._sheet('P'),
      ..._viewport(frozen: ['B']),
    ], sheet: 0);
    expect(_extent(frozen, 'B'), isNull);
    expect(_extent(frozen, 'A'), isNotNull);

    final off = _read([
      ..._line(0, 500, 1000, 500, 'A'),
      ..._sheet('P'),
      ..._line(0, 0, 9, 0, 'HOJA'),
      ..._viewport(status: 0x20000),
    ], sheet: 0);
    expect(_extent(off, 'A'), isNull);
    expect(off.viewsHidden, 0);

    final shaped = _read([..._line(0, 500, 1000, 500, 'A'), ..._sheet('P'), ..._viewport(status: 0x10000)], sheet: 0);
    expect(shaped.viewsUnclipped, 1);
    _near(_extent(shaped, 'A'), (30, 50, 70, 50));

    // Antes de 2000 no siempre vienen los datos de la vista: se dice, no se inventa.
    final bare = _read([
      ..._line(0, 500, 1000, 500, 'A'),
      ..._sheet('P'),
      ..._line(0, 0, 9, 0, 'HOJA'),
      ..._viewport(height: 0),
    ], sheet: 0);
    expect(_extent(bare, 'A'), isNull);
    expect(bare.viewsHidden, 1);
  });

  test('plano de Inventor: cada vista solo en su ventana, aunque sea invisible', () {
    // Dos vistas amontonadas en el modelo; cada una dice en qué ventana se ve (331).
    List<String> hidden(String id, num x) => [..._viewport(centre: (x, 50)), '5|$id', '60|1'];
    List<String> view(String block, String window) => ['0|INSERT', '8|0', '2|$block', '10|0', '20|0', '331|$window'];
    final inventor = [
      ...view('V1', 'A'),
      ...view('V2', 'B'),
      ..._sheet('Hoja'),
      ...hidden('A', 50),
      ...hidden('B', 150),
      ...hidden('C', 100), // invisible y sin vistas: no existe
      '0|ENDSEC', '0|SECTION', '2|BLOCKS', //
      '0|BLOCK', '2|V1', '10|0', '20|0', ..._line(400, 500, 600, 500, 'UNA'), '0|ENDBLK',
      '0|BLOCK', '2|V2', '10|0', '20|0', ..._line(400, 510, 600, 510, 'OTRA'), '0|ENDBLK',
    ];
    final d = _read(inventor);
    expect(d.sheet, 0);
    _near(_extent(d, 'UNA'), (40, 50, 60, 50));
    _near(_extent(d, 'OTRA'), (140, 51, 160, 51));
    expect(_extent(d, 'MARCO'), isNull);
    expect(d.geometry!.viewports, hasLength(2));

    final model = _read(inventor, sheet: -1);
    expect(_extent(model, 'UNA'), isNotNull);
    expect(_extent(model, 'OTRA'), isNotNull);
  });

  test('sin nada en el modelo se abre la primera presentación', () {
    final d = _read([..._sheet('Única'), ..._line(0, 0, 10, 0, 'HOJA')]);
    expect(d.sheet, 0);
    expect(d.hasModel, isFalse);
  });
}
