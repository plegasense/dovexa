import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../model/document.dart';
import '../model/lines.dart';
import '../model/shapes.dart';
import 'svg_loader.dart' show kInsUnitsPt72, kInsUnitsPx96;

/// Escribe un dibujo como DXF ASCII (AutoCAD 2007, que ya admite UTF-8 y color verdadero): líneas, círculos, arcos, polilíneas y textos,
/// con una capa por capa del dibujo y su color. [layers] limita las capas que se exportan e [insUnits]
/// sustituye la unidad del modelo cuando se ha elegido otra a mano.
Uint8List writeDxf(DrawingDocument doc, {Set<String>? layers, List<Shape>? shapes, int? insUnits}) {
  final out = StringBuffer();
  var handle = 0x30;
  String h() => (handle++).toRadixString(16).toUpperCase();
  void g(int code, Object v) => out
    ..writeln(code.toString().padLeft(3))
    ..writeln(v);
  String num(double v) => v.isFinite ? v.toStringAsFixed(6) : '0';
  // Una presentación está en unidades del papel.
  var ins = doc.sheet < 0 ? insUnits ?? doc.insUnits : switch (doc.paperUnit) { 0 => 1, 1 => 4, _ => 0 };
  // Los píxeles y puntos de un SVG no tienen código DXF: las longitudes se escriben en mm.
  final k = switch (ins) { kInsUnitsPx96 => 25.4 / 96, kInsUnitsPt72 => 25.4 / 72, _ => 1.0 };
  if (k != 1) ins = 4;
  // Un punto, devuelto a las coordenadas del archivo.
  final (ox, oy) = doc.lines.origin;
  void pt(double x, double y, [int code = 10]) {
    g(code, num((x + ox) * k));
    g(code + 10, num((y + oy) * k));
  }

  final lines = doc.lines.unbroken;
  final groups = lines.groups;
  String layerOf(int gi) {
    final n = gi < groups.length ? groups[gi].name : '';
    return n.isEmpty ? '0' : n.replaceAll(RegExp(r'[<>/\\":;?*|=`\n\r]'), '_');
  }

  bool wanted(int gi) {
    if (gi < groups.length) {
      if (!groups[gi].visible && layers == null) return false;
      return layers == null || layers.contains(groups[gi].name);
    }
    return true;
  }

  int trueColor(int gi) {
    if (gi >= groups.length) return 0xFFFFFF;
    final g0 = groups[gi];
    if (g0.vertexCount == 0) {
      // Capa de solo textos: el color de su primer texto.
      for (final t in doc.texts) {
        if (t.layer == g0.name) return t.color ?? 0xFFFFFF;
      }
      return 0xFFFFFF;
    }
    final v = lines.vertices, i = g0.firstVertex * 6;
    int c(int k) => (v[i + k] * 255).round().clamp(0, 255);
    return (c(3) << 16) | (c(4) << 8) | c(5);
  }

  final b = doc.lines.bounds;
  g(0, 'SECTION');
  g(2, 'HEADER');
  g(9, r'$ACADVER');
  g(1, 'AC1021');
  g(9, r'$HANDSEED');
  g(5, 'FFFFFFF'); // por encima de cualquiera de los que se reparten
  g(9, r'$INSUNITS');
  g(70, ins);
  g(9, r'$EXTMIN');
  pt(b.min[0], b.min[1]);
  g(30, 0);
  g(9, r'$EXTMAX');
  pt(b.max[0], b.max[1]);
  g(30, 0);
  g(0, 'ENDSEC');

  g(0, 'SECTION');
  g(2, 'CLASSES');
  g(0, 'ENDSEC');

  final names = <String, int>{'0': 0xFFFFFF};
  for (var gi = 0; gi < math.max(groups.length, 1); gi++) {
    if (!wanted(gi)) continue;
    names.putIfAbsent(layerOf(gi), () => trueColor(gi));
  }
  // Las tablas, bloques y diccionarios que un lector estricto exige, aunque no digan nada. Sus
  // identificadores quedan por debajo de los de las capas y entidades.
  void table(String name, String id, int count, [void Function()? records]) {
    g(0, 'TABLE');
    g(2, name);
    g(5, id);
    g(330, 0);
    g(100, 'AcDbSymbolTable');
    g(70, count);
    if (name == 'DIMSTYLE') g(100, 'AcDbDimStyleTable');
    records?.call();
    g(0, 'ENDTAB');
  }

  void record(String type, String id, String owner, String sub, String name) {
    g(0, type);
    g(type == 'DIMSTYLE' ? 105 : 5, id);
    g(330, owner);
    g(100, 'AcDbSymbolTableRecord');
    g(100, sub);
    g(2, name);
    g(70, 0);
  }

  const spaces = [('*Model_Space', '1F', '20', '21'), ('*Paper_Space', '1B', '1C', '1D')];
  g(0, 'SECTION');
  g(2, 'TABLES');
  table('VPORT', '8', 1, () {
    // La vista con la que se abre: todo el dibujo.
    record('VPORT', '29', '8', 'AcDbViewportTableRecord', '*Active');
    for (final (code, x, y) in [(10, 0.0, 0.0), (11, 1.0, 1.0)]) {
      g(code, x);
      g(code + 10, y);
    }
    pt((b.min[0] + b.max[0]) / 2, (b.min[1] + b.max[1]) / 2, 12);
    g(40, num(math.max(1e-6, math.max(b.max[1] - b.min[1], (b.max[0] - b.min[0]) / 1.6) * 1.05 * k)));
    g(41, 1.6);
  });
  table('LTYPE', '5', 3, () {
    for (final (id, name) in [('14', 'ByBlock'), ('15', 'ByLayer'), ('16', 'Continuous')]) {
      record('LTYPE', id, '5', 'AcDbLinetypeTableRecord', name);
      g(3, '');
      g(72, 65);
      g(73, 0);
      g(40, 0.0);
    }
  });
  table('LAYER', '2', names.length, () {
    for (final e in names.entries) {
      record('LAYER', h(), '2', 'AcDbLayerTableRecord', e.key);
      g(62, 7);
      // El 7 ya es blanco o negro según el fondo de quien lo abre.
      if (e.value != 0xFFFFFF) g(420, e.value);
      g(6, 'Continuous');
    }
  });
  table('STYLE', '3', 1, () {
    record('STYLE', '11', '3', 'AcDbTextStyleTableRecord', 'Standard');
    for (final (code, v) in [(40, 0), (41, 1), (50, 0), (71, 0), (42, 2.5)]) {
      g(code, v);
    }
    g(3, 'arial.ttf'); // de anchura casi igual a la letra con que se ve aquí
    g(4, '');
  });
  table('VIEW', '6', 0);
  table('UCS', '7', 0);
  table('APPID', '9', 1, () => record('APPID', '12', '9', 'AcDbRegAppTableRecord', 'ACAD'));
  table('DIMSTYLE', 'A', 1, () => record('DIMSTYLE', '27', 'A', 'AcDbDimStyleTableRecord', 'Standard'));
  table('BLOCK_RECORD', '1', spaces.length, () {
    for (final (name, id, _, _) in spaces) {
      g(0, 'BLOCK_RECORD');
      g(5, id);
      g(330, '1');
      g(100, 'AcDbSymbolTableRecord');
      g(100, 'AcDbBlockTableRecord');
      g(2, name);
    }
  });
  g(0, 'ENDSEC');

  g(0, 'SECTION');
  g(2, 'BLOCKS');
  for (final (name, owner, begin, end) in spaces) {
    for (final (type, id, sub) in [('BLOCK', begin, 'AcDbBlockBegin'), ('ENDBLK', end, 'AcDbBlockEnd')]) {
      g(0, type);
      g(5, id);
      g(330, owner);
      g(100, 'AcDbEntity');
      g(8, '0');
      g(100, sub);
      if (type == 'BLOCK') {
        g(2, name);
        g(70, 0);
        g(10, 0);
        g(20, 0);
        g(30, 0);
        g(3, name);
        g(1, '');
      }
    }
  }
  g(0, 'ENDSEC');

  g(0, 'SECTION');
  g(2, 'ENTITIES');
  void head(String type, String sub, int gi, [int? color]) {
    g(0, type);
    g(5, h());
    g(330, '1F');
    g(100, 'AcDbEntity');
    // Los textos sin capa propia pueden caer en una que no se exporta.
    g(8, names.containsKey(layerOf(gi)) ? layerOf(gi) : '0');
    if (color != null && color != 0xFFFFFF) g(420, color);
    g(100, sub);
  }

  void polyline(Shape s) {
    // rectángulos, polígonos y cadenas: LWPOLYLINE (la última coincide con la primera si cierra)
    final n = s.pointCount;
    final count = s.closed ? n - 1 : n;
    head('LWPOLYLINE', 'AcDbPolyline', s.group);
    g(90, count);
    g(70, s.closed ? 1 : 0);
    for (var i = 0; i < count; i++) {
      pt(s.pts[i * 2], s.pts[i * 2 + 1]);
    }
  }

  for (final s in shapes ?? buildShapes(lines)) {
    if (!wanted(s.group)) continue;
    final n = s.pointCount;
    var kind = s.kind;
    if (kind == ShapeKind.circle || kind == ShapeKind.arc) {
      // sólo si la cadena de segmentos de verdad está sobre la circunferencia
      var chain = 0.0;
      for (var i = 0; i + 1 < n; i++) {
        chain += math.sqrt(math.pow(s.pts[i * 2] - s.pts[i * 2 + 2], 2) + math.pow(s.pts[i * 2 + 1] - s.pts[i * 2 + 3], 2));
      }
      if ((chain - s.length).abs() > chain * 0.01) kind = ShapeKind.polyline;
      for (var i = 0; i < n && kind != ShapeKind.polyline; i++) {
        final d = math.sqrt(math.pow(s.pts[i * 2] - s.cx, 2) + math.pow(s.pts[i * 2 + 1] - s.cy, 2));
        if ((d - s.radius).abs() > s.radius * 0.003) kind = ShapeKind.polyline;
      }
    }
    switch (kind) {
      case ShapeKind.circle:
        head('CIRCLE', 'AcDbCircle', s.group);
        pt(s.cx, s.cy);
        g(30, 0);
        g(40, num(s.radius * k));
      case ShapeKind.arc:
        final a0 = math.atan2(s.pts[1] - s.cy, s.pts[0] - s.cx);
        final a1 = math.atan2(s.pts[(n - 1) * 2 + 1] - s.cy, s.pts[(n - 1) * 2] - s.cx);
        final m = n ~/ 2;
        final am = math.atan2(s.pts[m * 2 + 1] - s.cy, s.pts[m * 2] - s.cx);
        double norm(double a) => (a % (2 * math.pi) + 2 * math.pi) % (2 * math.pi);
        // ¿el punto medio está en el sentido antihorario desde el inicio?
        final ccw = norm(am - a0) < norm(a1 - a0);
        final st = ccw ? a0 : a1, en = ccw ? a1 : a0;
        if ((norm(en - st) - s.sweep).abs() > 0.02 * s.sweep + 1e-3) {
          // el centro ajustado no reproduce el arco (casi recto): se guarda como polilínea
          polyline(s);
          break;
        }
        head('ARC', 'AcDbCircle', s.group);
        pt(s.cx, s.cy);
        g(30, 0);
        g(40, num(s.radius * k));
        g(100, 'AcDbArc');
        g(50, num(norm(st) * 180 / math.pi));
        g(51, num(norm(en) * 180 / math.pi));
      case ShapeKind.line:
        head('LINE', 'AcDbLine', s.group);
        pt(s.pts[0], s.pts[1]);
        g(30, 0);
        pt(s.pts[2], s.pts[3], 11);
        g(31, 0);
      default:
        polyline(s);
    }
  }
  final hidden = {
    for (final l in groups)
      if (!l.visible) (l.name, l.gate),
  };
  // Los puntos del plano; los rellenos no van (su contorno ya está entre los trazos).
  for (final f in doc.fills) {
    if (!f.isPoint || layers == null && hidden.contains((f.layer, f.gate))) continue;
    final gi = math.max(0, groups.indexWhere((l) => l.name == f.layer));
    if (layers != null && !wanted(gi)) continue;
    head('POINT', 'AcDbPoint', gi, f.color);
    pt(f.loops.first[0], f.loops.first[1]);
    g(30, 0);
  }
  for (final t in doc.texts) {
    if (layers == null && hidden.contains((t.layer, t.gate))) continue;
    // Cada texto en su capa; los que no la tienen (SVG, HPGL) salen siempre.
    final gi = t.layer == null ? 0 : math.max(0, groups.indexWhere((l) => l.name == t.layer));
    if (layers != null && t.layer != null && !wanted(gi)) continue;
    final paragraph = t.multiline || t.text.contains('\n');
    head(paragraph ? 'MTEXT' : 'TEXT', paragraph ? 'AcDbMText' : 'AcDbText', gi, t.color);
    pt(t.x, t.y);
    g(30, 0);
    g(40, num(t.height * k));
    final narrowed = (t.widthFactor - 1).abs() > 1e-6;
    if (paragraph) {
      g(41, num(t.wrapWidth * k));
      final row = switch (t.alignY) { TextAnchor.top => 0, TextAnchor.middle => 1, _ => 2 };
      g(71, row * 3 + t.alignX + 1);
      var rest = _unicode(t.text
          .replaceAll(r'\', r'\\')
          .replaceAll('{', r'\{')
          .replaceAll('}', r'\}')
          .replaceAll('^', '^ ')
          .replaceAll('\r', '')
          .replaceAll('\n', r'\P'));
      if (narrowed) rest = '\\W${num(t.widthFactor)};$rest';
      while (rest.length > 250) {
        g(3, rest.substring(0, 250));
        rest = rest.substring(250);
      }
      g(1, rest);
      final a = t.rotation * math.pi / 180;
      g(11, num(math.cos(a)));
      g(21, num(math.sin(a)));
      g(31, 0);
    } else {
      g(1, _unicode(t.text));
      g(50, num(t.rotation));
      if (narrowed) g(41, num(t.widthFactor));
      if (t.alignX != 0 || t.alignY != TextAnchor.baseline) {
        g(72, t.alignX);
        pt(t.x, t.y, 11);
        g(31, 0);
      }
      g(100, 'AcDbText');
      if (t.alignY != TextAnchor.baseline) g(73, t.alignY.index);
    }
  }
  g(0, 'ENDSEC');

  g(0, 'SECTION');
  g(2, 'OBJECTS');
  for (final (id, owner, child) in [('C', '0', 'D'), ('D', 'C', null)]) {
    g(0, 'DICTIONARY');
    g(5, id);
    g(330, owner);
    g(100, 'AcDbDictionary');
    g(281, 1);
    if (child != null) {
      g(3, 'ACAD_GROUP');
      g(350, child);
    }
  }
  g(0, 'ENDSEC');
  g(0, 'EOF');
  return Uint8List.fromList(utf8.encode(out.toString()));
}

/// En los textos, lo que no es ASCII va como `\U+XXXX`, que lee cualquier programa.
String _unicode(String s) => s.replaceAllMapped(
  RegExp(r'[^\x20-\x7e]'),
  (m) => '\\U+${m[0]!.codeUnitAt(0).toRadixString(16).toUpperCase().padLeft(4, '0')}',
);
