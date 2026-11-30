import 'package:vector_math/vector_math.dart' as vm;

import 'brep.dart';
import 'material.dart';
import 'mesh.dart';

/// Geometría única; se sube una sola vez a la GPU aunque tenga muchas instancias.
class Part {
  Part({
    required this.id,
    required this.name,
    required this.mesh,
    this.color,
    this.brep,
    this.material,
  });

  /// Material con textura, transparencia o color por vértice (glTF, OBJ, PLY).
  SurfaceMaterial? material;

  /// Caras y aristas exactas (solo en STEP/IGES).
  final PartBrep? brep;
  final int id;
  final String name;
  final Mesh mesh;

  /// Color ARGB (0xAARRGGBB) si el archivo lo define.
  final int? color;
  Object? gpu; // GpuMesh, cacheado por el renderizador
}

/// Nodo del árbol de ensamblaje: grupo o instancia de una pieza.
class SceneNode {
  SceneNode({
    required this.name,
    this.part,
    vm.Matrix4? transform,
    List<SceneNode>? children,
    this.tag,
  }) : transform = transform ?? vm.Matrix4.identity(),
       children = children ?? [];

  final String name;
  final Part? part;
  final vm.Matrix4 transform;
  final List<SceneNode> children;

  /// Datos propios del formato (3MF: tipo y números de placa, pieza o volumen).
  final List<int>? tag;
  bool visible = true;
  SceneNode? parent;

  /// Última caja calculada vértice a vértice y el giro con el que se calculó.
  (Mesh, List<double>, Bounds)? _turned;

  int get instanceCount =>
      (part != null ? 1 : 0) + children.fold(0, (a, c) => a + c.instanceCount);
}

/// Una pieza colocada en el mundo, lista para dibujar.
class Instance {
  Instance(this.node, this.part, this.world);
  final SceneNode node;
  final Part part;
  final vm.Matrix4 world;
}

class Scene {
  Scene({
    required this.name,
    required this.root,
    required this.parts,
    this.cad,
    this.textures = const [],
  }) {
    _link(root);
  }

  /// Geometría exacta del archivo (STEP/IGES), si la hay.
  final CadBrep? cad;

  /// Imágenes de textura referidas por los materiales de las piezas.
  final List<SceneTexture> textures;

  /// Libera la memoria nativa de la geometría exacta.
  void dispose() => cad?.dispose();
  final String name;
  final SceneNode root;
  final List<Part> parts;

  void _link(SceneNode n) {
    for (final c in n.children) {
      c.parent = n;
      _link(c);
    }
  }

  Bounds? _bounds;

  /// Instancias visibles con su matriz de mundo. Con [explode] > 0 las piezas se separan
  /// del centro del conjunto.
  List<Instance> instances({bool onlyVisible = true, double explode = 0}) {
    final out = <Instance>[];
    void walk(SceneNode n, vm.Matrix4 parent) {
      if (onlyVisible && !n.visible) return;
      final w = parent * n.transform;
      if (n.part != null) out.add(Instance(n, n.part!, w));
      for (final c in n.children) {
        walk(c, w);
      }
    }

    walk(root, vm.Matrix4.identity());
    if (explode <= 0 || out.length < 2) return out;
    final b = _bounds ??= boundsOfInstances(instances(onlyVisible: false));
    final c = b.center;
    final center = vm.Vector3(c[0], c[1], c[2]);
    return [
      for (final i in out)
        () {
          final bc = i.part.mesh.bounds.center;
          final p = vm.Vector3(bc[0], bc[1], bc[2])..applyMatrix4(i.world);
          final shift = (p - center) * explode;
          return Instance(
            i.node,
            i.part,
            vm.Matrix4.translation(shift) * i.world,
          );
        }(),
    ];
  }

  int get triangleCount => instances(
    onlyVisible: false,
  ).fold(0, (a, i) => a + i.part.mesh.triangleCount);

  /// Caja envolvente de todas las instancias (con sus transformaciones).
  Bounds bounds() => boundsOfInstances(instances(onlyVisible: false));

  /// Instancias que pertenecen a alguno de los nodos dados (o a sus descendientes).
  List<Instance> instancesOf(Iterable<SceneNode> nodes) {
    final set = nodes.toSet();
    return instances(onlyVisible: false).where((i) {
      for (SceneNode? n = i.node; n != null; n = n.parent) {
        if (set.contains(n)) return true;
      }
      return false;
    }).toList();
  }

  static Bounds boundsOfInstances(List<Instance> list) {
    final mn = [double.infinity, double.infinity, double.infinity];
    final mx = [-double.infinity, -double.infinity, -double.infinity];
    void add(int k, double v) {
      if (v < mn[k]) mn[k] = v;
      if (v > mx[k]) mx[k] = v;
    }

    for (final i in list) {
      final m = i.world.storage;
      if (_keepsAxes(m)) {
        // Sin giro o a 90°: las esquinas de la caja de la pieza dan la medida exacta.
        final b = i.part.mesh.bounds;
        for (var c = 0; c < 8; c++) {
          final p = vm.Vector3(
            (c & 1) == 0 ? b.min[0] : b.max[0],
            (c & 2) == 0 ? b.min[1] : b.max[1],
            (c & 4) == 0 ? b.min[2] : b.max[2],
          )..applyMatrix4(i.world);
          add(0, p.x);
          add(1, p.y);
          add(2, p.z);
        }
      } else {
        // Girada: transformar la caja la agrandaría; hay que mirar los vértices.
        final b = _turnedBounds(i);
        for (var k = 0; k < 3; k++) {
          add(k, b.min[k] + m[12 + k]);
          add(k, b.max[k] + m[12 + k]);
        }
      }
    }
    if (mn[0].isInfinite) return Bounds([0, 0, 0], [1, 1, 1]);
    return Bounds(mn, mx);
  }

  /// ¿Cada eje del mundo depende de un solo eje de la pieza?
  static bool _keepsAxes(List<double> m) {
    for (var r = 0; r < 3; r++) {
      final a = m[r].abs(), b = m[4 + r].abs(), c = m[8 + r].abs();
      final tiny = 1e-5 * (a + b + c);
      if ((a > tiny ? 1 : 0) + (b > tiny ? 1 : 0) + (c > tiny ? 1 : 0) > 1) {
        return false;
      }
    }
    return true;
  }

  /// Caja de los vértices con el giro y la escala de la instancia, sin su traslación.
  static Bounds _turnedBounds(Instance i) {
    final m = i.world.storage;
    final key = [m[0], m[1], m[2], m[4], m[5], m[6], m[8], m[9], m[10]];
    final old = i.node._turned;
    if (old != null && identical(old.$1, i.part.mesh)) {
      var same = true;
      for (var k = 0; k < 9; k++) {
        if (old.$2[k] != key[k]) same = false;
      }
      if (same) return old.$3;
    }
    final mesh = i.part.mesh, v = mesh.vertices, idx = mesh.indices;
    final n = idx?.length ?? mesh.vertexCount;
    if (n == 0) {
      // Solo aristas: no hay vértices que mirar.
      final b = mesh.bounds;
      final mn = [double.infinity, double.infinity, double.infinity];
      final mx = [-double.infinity, -double.infinity, -double.infinity];
      for (var c = 0; c < 8; c++) {
        final x = (c & 1) == 0 ? b.min[0] : b.max[0];
        final y = (c & 2) == 0 ? b.min[1] : b.max[1];
        final z = (c & 4) == 0 ? b.min[2] : b.max[2];
        for (var k = 0; k < 3; k++) {
          final w = key[k] * x + key[3 + k] * y + key[6 + k] * z;
          if (w < mn[k]) mn[k] = w;
          if (w > mx[k]) mx[k] = w;
        }
      }
      return Bounds(mn, mx);
    }
    var x0 = double.infinity, y0 = double.infinity, z0 = double.infinity;
    var x1 = -double.infinity, y1 = -double.infinity, z1 = -double.infinity;
    final a = key[0], b = key[1], c = key[2], d = key[3], e = key[4];
    final f = key[5], g = key[6], h = key[7], j = key[8];
    for (var t = 0; t < n; t++) {
      final o = (idx == null ? t : idx[t]) * Mesh.floatsPerVertex;
      final x = v[o], y = v[o + 1], z = v[o + 2];
      final wx = a * x + d * y + g * z;
      final wy = b * x + e * y + h * z;
      final wz = c * x + f * y + j * z;
      if (wx < x0) x0 = wx;
      if (wx > x1) x1 = wx;
      if (wy < y0) y0 = wy;
      if (wy > y1) y1 = wy;
      if (wz < z0) z0 = wz;
      if (wz > z1) z1 = wz;
    }
    final out = Bounds([x0, y0, z0], [x1, y1, z1]);
    i.node._turned = (mesh, key, out);
    return out;
  }
}
