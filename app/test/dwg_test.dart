import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dovexa/io/dwg_loader.dart';
import 'package:dovexa/io/dxf_loader.dart';
import 'package:dovexa/io/loader.dart';
import 'package:dovexa/model/document.dart';
import 'package:dovexa/model/vector_info.dart';
import 'package:dovexa/model/mesh.dart' show Bounds;
import 'package:dovexa/model/plan_geometry.dart';
import 'package:dovexa/render/camera.dart';
import 'package:dovexa/ui/drawing_tools.dart';
import 'package:dovexa/ui/plan_tools.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' as vm;

/// Grupos escritos como «código|valor».
DxfData _dxf(List<String> groups, {bool plan = false}) => parseDxfBytes(
  Uint8List.fromList(utf8.encode([...groups, '0|EOF'].map((p) => '${p.split('|')[0]}\n${p.split('|')[1]}\n').join())),
  't.dxf',
  plan: plan,
);

/// Un plano con la capa A visible, B apagada y C congelada; la línea de cada una empieza en una x distinta.
List<String> _layered() {
  List<String> layer(String name, int color, int flags) => ['0|LAYER', '2|$name', '62|$color', '70|$flags'];
  List<String> line(String layer, int x) => ['0|LINE', '8|$layer', '10|$x', '20|0', '11|$x', '21|1'];
  return [
    '0|SECTION', '2|TABLES', '0|TABLE', '2|LAYER', //
    ...layer('A', 5, 0), ...layer('B', -1, 0), ...layer('C', 3, 1), '0|ENDTAB', '0|ENDSEC',
    '0|SECTION', '2|BLOCKS', '0|BLOCK', '2|M', '10|0', '20|0', ...line('A', 0), //
    '0|TEXT', '8|A', '10|0', '20|0', '40|1', '1|dentro', '0|ENDBLK', '0|ENDSEC',
    ..._entities([
      ...line('A', 1), ...line('B', 100), ...line('C', 3), //
      '0|INSERT', '8|B', '2|M', '10|4', '20|0',
      '0|INSERT', '8|C', '2|M', '10|5', '20|0',
    ]),
  ];
}

DrawingDocument _doc(DxfData d) {
  final (lines, texts) = d.build();
  return DrawingDocument('t.dwg', lines, texts, d.insUnits, d.truncated)
    ..layers = d.planLayers
    ..farObjects = d.farObjects
    ..geometry = d.geometry
    ..applyLayers();
}

/// Coordenada x de cada línea a la vista.
Set<int> _seen(DrawingDocument d) => {
  for (final g in d.lines.groups)
    if (g.visible)
      for (var i = g.firstVertex; i < g.firstVertex + g.vertexCount; i++)
        (d.lines.vertices[i * 6] + d.lines.origin.$1).round(),
};

List<String> _entities(List<String> e) => ['0|SECTION', '2|ENTITIES', ...e, '0|ENDSEC'];

void main() {
  test('un DWG dañado da un error claro y no cierra la app', () async {
    final dir = Directory.systemTemp.createTempSync('dwg_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    for (final (name, bytes) in [
      ('vacio.dwg', <int>[]),
      ('texto.dwg', utf8.encode('esto no es un plano')),
      ('roto.dwg', [...ascii.encode('AC1032'), for (var i = 0; i < 5000; i++) (i * 37) & 0xFF]),
      ('cortado.dwg', [...ascii.encode('AC1015'), ...List.filled(200, 0)]),
    ]) {
      final f = File('${dir.path}/$name')..writeAsBytesSync(bytes);
      // «No es un DWG» solo si hay contenido y su firma no es la de ninguna versión.
      final notDwg = name == 'texto.dwg';
      await expectLater(
        loadDwg(f.path),
        throwsA(isA<DwgError>().having((e) => e.message.contains('no es un DWG'), 'no es un DWG', notDwg)),
        reason: name,
      );
    }
  });

  test('se reconoce un DWG aunque tenga otra extensión', () async {
    final dir = Directory.systemTemp.createTempSync('dwg_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final f = File('${dir.path}/plano.dxf')..writeAsBytesSync([...ascii.encode('AC1032'), ...List.filled(64, 1)]);
    await expectLater(loadDocument(f.path), throwsA(isA<DwgError>()));
  });

  test('un arco con extrusión hacia -Z se dibuja reflejado', () {
    final d = _dxf(_entities(['0|ARC', '8|0', '10|10', '20|0', '40|2', '50|0', '51|90', '210|0', '220|0', '230|-1']));
    expect(d.min[0], closeTo(-12, 1e-4));
    expect(d.max[0], closeTo(-10, 1e-4));
    expect(d.max[1], closeTo(2, 1e-4));
  });

  test('una elipse con extrusión hacia -Z gira al revés sin moverse', () {
    final d = _dxf(_entities([
      '0|ELLIPSE', '8|0', '10|10', '20|0', '11|4', '21|0', '40|0.5', '41|0', '42|1.5707963267948966', //
      '210|0', '220|0', '230|-1',
    ]));
    expect(d.min[0], closeTo(10, 1e-4));
    expect(d.max[0], closeTo(14, 1e-4));
    expect(d.min[1], closeTo(-2, 1e-4));
    expect(d.max[1], closeTo(0, 1e-4));
  });

  test('el bloque de una cota se inserta en su punto 12', () {
    final d = _dxf([
      '0|SECTION', '2|BLOCKS', '0|BLOCK', '2|*D1', '10|0', '20|0', //
      '0|LINE', '8|0', '10|0', '20|0', '11|1', '21|0', '0|ENDBLK', '0|ENDSEC',
      ..._entities(['0|DIMENSION', '8|0', '2|*D1', '10|11', '20|5', '12|10', '22|5']),
    ]);
    expect(d.min[0] + d.origin.$1, closeTo(10, 1e-4));
    expect(d.min[1] + d.origin.$2, closeTo(5, 1e-4));
  });

  test('el color verdadero de la capa manda sobre su índice', () {
    final d = _dxf([
      '0|SECTION', '2|TABLES', '0|TABLE', '2|LAYER', '0|LAYER', '2|A', '62|1', '420|14712864', '70|0', '0|ENDTAB', '0|ENDSEC',
      ..._entities(['0|LINE', '8|A', '10|0', '20|0', '11|1', '21|1']),
    ]);
    final v = d.build().$1.vertices; // x y z r g b
    expect([for (var i = 3; i < 6; i++) (v[i] * 255).round()], [0xE0, 0x80, 0x20]);
  });

  test('un plano carga las capas ocultas y las enseña al encenderlas', () {
    final d = _doc(_dxf(_layered(), plan: true));
    expect([for (final l in d.layers) (l.name, l.off, l.frozen)], [('A', false, false), ('B', true, false), ('C', false, true)]);
    // Apagada oculta lo suyo: el bloque puesto en B (x = 4) se ve. Congelada oculta el bloque entero (x = 5).
    expect(_seen(d), {1, 4});
    // El encuadre es el de lo visible: la línea de la capa apagada (x = 100) queda fuera.
    expect(d.lines.bounds.max[0] + d.lines.origin.$1, lessThan(50));
    // Cada texto sigue a las líneas de su capa y de las capas que lo ocultan.
    final groups = {for (final g in d.lines.groups) (g.name, g.gate)};
    expect({for (final t in d.texts) (t.layer, t.gate)}, {('A', ''), ('A', 'C')});
    expect(groups, containsAll([('A', ''), ('A', 'C')]));
    for (final l in d.layers) {
      l.on = true;
    }
    d.applyLayers();
    expect(_seen(d), {1, 3, 4, 5, 100});
    expect(d.viewBounds.max[0] + d.lines.origin.$1, closeTo(100, 1e-3));
    d.layers.first.on = false;
    d.applyLayers();
    expect(_seen(d), {3, 100});
  });

  test('un plano conserva los colores del archivo y solo cambia el casi negro', () {
    List<int> color(int rgb) {
      final v = _dxf([
        '0|SECTION', '2|TABLES', '0|TABLE', '2|LAYER', '0|LAYER', '2|A', '62|1', '420|$rgb', '70|0', '0|ENDTAB', '0|ENDSEC',
        ..._entities(['0|LINE', '8|A', '10|0', '20|0', '11|1', '21|1']),
      ], plan: true).build().$1.vertices;
      return [for (var i = 3; i < 6; i++) (v[i] * 255).round()];
    }

    expect(color(0x0000FF), [0, 0, 255]);
    expect(color(0x101010), [255, 255, 255]);
  });

  test('un objeto suelto muy lejos no manda en el encuadre ni en las curvas', () {
    final groups = _entities([
      for (var i = 0; i < 100; i++) ...['0|LINE', '8|A', '10|$i', '20|0', '11|$i', '21|100'],
      '0|CIRCLE', '8|A', '10|50', '20|50', '40|20',
      '0|LINE', '8|A', '10|10000000', '20|0', '11|10000001', '21|0',
    ]);
    final plan = _dxf(groups, plan: true);
    expect(plan.farObjects, isTrue);
    final d = _doc(plan);
    expect(d.lines.bounds.size[0], closeTo(99, 0.5));
    expect(d.viewBounds.size[0], closeTo(99, 0.5));
    // El objeto lejano sigue en el plano y el círculo sale redondo.
    expect(d.lines.vertexCount ~/ 2, greaterThan(101 + 100));
    expect(_dxf(groups).farObjects, isFalse);
  });

  test('un marco grande alrededor del dibujo no se recorta', () {
    final plan = _dxf(
      _entities([
        for (var i = 0; i < 100; i++) ...['0|LINE', '8|A', '10|$i', '20|0', '11|$i', '21|100'],
        '0|LINE', '8|A', '10|-200', '20|0', '11|300', '21|0',
      ]),
      plan: true,
    );
    expect(plan.farObjects, isFalse);
    expect(_doc(plan).lines.bounds.size[0], closeTo(500, 0.5));
  });

  test('con objetos lejanos, un marco mucho mayor que la zona densa sigue dentro', () {
    final plan = _dxf(
      _entities([
        for (var i = 0; i < 100; i++) ...['0|LINE', '8|A', '10|$i', '20|0', '11|$i', '21|100'],
        // Un dibujo intermedio y, más allá del alcance de la zona densa, el borde del marco.
        '0|LINE', '8|A', '10|300', '20|0', '11|300', '21|100',
        '0|LINE', '8|A', '10|600', '20|0', '11|600', '21|100',
        '0|LINE', '8|A', '10|10000000', '20|0', '11|10000001', '21|0',
      ]),
      plan: true,
    );
    expect(plan.farObjects, isTrue);
    expect(_doc(plan).viewBounds.size[0], closeTo(600, 0.5));
  });

  test('con objetos lejanos, el encuadre no pierde las líneas del borde', () {
    // Coordenadas que en precisión simple quedan un pelo fuera de la caja exacta.
    final plan = _dxf(
      _entities([
        for (var i = 0; i < 100; i++) ...['0|LINE', '8|A', '10|$i.7', '20|0.7', '11|$i.7', '21|100.7'],
        '0|LINE', '8|A', '10|200.7', '20|0.7', '11|200.7', '21|100.7',
        '0|LINE', '8|A', '10|10000000', '20|0', '11|10000001', '21|0',
      ]),
      plan: true,
    );
    expect(plan.farObjects, isTrue);
    final b = _doc(plan).viewBounds;
    expect(b.size[0], closeTo(200, 0.5));
    expect(b.size[1], closeTo(100, 0.5));
  });

  test('en un DXF las capas ocultas siguen sin cargarse', () {
    final d = _doc(_dxf(_layered()));
    expect(d.isPlan, isFalse);
    expect(_seen(d), isNot(contains(100)));
    expect(_seen(d), isNot(contains(5)));
  });

  test('el mensaje para pedir lo que falta nombra archivos y objetos, sin las fuentes', () {
    final d = _doc(_dxf(_layered(), plan: true));
    d.info = VectorInfo('DWG')
      ..missingFiles['logo.png'] = 'image'
      ..fonts.add('romans.shx')
      ..count('Puntos', 2);
    final m = missingRequest(d);
    expect(m, contains('logo.png'));
    expect(m, contains('Puntos (2)'));
    expect(m, contains('ETRANSMIT'));
    expect(m, isNot(contains('romans')));
    expect(m, isNot(contains('PROXYGRAPHICS')));
  });

  test('«Ver» recorre los sitios en redondo y encuadra cada uno', () {
    final d = _doc(_dxf(_layered(), plan: true));
    final seen = <(double, double)>[];
    final c = PlanController(d, DrawingController(d))..frame = (b) => seen.add((b.center[0], b.center[1]));
    c.toggle();
    c.showSpots('Puntos', [(1, 2), (1.1, 2), (30, 40)]);
    expect(c.spots, [(1.0, 2.0), (30.0, 40.0)]);
    expect(c.measuring, isFalse);
    c.goSpot(c.spot + 1);
    c.goSpot(c.spot + 1);
    c.goSpot(c.spot - 1);
    expect(seen, [(1, 2), (30, 40), (1, 2), (30, 40)]);
    c.back();
    expect(c.spots, isEmpty);
  });

  test('con el plano girado un cuarto, «Ajustar» cuenta lo ancho como alto', () {
    final plan = Bounds([0, 0, 0], [100, 10, 0]);
    final cam = OrbitCamera()
      ..ortho = true
      ..aspect = 2
      ..yaw = -math.pi / 2;
    cam.fitPlane(plan);
    final flat = cam.distance;
    cam
      ..yaw = 0
      ..fitPlane(plan);
    // Antes 100 de ancho en 2 de proporción (alto 50); girado, 100 de alto.
    expect(cam.distance, closeTo(flat * 2, 1e-6));
  });

  test('el zoom y el giro con dos dedos no mueven lo que hay entre ellos', () {
    const w = 800.0, h = 500.0, x = 150.0, y = 400.0;
    final cam = OrbitCamera()
      ..ortho = true
      ..yaw = -math.pi / 2
      ..pitch = math.pi / 2 - 1e-4
      ..aspect = w / h
      ..zoomRange = (1e-4, 1e4)
      ..sceneRadius = 100
      ..distance = 200
      ..ndcShiftX = -0.1;
    // Punto del plano que hay en la pantalla en (x, y).
    (double, double) under() {
      final p = vm.Matrix4.inverted(cam.projection(w / h) * cam.viewMatrix())
          .perspectiveTransform(vm.Vector3(x / w * 2 - 1, 1 - y / h * 2, 0.5));
      return (p.x, p.y);
    }

    final before = under();
    cam.keepingStill(x, y, w, h, () {
      cam.setView(cam.yaw + 0.7, cam.pitch);
      cam.zoom(3);
    });
    expect(cam.distance, closeTo(200 / 3, 1e-9));
    expect(under().$1, closeTo(before.$1, 0.05));
    expect(under().$2, closeTo(before.$2, 0.05));
  });

  // Plano propio hecho con dwgadd (de LibreDWG) a partir de test/data/lector.add. dwgadd no admite
  // el asterisco de la capa *ADSK_CONSTRAINTS: allí es QADSK_… y se cambió después en el archivo.
  test('de un DWG se cuenta solo lo que se vería y la directriz lleva su flecha', () async {
    final data = await loadDwg('test/data/lector.dwg');
    // El punto de Defpoints, la cota de restricción y la semirrecta de un bloque sin usar no son faltas.
    expect(data.info!.counts, {'líneas infinitas': 1, 'cotas': 1});
    expect(data.info!.saved, DateTime(2000, 1, 1 + 2461373 - 2451545));
    final types = [for (final o in data.geometry!.objects) o.type];
    expect(types.where((t) => t == 'SOLID'), hasLength(1));
    expect(types, containsAll(['LINE', 'LWPOLYLINE', 'CIRCLE', 'MTEXT']));
  });

  // test/data/muros.dwg sale de test/data/muros.c.
  test('una línea múltiple se dibuja con sus caras, su hueco, remates e inglete', () async {
    final data = await loadDwg('test/data/muros.dwg');
    expect(data.info!.counts, isEmpty);
    final g = data.geometry!;
    expect([for (final o in g.objects) o.type], List.filled(8, 'LINE'));
    var length = 0.0;
    for (var i = 0; i < g.length; i++) {
      length += distance((g.p[i * 5], g.p[i * 5 + 1]), (g.p[i * 5 + 2], g.p[i * 5 + 3]));
    }
    // Cara de fuera partida por el hueco (30 + 45 + 95), cara de dentro (105 + 105), remates e inglete.
    expect(length, closeTo(30 + 45 + 95 + 105 + 105 + 10 + 10 + 10 * math.sqrt2, 1e-6));
  });

  // test/data/orden.dwg sale de test/data/orden.c: la línea de x = 1 se mandó al frente.
  test('un DWG se dibuja en el orden que le dio su autor', () async {
    final (lines, _) = (await loadDwg('test/data/orden.dwg')).build();
    expect([for (var i = 0; i < lines.vertexCount; i += 2) (lines.vertices[i * 6] + lines.origin.$1).round()], [2, 3, 1]);
  });

  test('un círculo pequeño frente al plano se ve redondo al acercarse', () {
    final d = _dxf(_entities([
      for (var i = 0; i < 100; i++) ...['0|LINE', '8|0', '10|0', '20|${i * 100}', '11|100000', '21|${i * 100}'],
      '0|CIRCLE', '8|0', '10|5000', '20|5000', '40|1',
    ]));
    final (lines, _) = d.build();
    expect(lines.vertexCount ~/ 2, 100 + 24);
  });
}
