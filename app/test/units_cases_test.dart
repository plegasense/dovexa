import 'dart:convert';
import 'dart:typed_data';

import 'package:dovexa/io/dxf_loader.dart';
import 'package:dovexa/io/dxf_writer.dart';
import 'package:dovexa/io/gcode_loader.dart';
import 'package:dovexa/io/las_loader.dart';
import 'package:dovexa/io/svg_loader.dart';
import 'package:dovexa/l10n/l10n.dart';
import 'package:dovexa/model/cloud_info.dart';
import 'package:dovexa/model/document.dart';
import 'package:dovexa/model/lines.dart';
import 'package:dovexa/model/stock_sim.dart';
import 'package:dovexa/model/unit_system.dart';
import 'package:dovexa/model/units.dart';
import 'package:dovexa/ui/drawing_tools.dart';
import 'package:flutter_test/flutter_test.dart';

/// Una línea de 100 unidades con el `$INSUNITS` pedido.
DrawingDocument drawing(int insUnits, {bool plan = false}) {
  final (l, t) = parseDxfBytes(
    Uint8List.fromList(utf8.encode('0\nSECTION\n2\nENTITIES\n0\nLINE\n8\n0\n10\n0\n20\n0\n11\n100\n21\n0\n0\nENDSEC\n0\nEOF\n')),
    't.dxf',
  ).build();
  final d = DrawingDocument('t', l, t, insUnits);
  if (plan) d.layers = [DrawingLayer('0')];
  return d;
}

String exportedUnits(Uint8List dxf) {
  final lines = const LineSplitter().convert(utf8.decode(dxf));
  return lines[lines.indexOf(r'$INSUNITS') + 2].trim();
}

CloudInfo crs({String? wkt, int? epsg}) {
  final h = LasHeader();
  if (wkt != null) h.vlrs.add(LasVlr('LASF_Projection', 2112, Uint8List.fromList(utf8.encode(wkt))));
  if (epsg != null) {
    final d = Uint16List.fromList([1, 1, 0, 1, 3072, 0, 1, epsg]);
    h.vlrs.add(LasVlr('LASF_Projection', 34735, d.buffer.asUint8List()));
  }
  final info = CloudInfo('LAS');
  readCrs(h, info);
  return info;
}

void main() {
  tearDown(() {
    Units.system = UnitSystem.auto;
    L.countryCode = null;
  });

  test('fresa: el diámetro de un programa en pulgadas se pasa a mm', () {
    expect(toolDiameterFromComment('D=0.25 FLAT END MILL', inches: true), closeTo(6.35, 1e-9));
    expect(toolDiameterFromComment('FLAT D.25', inches: true), closeTo(6.35, 1e-9));
    expect(toolDiameterFromComment('ENDMILL D1/4', inches: true), closeTo(6.35, 1e-9));
    expect(toolDiameterFromComment('DIA 0.5"'), closeTo(12.7, 1e-9));
    expect(toolDiameterFromComment('D6mm', inches: true), 6);
    expect(toolDiameterFromComment('D12'), 12);
    final s = StockSim(parseGcode(Uint8List.fromList(utf8.encode('G20 G90\nT1 M6 (D=0.25)\nG0 X0 Y0 Z1\nG1 Z-0.1 F10\nG1 X1\n')), 't.nc').build());
    expect(s.diameter[1], closeTo(6.35, 1e-9));
  });

  test('G-code: un F suelto fija el avance; el de una pausa G4 no', () {
    List<double> feeds(String program) {
      final t = parseGcode(Uint8List.fromList(utf8.encode(program)), 't.nc').build();
      return t.feed.sublist(0, t.paths.segmentCount).toList();
    }

    expect(feeds('G21 G90\nF300\nG1 X10\n').last, 300);
    expect(feeds('G21 G90\nG1 X1 F300\nM3 S1000 F500\nX10\n').last, 500);
    expect(feeds('G21 G90\nG1 X1 F300\nG4 F2\nG1 X10\n').last, 300);
    expect(feeds('G20 G90\nF10\nG1 X1\n').last, closeTo(254, 1e-3));
  });

  test('LAS: en un sistema compuesto manda la unidad horizontal', () {
    const h = 'PROJCS["NAD83 / X (ftUS)",GEOGCS["NAD83",UNIT["degree",0.0174532925199433]],UNIT["US survey foot",0.3048006096012192]]';
    const v = 'VERT_CS["NAVD88",UNIT["metre",1]]';
    expect(crs(wkt: 'COMPD_CS["x",$h,$v]').mmPerUnit, closeTo(304.8006096, 1e-6));
    expect(crs(wkt: 'COMPD_CS["x",GEOGCS["NAD83",UNIT["degree",0.0174532925199433]],$v]').geographic, isTrue);
    expect(crs(wkt: h).mmPerUnit, closeTo(304.8006096, 1e-6));
  });

  test('LAS: la unidad sale del EPSG cuando está en pies', () {
    expect(crs(epsg: 2227).unit, 'ft EE. UU.');
    expect(crs(epsg: 2222).mmPerUnit, 304.8);
    expect(crs(epsg: 7127).mmPerUnit, 304.8);
    expect(crs(epsg: 25830).mmPerUnit, 1000);
    expect(crs(epsg: 2154).unit, 'm');
  });

  test('plano sin unidad en imperial: los números no se convierten', () {
    Units.system = UnitSystem.imperial;
    final c = DrawingController(drawing(0, plan: true));
    expect(c.displayUnit, LengthUnit.mm);
    c.setUnit(LengthUnit.mm);
    expect(c.displayUnit, LengthUnit.inch);
  });

  test('unidades poco corrientes del archivo', () {
    final c = DrawingController(drawing(10));
    expect(c.unit.mmPerUnit, 914.4);
    expect(c.unitDeclared, isTrue);
    for (var code = 1; code <= 24; code++) {
      expect(DrawingController(drawing(code)).unitDeclared, isTrue, reason: '$code');
    }
    Units.system = UnitSystem.metric;
    expect(c.displayUnit, LengthUnit.mm);
    Units.system = UnitSystem.imperial;
    expect(DrawingController(drawing(7)).displayUnit, LengthUnit.inch);
    expect(c.displayUnit, LengthUnit.yard);
  });

  test('al exportar a DXF se escribe la unidad elegida', () {
    final c = DrawingController(drawing(0));
    expect(c.chosenInsUnits, isNull);
    c.setUnit(LengthUnit.inch);
    expect(exportedUnits(writeDxf(c.doc, insUnits: c.chosenInsUnits)), '1');
    c.setUnit(LengthUnit.mm);
    expect(exportedUnits(writeDxf(c.doc, insUnits: c.chosenInsUnits)), '4');
    final same = DrawingController(drawing(5));
    same.setUnit(LengthUnit.cm);
    expect(same.chosenInsUnits, isNull);
    expect(exportedUnits(writeDxf(same.doc, insUnits: same.chosenInsUnits)), '5');
  });

  test('un SVG en píxeles o puntos se exporta a DXF en mm', () {
    final (l, t) = parseDxfBytes(
      Uint8List.fromList(utf8.encode('0\nSECTION\n2\nENTITIES\n0\nCIRCLE\n8\n0\n10\n96\n20\n0\n40\n96\n0\nENDSEC\n0\nEOF\n')),
      't.dxf',
    ).build();
    final c = DrawingController(DrawingDocument('t', l, t, kInsUnitsPx96));
    double radius(Uint8List dxf) {
      final lines = const LineSplitter().convert(utf8.decode(dxf));
      final circle = lines.indexOf('CIRCLE');
      return double.parse(lines[lines.indexOf(' 40', circle) + 1]);
    }

    final px = writeDxf(c.doc, insUnits: c.chosenInsUnits);
    expect(exportedUnits(px), '4');
    expect(radius(px), closeTo(25.4, 1e-3));
    c.setUnit(LengthUnit.pt72);
    final pt = writeDxf(c.doc, insUnits: c.chosenInsUnits);
    expect(exportedUnits(pt), '4');
    expect(radius(pt), closeTo(25.4 * 96 / 72, 1e-3));
  });

  test('un número que redondea a cero no lleva signo', () {
    expect(LengthUnit.mm.length(-0.000001, digits: 2), startsWith('0'));
    expect(Units.fmt(-0.001, d: 2), isNot(startsWith('-')));
    expect(Units.plainNum(-0.01), isNot(startsWith('-')));
    expect(Units.fmt(-0.05, d: 2), startsWith('-'));
    expect(Units.plainNum(-10), startsWith('-'));
  });

  test('in/s y mg salen en cirílico en ruso', () {
    final lang = L.lang;
    addTearDown(() => L.lang = lang);
    L.lang = 'ru';
    Units.system = UnitSystem.imperial;
    expect(Units.feedSec(60), endsWith(' дюйм/с'));
    Units.system = UnitSystem.metric;
    expect(Units.mass(0.5), endsWith(' мг'));
  });
}

