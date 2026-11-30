import 'dart:io';
import 'dart:typed_data';

import 'package:dovexa/io/cad_loader.dart';
import 'package:dovexa/io/gcode_loader.dart';
import 'package:dovexa/model/print_summary.dart';
import 'package:dovexa/model/stock_sim.dart';
import 'package:flutter_test/flutter_test.dart';

// Estos dos ejemplos no se publican: en un clon limpio su prueba se salta.
String? falta(String ruta) => File(ruta).existsSync() ? null : 'falta $ruta';

void main() {
  test('G0 de CNC: se cronometra con la velocidad supuesta, no con el avance', () {
    const nc = 'G21 G90\nG0 Z5\nG1 X10 Y0 F100\nG0 X1000\nG0 X0\n';
    final t = parseGcode(Uint8List.fromList(nc.codeUnits), 'a.nc').build();
    final s = t.stats;
    final secs = s.travelSeconds + s.featureSeconds.fold(0.0, (a, b) => a + b);
    final corte = s.cnc!.cutMm * 60 / 100;
    expect(secs, closeTo(corte + s.cnc!.rapidMm * 60 / kAssumedRapidMmMin, 0.1));
  });

  test('Tamaño CNC: lo que se corta, sin el origen supuesto ni los rápidos', () {
    final bytes = File('../testdata/gcode/fresado_ejemplo.nc').readAsBytesSync();
    final t = parseGcode(bytes, 'fresado_ejemplo.nc').build();
    final b = t.paths.bounds;
    expect(b.max[0] - b.min[0], closeTo(80, 0.01));
    expect(b.max[1] - b.min[1], closeTo(60, 0.01));
    expect(cutTop(t) - b.min[2], closeTo(6, 0.01));
  });

  test('Impresora: lo anterior a la primera E es viaje', () {
    final bytes = File('../testdata/demo/impresion.gcode').readAsBytesSync();
    final b = parseGcode(bytes, 'impresion.gcode').build().paths.bounds;
    expect(b.max[0] - b.min[0], closeTo(39.8, 0.1));
    expect(b.max[1] - b.min[1], closeTo(39.8, 0.1));
    expect(b.max[2] - b.min[2], closeTo(12.0, 0.25));
  }, skip: falta('../testdata/demo/impresion.gcode'));

  test('STEP: la caja de una pieza redonda es la exacta', () {
    final eje = parseCad('../testdata/step/reductor.step')
        .meshes
        .map((m) => [for (var k = 0; k < 3; k++) m.max[k] - m.min[k]]..sort())
        .where((d) => (d[2] - 150).abs() < 0.01);
    expect(eje, isNotEmpty);
    expect(eje.first[0], closeTo(20, 0.002));
    expect(eje.first[1], closeTo(20, 0.002));
  }, skip: falta('../testdata/step/reductor.step'));

  test('CNC: avisa de arcos imposibles y códigos G desconocidos', () {
    const nc = 'G21 G90\nG0 X20 Y0\nG2 X40 Y0 R2 F100\nG3 X40 Y20 I3 J3\nG999 X50\n';
    final c = parseGcode(Uint8List.fromList(nc.codeUnits), 'a.nc').build().stats.cnc!;
    expect((c.badArcs, c.badArcLine), (2, 3));
    expect(c.unknownG, [999]);
    expect(c.unknownGLine, 5);
  });

  test('CNC: ni los ejemplos ni un arco redondeado dan falsas alarmas', () {
    const nc = 'G21 G90\nG0 X0 Y0\nG2 X20 Y0 R9.999 F100\nG3 X0 Y0 I-10.002 J0\nG2 X10 Y10 R10\n';
    for (final b in [
      Uint8List.fromList(nc.codeUnits),
      for (final f in Directory('../testdata/gcode').listSync().whereType<File>()) f.readAsBytesSync(),
    ]) {
      final c = parseGcode(b, 'a.nc').build().stats.cnc;
      expect(c?.badArcs ?? 0, 0);
      expect(c?.unknownG ?? const [], isEmpty);
    }
  });

  test('CNC: la tabla de herramientas de la cabecera da el diámetro; sin ella, supuesto', () {
    StockSim sim(String nc) => StockSim(parseGcode(Uint8List.fromList(nc.codeUnits), 'a.nc').build());
    const body = 'G21 G90\nT1 M6\nM3 S1000\nG0 X0 Y0 Z5\nG1 Z-1 F100\nG1 X20\n';
    final a = sim('(T1 D=3. CR=0. - flat end mill)\n$body');
    expect(a.diameterOf(1), 3.0);
    expect(a.assumed, isEmpty);
    final b = sim(body);
    expect(b.diameterOf(1), 6.0);
    expect(b.assumed, {1});
  });
}
