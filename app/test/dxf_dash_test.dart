import 'dart:convert';
import 'dart:typed_data';

import 'package:dovexa/io/dxf_loader.dart';
import 'package:dovexa/io/dxf_writer.dart';
import 'package:dovexa/model/document.dart';
import 'package:dovexa/model/lines.dart';
import 'package:flutter_test/flutter_test.dart';

/// Un DXF con el tipo DASHED (trazo 0,5, hueco 0,25) en la capa OCULTA y la capa TRAZOS continua.
Uint8List _dxf(List<String> entities, {List<String> blocks = const [], num scale = 1}) => Uint8List.fromList(
  utf8.encode(
    [
      '0|SECTION', '2|HEADER', r'9|$LTSCALE', '40|' '$scale', '0|ENDSEC', //
      '0|SECTION', '2|TABLES',
      '0|TABLE', '2|LTYPE',
      '0|LTYPE', '2|Dashed', '49|0.5', '49|-0.25', //
      '0|ENDTAB',
      '0|TABLE', '2|LAYER',
      '0|LAYER', '2|OCULTA', '62|1', '6|DASHED', //
      '0|LAYER', '2|TRAZOS', '62|2', '6|Continuous', //
      '0|ENDTAB', '0|ENDSEC',
      '0|SECTION', '2|BLOCKS', ...blocks, '0|ENDSEC',
      '0|SECTION', '2|ENTITIES', ...entities, '0|ENDSEC', '0|EOF',
    ].map((p) => '${p.split('|')[0]}\n${p.split('|')[1]}\n').join(),
  ),
);

List<String> _line(num x1, [String layer = 'OCULTA', List<String> extra = const []]) => [
  '0|LINE', '8|$layer', ...extra, '10|0', '20|0', '11|$x1', '21|0', //
];

LineSet _read(List<String> entities, {bool plan = true, List<String> blocks = const [], num scale = 1}) =>
    parseDxfBytes(_dxf(entities, blocks: blocks, scale: scale), 't.dxf', plan: plan).build().$1;

/// Los segmentos como (x0, y0, x1, y1) en coordenadas del archivo.
List<List<double>> _segments(LineSet l) => [
  for (var k = 0; k < l.vertices.length; k += 12)
    [
      l.vertices[k] + l.origin.$1, l.vertices[k + 1] + l.origin.$2, //
      l.vertices[k + 6] + l.origin.$1, l.vertices[k + 7] + l.origin.$2,
    ],
];

double _ink(LineSet l) => _segments(l).fold(0, (n, s) => n + (s[2] - s[0]).abs() + (s[3] - s[1]).abs());

void main() {
  test('el tipo de línea de la capa se ve a trazos, empezando y acabando con trazo', () {
    final lines = _read(_line(10));
    expect(lines.segmentCount, 13);
    expect(_ink(lines), closeTo(7, 1e-4));
    final s = _segments(lines);
    expect(s.first[0], closeTo(0, 1e-5));
    expect(s.first[2], closeTo(0.75, 1e-5));
    expect(s.last[2], closeTo(10, 1e-5));
    expect(_segments(lines.unbroken), [
      [0, 0, 10, 0],
    ]);
  });

  test('mandan el tipo del objeto y las dos escalas; si no cabe el patrón, continua', () {
    expect(_read(_line(10, 'OCULTA', ['6|Continuous'])).segmentCount, 1);
    expect(_read(_line(10, 'TRAZOS', ['6|DASHED'])).segmentCount, 13);
    expect(_read(_line(10), scale: 2).segmentCount, 7);
    expect(_read(_line(10, 'OCULTA', ['48|2'])).segmentCount, 7);
    expect(_read(_line(1)).segmentCount, 1);
    expect(_read(_line(10000)).segmentCount, 1); // miles de trozos que no se distinguirían
  });

  test('en una presentación los trazos se miden en el papel o en el modelo (PSLTSCALE)', () {
    int segments(int paperDashes) {
      // Ventana a escala 1:10 sobre una línea de 200 del modelo: 20 en la hoja.
      final d = parseDxfBytes(
        _dxf([
          '0|LINE', '8|OCULTA', '10|400', '20|500', '11|600', '21|500', //
          '0|DVXSHEET', '2|A', '70|1', '71|$paperDashes',
          '0|DVXVIEWPORT', '10|100', '20|100', '40|200', '41|200', '12|100', '22|100', '45|200', '36|1', // la hoja
          '0|DVXVIEWPORT', '8|TRAZOS', '10|50', '20|50', '40|40', '41|40', '12|500', '22|500', '45|400', '36|1', '90|0',
        ]),
        't.dxf',
        plan: true,
        sheet: 0,
      );
      return d.build().$1.groups.firstWhere((g) => g.name == 'OCULTA').vertexCount ~/ 2;
    }

    expect(segments(1), inInclusiveRange(26, 28));
    expect(segments(0), inInclusiveRange(265, 269));
  });

  test('un objeto oculto (código 60) no se dibuja, ni en un plano ni en un DXF corriente', () {
    final entities = [..._line(10), ..._line(10, 'TRAZOS', ['60|1'])];
    expect(_read(entities, plan: false).segmentCount, 1);
    expect(_read(entities).groups.map((g) => g.name), ['OCULTA']);
  });

  test('un tipo de línea con textos o símbolos se cuenta, porque no se dibujan', () {
    final text = latin1.decode(_dxf([..._line(10), ..._line(10, 'TRAZOS')]));
    final gas = text.replaceFirst('49\n-0.25\n', '49\n-0.25\n74\n2\n');
    expect(parseDxfBytes(latin1.encode(gas), 't.dxf', plan: true).lineTexts, 1);
    expect(parseDxfBytes(latin1.encode(text), 't.dxf', plan: true).lineTexts, 0);
  });

  test('«por bloque» toma el de la inserción, sin estirarlo con la escala del bloque', () {
    final blocks = ['0|BLOCK', '2|B', '10|0', '20|0', ..._line(5, '0', ['6|ByBlock']), '0|ENDBLK'];
    List<String> insert(String type) => ['0|INSERT', '8|TRAZOS', '6|$type', '2|B', '10|0', '20|0', '41|2', '42|2'];
    expect(_read(insert('DASHED'), blocks: blocks).segmentCount, 13);
    expect(_read(insert('ByLayer'), blocks: blocks).segmentCount, 1);
  });

  test('en una polilínea los trazos vuelven a empezar en cada vértice, salvo que diga lo contrario', () {
    List<String> poly(int flags) => [
      '0|LWPOLYLINE', '8|OCULTA', '90|3', '70|$flags', '10|0', '20|0', '10|10', '20|0', '10|10', '20|10', //
    ];
    expect(_read(poly(0)).segmentCount, 26);
    expect(_read(poly(128)).segmentCount, 28); // uno dobla la esquina
    expect(_read(poly(0)).unbroken.segmentCount, 2);
  });

  test('el DXF que se exporta lleva las líneas enteras', () {
    final data = parseDxfBytes(_dxf([..._line(10), ..._line(10, 'TRAZOS')]), 't.dwg', plan: true);
    final (lines, texts) = data.build();
    final doc = DrawingDocument('t.dwg', lines, texts, 4);
    final back = parseDxfBytes(writeDxf(doc), 't.dxf').build().$1;
    expect(back.segmentCount, 2);
    expect(_ink(back), closeTo(20, 1e-4));
  });

  test('un DXF corriente sigue continuo: cada trazo contaría como un corte', () {
    expect(_read(_line(10), plan: false).segmentCount, 1);
  });
}
