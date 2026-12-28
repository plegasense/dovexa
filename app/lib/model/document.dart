import 'dart:typed_data';

import '../io/rich_mesh.dart' show triangulatePolygon;
import 'vector_info.dart';
import 'lines.dart';
import 'plan_geometry.dart';
import 'mesh.dart';
import 'pointcloud.dart';
import 'scene.dart';
import 'toolpath.dart';

/// Lo que Dovexa puede tener abierto: un modelo 3D, un dibujo 2D o unas trayectorias.
sealed class Document {
  String get name;
}

class ModelDocument extends Document {
  ModelDocument(this.scene);
  final Scene scene;
  @override
  String get name => scene.name;
}

class DrawingDocument extends Document {
  DrawingDocument(
    this.name,
    this.lines,
    this.texts, [
    this.insUnits = 0,
    this.truncated = false,
  ]);

  /// El archivo parece cortado (falta la marca final).
  final bool truncated;

  /// Datos propios de SVG y HPGL (origen, avisos, plumas…); nulo en DXF.
  VectorInfo? info;

  /// `$INSUNITS` del DXF: 0 sin unidad, 1 pulgadas, 4 milímetros…
  final int insUnits;
  @override
  final String name;
  final LineSet lines;
  final List<DrawingText> texts;

  /// Capas de un plano (DWG), también las que su autor dejó ocultas; vacío en los demás dibujos.
  List<DrawingLayer> layers = const [];
  bool get isPlan => layers.isNotEmpty;

  /// Presentaciones del plano, cuál se está viendo (-1: el modelo) y si hay modelo.
  List<String> sheets = const [];
  int sheet = -1;
  bool hasModel = true;

  /// Ventanas con recorte no rectangular, que se recortan a su rectángulo.
  int viewsUnclipped = 0;

  /// Capas apagadas en el propio archivo, que no se han cargado (no salen en el PDF).
  int hiddenDropped = 0;
  int pointsSkipped = 0;

  /// Unidad del papel de la presentación que se ve (ver DxfData.paperUnit).
  int paperUnit = 2;

  /// Hay objetos sueltos muy lejos del plano: [LineSet.bounds] es solo el cuerpo.
  bool farObjects = false;

  /// Geometría exacta de un plano, para medir.
  PlanGeometry? geometry;

  /// Superficies rellenas y puntos de un plano.
  List<DrawingFill> fills = const [];

  /// Las máscaras del plano, en orden de dibujo, cada una con los triángulos que la cubren.
  late final List<(DrawingFill, LineSet)> masks = [
    for (final f in fills)
      if (f.mask) (f, _cover(f.loops.first)),
  ];

  LineSet _cover(Float64List loop) {
    const n = LineSet.floatsPerVertex;
    final count = loop.length ~/ 2;
    final points = Float32List(count * 3);
    for (var i = 0; i < count; i++) {
      points[3 * i] = loop[2 * i];
      points[3 * i + 1] = loop[2 * i + 1];
    }
    final corners = triangulatePolygon(points, List.generate(count, (i) => i));
    final vertices = Float32List(corners.length * n);
    for (var i = 0; i < corners.length; i++) {
      vertices.setRange(i * n, i * n + 3, points, corners[i] * 3);
    }
    return LineSet(vertices: vertices, bounds: lines.bounds);
  }

  /// Última imagen de los rellenos (ver paintPlanFills).
  Object? fillImage;

  /// Última imagen de las líneas de un plano enorme, para moverlo sin redibujarlas.
  Object? lineImage;

  /// Rótulos ya maquetados por la vista.
  final Map<DrawingText, Object> textLayouts = {};

  /// Enciende y apaga líneas y textos según [layers].
  void applyLayers() {
    if (!isPlan) return;
    final on = {for (final l in layers) if (l.on) l.name};
    bool seen(String layer, String gate) => on.contains(layer) && (gate.isEmpty || gate.split('\n').every(on.contains));
    for (final g in lines.groups) {
      g.visible = seen(g.name, g.gate);
    }
    for (final f in fills) {
      f.visible = seen(f.layer, f.gate);
    }
  }

  /// Caja de lo que se ve ahora; si no hay líneas a la vista, la del dibujo.
  Bounds get viewBounds {
    if (!isPlan) return lines.bounds;
    final v = lines.vertices;
    var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    // Los vértices van en precisión simple: sin margen, los del borde de la caja quedarían fuera.
    final b = lines.bounds;
    final slack = 1e-6 * (b.min[0].abs() + b.max[0].abs() + b.min[1].abs() + b.max[1].abs());
    void take(double x, double y) {
      if (farObjects && (x < b.min[0] - slack || x > b.max[0] + slack || y < b.min[1] - slack || y > b.max[1] + slack)) {
        return;
      }
      if (x < x0) x0 = x;
      if (x > x1) x1 = x;
      if (y < y0) y0 = y;
      if (y > y1) y1 = y;
    }

    for (final f in fills) {
      if (!f.visible || f.mask || f.clip != null) continue;
      for (final l in f.loops) {
        for (var k = 0; k + 1 < l.length; k += 2) {
          take(l[k], l[k + 1]);
        }
      }
    }
    for (final g in lines.groups) {
      if (!g.visible) continue;
      const n = LineSet.floatsPerVertex;
      for (var k = g.firstVertex * n; k < (g.firstVertex + g.vertexCount) * n; k += n) {
        take(v[k], v[k + 1]);
      }
    }
    return x0.isFinite && y0.isFinite ? Bounds([x0, y0, 0], [x1, y1, 0]) : lines.bounds;
  }
}

class ToolpathDocument extends Document {
  ToolpathDocument(this.toolpath);
  final Toolpath toolpath;
  @override
  String get name => toolpath.name;
}

class PointCloudDocument extends Document {
  PointCloudDocument(this.cloud);
  final PointCloud cloud;
  @override
  String get name => cloud.name;
}
