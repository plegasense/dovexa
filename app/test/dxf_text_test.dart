import 'dart:convert';
import 'dart:typed_data';

import 'package:dovexa/io/dxf_loader.dart';
import 'package:dovexa/io/dxf_text.dart';
import 'package:dovexa/io/dxf_writer.dart';
import 'package:dovexa/model/document.dart';
import 'package:dovexa/model/drawing_stats.dart';
import 'package:dovexa/model/lines.dart';
import 'package:dovexa/model/shapes.dart';
import 'package:flutter_test/flutter_test.dart';

/// Grupos escritos como «código|valor».
String _g(List<String> pairs) => pairs.map((p) {
  final i = p.indexOf('|');
  return '${p.substring(0, i)}\n${p.substring(i + 1)}\n';
}).join();

String _dxf(List<String> entities, {List<String> blocks = const [], String version = 'AC1015'}) => _g([
  '0|SECTION', '2|HEADER', r'9|$ACADVER', '1|' + version, '0|ENDSEC',
  '0|SECTION', '2|TABLES', '0|TABLE', '2|LAYER',
  '0|LAYER', '2|NOTAS', '62|1', '70|0',
  '0|LAYER', '2|APAGADA', '62|-3', '70|0',
  '0|ENDTAB', '0|ENDSEC',
  '0|SECTION', '2|BLOCKS', ...blocks, '0|ENDSEC',
  '0|SECTION', '2|ENTITIES',
  '0|LINE', '8|CORTE', '10|0', '20|0', '11|100', '21|0',
  ...entities,
  '0|ENDSEC', '0|EOF',
]);

(DrawingDocument, List<DrawingText>) _load(String dxf, {List<int>? bytes}) {
  final data = parseDxfBytes(Uint8List.fromList(bytes ?? utf8.encode(dxf)), 't.dxf');
  final (lines, texts) = data.build();
  return (DrawingDocument('t.dxf', lines, texts, data.insUnits), texts);
}

List<String> _text(String s, {List<String> more = const [], String type = 'TEXT', String layer = 'NOTAS'}) =>
    ['0|$type', '8|$layer', '10|10', '20|20', '40|5', '1|$s', ...more];

void main() {
  test('el chino mide lo que dice su altura y el párrafo toma la anchura de letra', () {
    DrawingText t(String s) => DrawingText(0, 0, 10, 0, s, capHeight: true);
    expect(t('房间').approxWidth, closeTo(2 * 10 / 0.92, 1e-9));
    expect(t('H').emHeight, closeTo(10 / 0.72, 1e-9));
    double width(String raw) => parseDxfBytes(
      Uint8List.fromList(utf8.encode(_dxf(['0|MTEXT', '8|NOTAS', '10|0', '20|0', '40|1', '1|' + raw]))),
      't.dxf',
    ).build().$2.single.widthFactor;
    expect(width(r'{\Fsimplex.shx;\W0.5;ab}'), 0.5);
    expect(width(r'ab \W0.5;cd'), 1);
  });

  test('un párrafo se reparte en renglones, con los de la caja', () {
    final one = DrawingText(0, 0, 10, 0, 'abcd').approxWidth;
    final t = DrawingText(0, 0, 10, 0, 'abcd\nabcdabcdab\n', wrapWidth: one);
    expect(t.lineWidths, [one, one, one, closeTo(one / 2, 1e-9), 0]);
  });

  test('la anchura y la letra del estilo ajustan el texto, y así se exporta', () {
    final (doc, texts) = _load(_g([
      '0|SECTION', '2|TABLES', '0|TABLE', '2|STYLE',
      '0|STYLE', '2|Notas', r'3|C:\cad\ROMANS.shx', '41|1.5',
      '0|ENDTAB', '0|ENDSEC',
      '0|SECTION', '2|ENTITIES',
      '0|MTEXT', '7|NOTAS', '10|0', '20|0', '40|1', '1|parrafo',
      '0|MTEXT', '7|notas', '10|0', '20|5', '40|1', r'1|\W0.5;fijado',
      '0|TEXT', '7|Notas', '10|0', '20|9', '40|1', '41|0.8', '1|linea',
      '0|TEXT', '7|Notas', '10|0', '20|12', '40|1', '1|房间',
      '0|ENDSEC', '0|EOF',
    ]));
    expect(texts.map((t) => t.widthFactor), [
      for (final v in [1.5 * 1.14, 0.5 * 1.14, 0.8 * 1.14, 1.0]) closeTo(v, 1e-9),
    ]);
    final again = _load('', bytes: writeDxf(doc)).$2;
    expect(again.map((t) => t.widthFactor), [for (final t in texts) closeTo(t.widthFactor, 1e-4)]);
    expect(again.first.text, 'parrafo');
  });

  test('las fuentes SHX se dibujan con su letra libre, si cubre el texto entero', () {
    final fonts = ['romans.shx', 'txt', 'isocp.shx', 'cs_gost2304.shx', 'simplex.shx', 'arial.ttf'];
    List<String> note(int style, String text) => ['0|TEXT', '7|E$style', '10|0', '20|0', '40|1', '1|$text'];
    final (_, texts) = _load(_g([
      '0|SECTION', '2|TABLES', '0|TABLE', '2|STYLE',
      for (var i = 0; i < fonts.length; i++) ...['0|STYLE', '2|E$i', '3|${fonts[i]}'],
      '0|ENDTAB', '0|ENDSEC',
      '0|SECTION', '2|ENTITIES',
      for (var i = 0; i < fonts.length; i++) ...note(i, 'Ø12 ±0,1 Año'),
      ...note(0, 'Чертёж'), ...note(2, 'Чертёж'), ...note(2, '房间'),
      '0|ENDSEC', '0|EOF',
    ]));
    const s = 'dovexa_simplex', o = 'dovexa_osifont';
    expect(texts.map((t) => t.face?.family), [s, s, o, o, null, null, null, o, null]);
    // Ancho final: el medido en planos para la letra libre, no el de la letra del sistema.
    expect(texts.take(4).map((t) => t.paintStretch), [
      for (final v in [0.95, 0.94, 0.90, 1.02]) closeTo(v, 1e-9),
    ]);
    expect(texts[2].paintEm, closeTo(2048 / 1515, 1e-9));
    expect(texts[5].paintEm, texts[5].emHeight);
  });

  test('símbolos de TEXT', () {
    expect(dxfPlainText('45%%d %%p0.1 %%c20 100%%% %%uSUB%%u %%065'), '45° ±0.1 Ø20 100% SUB A');
    expect(dxfPlainText(r'Dise\U+00F1o'), 'Diseño');
  });

  test('códigos de MTEXT', () {
    expect(mtextPlain(r'{\fArial|b0|i0;Planta}\Pbaja %%c20'), 'Planta\nbaja Ø20');
    expect(mtextPlain(r'\A1;\H0.7x;\C1;R5\~mm'), 'R5 mm');
    expect(mtextPlain(r'1\S1/2; y 25\S+0.1^ -0.2;'), '1 1/2 y 25 +0.1/-0.2');
    expect(mtextPlain(r'm\S2^ ;'), 'm2');
    expect(mtextPlain(r'\pxqc;\LA\l \{x\} a\\b ^ 2^Ic'), r'A {x} a\b ^2 c');
  });

  test('las sangrías de un párrafo mueven el texto, como al centrar en un cajetín', () {
    DrawingText load(String raw, [List<String> more = const [], int at = 4]) => _load(_dxf([
      '0|MTEXT', '8|NOTAS', '10|10', '20|20', '40|2', '41|15', '71|$at', r'1|' + raw, ...more,
    ])).$2.single;
    final one = load(r'\pi3.5;{\Q15;ab}');
    expect((one.x, one.y, one.wrapWidth, one.text), (13.5, 20.0, 11.5, 'ab'));
    final turned = load(r'\pi3.5;ab', ['11|0', '21|1']);
    expect([turned.x, turned.y], [closeTo(10, 1e-9), closeTo(23.5, 1e-9)]);
    // Con «x» van en veces la altura de letra; la segunda línea hereda lo anterior.
    final two = load(r'\pxi-1,l3;ab\Pcd\P\pi0,l5.36;ef');
    expect((two.x, two.text), (14.0, 'ab\ncd\n\u00A0\u00A0ef'));
    final centred = load(r'\pi3;ab', [], 5);
    expect((centred.x, centred.text), (10.0, 'ab'));
    // Sangrías disparatadas o saltos sin sangría propia no rompen la lectura.
    expect(load(r'\pi1e999;ab\U+000Acd').text, 'ab\ncd');
    expect(load(r'ab\U+000A\pi1;cd').x, 11.0);
  });

  test('MTEXT largo: se unen los trozos 3 y 1, con anclaje y ancho', () {
    final (_, texts) = _load(_dxf([
      '0|MTEXT', '8|NOTAS', '10|10', '20|20', '40|5', '41|60', '71|5',
      r'3|TROZO-UNO ', r'1|{\fArial|b0;dos}\Ptres',
    ]));
    final t = texts.single;
    expect(t.text, 'TROZO-UNO dos\ntres');
    expect((t.alignX, t.alignY, t.wrapWidth, t.multiline), (1, TextAnchor.middle, 60.0, true));
  });

  test('TEXT alineado usa el segundo punto', () {
    final (_, texts) = _load(_dxf(_text('C', more: ['72|1', '73|3', '11|50', '21|40'])));
    final t = texts.single;
    expect((t.x, t.y, t.alignX, t.alignY), (50.0, 40.0, 1, TextAnchor.top));
  });

  test('atributos: se leen los visibles, no los ocultos ni la definición del bloque', () {
    final (_, texts) = _load(_dxf(
      [
        '0|INSERT', '8|CAJ', '2|CAJETIN', '66|1', '10|0', '20|0',
        '0|ATTRIB', '8|CAJ', '10|1', '20|1', '40|2', '1|PIEZA-7', '2|NUM', '70|0',
        '0|ATTRIB', '8|CAJ', '10|1', '20|4', '40|2', '1|SECRETO', '2|X', '70|1',
        '0|SEQEND',
      ],
      blocks: [
        '0|BLOCK', '2|CAJETIN', '10|0', '20|0',
        '0|ATTDEF', '8|CAJ', '10|1', '20|1', '40|2', '1|defecto', '2|NUM', '70|0',
        '0|ATTDEF', '8|CAJ', '10|1', '20|7', '40|2', '1|FIJO', '2|F', '70|2',
        '0|ENDBLK',
      ],
    ));
    expect(texts.map((t) => t.text).toSet(), {'PIEZA-7', 'FIJO'});
  });

  test('un atributo en la capa 0 va con la capa de su INSERT', () {
    List<String> ref(String layer, String value) => [
      '0|INSERT', '8|$layer', '2|B', '66|1', '10|0', '20|0',
      '0|ATTRIB', '8|0', '10|1', '20|1', '40|2', '1|$value', '2|N', '70|0',
      '0|SEQEND',
    ];
    final (_, texts) = _load(_dxf(
      [...ref('APAGADA', 'oculto'), ...ref('MARCAS', 'visto')],
      blocks: ['0|BLOCK', '2|B', '10|0', '20|0', '0|ENDBLK'],
    ));
    expect(texts.map((t) => (t.text, t.layer)), [('visto', 'MARCAS')]);
  });

  test('un bloque girado y escalado gira y escala sus textos', () {
    final (_, texts) = _load(_dxf(
      ['0|INSERT', '8|0', '2|B', '10|0', '20|0', '41|2', '42|2', '50|90'],
      blocks: ['0|BLOCK', '2|B', '10|0', '20|0', ..._text('hola'), '0|ENDBLK'],
    ));
    final t = texts.single;
    expect(t.rotation, closeTo(90, 1e-6));
    expect(t.height, closeTo(10, 1e-6));
    expect(t.widthFactor, closeTo(1, 1e-6));
  });

  test('un bloque en espejo deja el texto legible y cambia el anclaje', () {
    final (_, texts) = _load(_dxf(
      ['0|INSERT', '8|0', '2|B', '10|0', '20|0', '41|-1', '42|1'],
      blocks: ['0|BLOCK', '2|B', '10|0', '20|0', ..._text('hola'), '0|ENDBLK'],
    ));
    final t = texts.single;
    expect((t.rotation.abs() < 1e-6, t.alignX, t.x), (true, 2, -10.0));
  });

  test('una capa solo con textos aparece, con su color, y no entra en el corte', () {
    final (doc, texts) = _load(_dxf(_text('nota')));
    expect(doc.lines.groups.map((g) => (g.name, g.vertexCount)), [('CORTE', 2), ('NOTAS', 0)]);
    expect(texts.single.layer, 'NOTAS');
    expect(texts.single.color! >> 16, 255); // ACI 1: rojo (aclarado)
    expect(analyzeDrawing(buildShapes(doc.lines), doc.lines).layers.keys, ['CORTE']);
  });

  test('un DXF de solo textos se abre', () {
    final data = parseDxfBytes(
      Uint8List.fromList(utf8.encode(_g(['0|SECTION', '2|ENTITIES', ..._text('solo'), '0|ENDSEC', '0|EOF']))),
      's.dxf',
    );
    expect(data.layers.single.$1, 'NOTAS');
  });

  test('acentos: AutoCAD 2000 en ANSI y en UTF-8', () {
    for (final bytes in [latin1.encode(_dxf(_text('Sección'))), utf8.encode(_dxf(_text('Sección')))]) {
      expect(_load('', bytes: bytes).$2.single.text, 'Sección');
    }
  });

  test('exportar y reabrir conserva capa, anclaje, párrafo y símbolos', () {
    final (doc, _) = _load(_dxf([
      '0|MTEXT', '8|NOTAS', '10|10', '20|20', '40|5', '41|60', '71|5', r'1|Año {x}\Pa\\b ^ 2 ' + 'z' * 300,
      ..._text('Ø20 ±1', more: ['72|2', '73|2', '11|50', '21|40', '41|0.8', '50|30'], layer: 'COTAS'),
    ]));
    final (again, texts) = _load('', bytes: writeDxf(doc));
    expect(again.lines.groups.map((g) => g.name), ['CORTE', 'COTAS', 'NOTAS']);
    for (final (a, b) in [for (var i = 0; i < 2; i++) (doc.texts[i], texts[i])]) {
      expect((b.text, b.layer, b.color, b.alignX, b.alignY, b.multiline), (a.text, a.layer, a.color, a.alignX, a.alignY, a.multiline));
      expect([b.x, b.y, b.height, b.rotation, b.wrapWidth, b.widthFactor], [
        for (final v in [a.x, a.y, a.height, a.rotation, a.wrapWidth, a.widthFactor]) closeTo(v, 1e-4),
      ]);
    }
  });

  test('exportar solo unas capas deja fuera los textos de las demás', () {
    final (doc, _) = _load(_dxf(_text('nota')));
    expect(_load('', bytes: writeDxf(doc, layers: {'CORTE'})).$2, isEmpty);
    doc.lines.groups.last.visible = false;
    expect(_load('', bytes: writeDxf(doc)).$2, isEmpty);
  });
}
