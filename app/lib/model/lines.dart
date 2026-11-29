import 'dart:math' as math;
import 'dart:typed_data';

import 'mesh.dart';

/// Conjunto de segmentos de línea (pares de vértices) con color por vértice.
/// Vértices intercalados: x y z r g b (6 floats).
class LineSet {
  LineSet({
    required this.vertices,
    required this.bounds,
    this.groups = const [],
    this.origin = (0, 0),
  });

  final Float32List vertices;
  final Bounds bounds;

  /// En un dibujo, el punto del archivo que corresponde al (0, 0) de [vertices], [bounds]
  /// y los textos: lejos del origen (UTM) la precisión simple se come centímetros.
  final (double, double) origin;

  /// Particiones contiguas del buffer (p. ej. capas de un DXF).
  final List<LineGroup> groups;

  static const int floatsPerVertex = 6;
  int get vertexCount => vertices.length ~/ floatsPerVertex;
  int get segmentCount => vertexCount ~/ 2;

  /// Las líneas como se dibujaron en el archivo: las discontinuas enteras en vez de a trazos.
  LineSet get unbroken {
    if (groups.every((g) => g.whole == null)) return this;
    final out = Float32List(groups.fold(0, (n, g) => n + g.unbrokenCount) * floatsPerVertex);
    final parts = <LineGroup>[];
    var at = 0;
    for (final g in groups) {
      final solid = (g.vertexCount - g.dashVertices) * floatsPerVertex;
      out.setRange(at, at + solid, vertices, g.firstVertex * floatsPerVertex);
      if (g.whole != null) out.setAll(at + solid, g.whole!);
      parts.add(
        LineGroup(
          g.name,
          at ~/ floatsPerVertex,
          g.unbrokenCount,
          visible: g.visible,
          gate: g.gate,
          level: g.level,
          weight: g.weight,
        ),
      );
      at += g.unbrokenCount * floatsPerVertex;
    }
    return LineSet(vertices: out, bounds: bounds, groups: parts, origin: origin);
  }

  Object? gpu; // buffer de GPU cacheado por el renderizador
}

class LineGroup {
  LineGroup(
    this.name,
    this.firstVertex,
    this.vertexCount, {
    this.visible = true,
    this.gate = '',
    this.level = 0,
    this.weight = 0,
    this.dashVertices = 0,
    this.whole,
  });
  final String name;
  final int firstVertex;
  final int vertexCount;
  bool visible;

  /// En un plano, capas congeladas de los bloques que lo insertan (separadas por \n):
  /// además de la suya, tienen que estar encendidas para que se vea.
  final String gate;

  /// En un plano con máscaras, cuántas se dibujaron antes que estos trazos: los tapan las
  /// siguientes. Los grupos van ordenados por nivel.
  final int level;

  /// En un plano que enseña grosores: 0 fina, 1 desde 0,30 mm, 2 desde 0,50 y 3 desde 0,80.
  final int weight;

  /// En un plano, cuántos de sus últimos vértices son trazos de líneas discontinuas, y esas
  /// líneas enteras (mismo formato que [LineSet.vertices]), que son las que se exportan.
  final int dashVertices;
  final Float32List? whole;

  int get unbrokenCount => vertexCount - dashVertices + (whole?.length ?? 0) ~/ LineSet.floatsPerVertex;
}

/// Capa de un plano: cómo la guardó su autor y si ahora está encendida.
class DrawingLayer {
  DrawingLayer(this.name, {this.color = 0xFFFFFF, this.off = false, this.frozen = false})
    : on = !off && !frozen;
  final String name;

  /// Color 0xRRGGBB con el que se ve sobre el fondo.
  final int color;
  final bool off, frozen;
  bool on;
}

/// Superficie rellena de un plano (sombreado macizo, SOLID, polilínea con anchura) o, con un
/// solo vértice, un punto.
class DrawingFill {
  DrawingFill(this.layer, this.gate, this.color, this.loops, [this.clip]);
  final String layer;

  /// Ver [LineGroup.gate].
  final String gate;

  /// Color 0xRRGGBB con el que se ve sobre el fondo.
  final int color;

  /// Contornos (x, y, x, y…); lo que queda dentro de un número impar de ellos se rellena.
  final List<Float64List> loops;

  /// Ver [DrawingText.clip].
  (double, double, double, double)? clip;
  bool visible = true;

  /// Máscara (WIPEOUT): se pinta del color del fondo y tapa lo dibujado antes.
  bool mask = false;

  /// Opacidad 0..255: menos de 255 en un sombreado cuyas rayas no se dibujan y se enseña como tono.
  int alpha = 255;

  /// Camino ya compuesto, a gusto de quien lo pinta.
  Object? path;

  bool get isPoint => loops.length == 1 && loops.first.length == 2;
}

/// Qué parte del texto cae en su punto, en vertical (mismo orden que el grupo 73 de DXF).
enum TextAnchor { baseline, bottom, middle, top }

/// Letra propia con la que se dibuja un texto, en vez de la del sistema.
class TextFace {
  const TextFace(this.family, this.cap, this.stretch, this.space);

  /// Familia (pubspec.yaml); su archivo es assets/fonts/ + familia + .ttf.
  final String family;

  /// Altura de sus mayúsculas, en cuerpos.
  final double cap;

  /// Ajuste de anchura sobre [DrawingText.widthFactor] (pensado para la letra del sistema).
  final double stretch;

  /// Su espacio entre palabras, en alturas de mayúscula.
  final double space;
}

/// Texto suelto de un dibujo 2D (cotas, rótulos).
class DrawingText {
  DrawingText(
    this.x,
    this.y,
    this.height,
    this.rotation,
    this.text, {
    this.layer,
    this.color,
    this.alignX = 0,
    this.alignY = TextAnchor.baseline,
    this.wrapWidth = 0,
    this.widthFactor = 1,
    this.capHeight = false,
    this.multiline = false,
    this.face,
  });
  double x, y; // se desplazan al origen local al terminar de leer
  final double height, rotation;
  final String text;

  /// Capa a la que pertenece; null: siempre visible.
  final String? layer;

  /// Ver [LineGroup.gate].
  String gate = '';

  /// Rectángulo (x0, y0, x1, y1) de la ventana gráfica por la que se ve: no se pinta fuera.
  (double, double, double, double)? clip;

  /// Ver [LineGroup.level].
  int level = 0;

  /// En un plano, el objeto al que pertenece (índice en su geometría); -1 si no se sabe.
  int object = -1;

  /// Color 0xRRGGBB ya adaptado para fondo oscuro; null: el color de texto por defecto.
  final int? color;

  /// Anclaje horizontal: 0 izquierda, 1 centro, 2 derecha.
  final int alignX;
  final TextAnchor alignY;

  /// Ancho de ajuste de línea en unidades del dibujo (0: sin ajuste).
  final double wrapWidth;
  final double widthFactor;

  /// [height] es la altura de las mayúsculas (DXF), no el cuerpo de la letra.
  final bool capHeight;

  /// Párrafo (MTEXT): medio y abajo se refieren al bloque entero.
  final bool multiline;

  /// Cuerpo de la letra en unidades del dibujo. Los caracteres chinos, japoneses y coreanos
  /// llenan casi todo el cuerpo: ahí la altura de DXF es la del carácter entero.
  late final double emHeight = capHeight ? height / (text.runes.any(_cjk) ? 0.92 : 0.72) : height;

  /// null: la letra del sistema. Solo con [capHeight].
  final TextFace? face;

  /// Cuerpo y estiramiento con los que se pinta. [emHeight] y [widthFactor] son los de la
  /// letra del sistema: con ellos se encuadra y se exporta.
  double get paintEm => face == null ? emHeight : height / face!.cap;
  double get paintStretch => widthFactor * (face?.stretch ?? 1);

  static bool _cjk(int r) =>
      (r >= 0x2E80 && r <= 0x9FFF) ||
      (r >= 0xAC00 && r <= 0xD7AF) ||
      (r >= 0xF900 && r <= 0xFAFF) ||
      (r >= 0xFF00 && r <= 0xFF60);

  /// Ancho aproximado de una línea con la letra del sistema (para encuadrar sin medirla).
  double get approxWidth => _widthOf(text);

  /// Ancho aproximado de cada renglón con que se verá, contando el ajuste a la caja.
  List<double> get lineWidths {
    final widths = <double>[];
    for (final paragraph in text.split('\n')) {
      var w = _widthOf(paragraph);
      for (; wrapWidth > 0 && w > wrapWidth; w -= wrapWidth) {
        widths.add(wrapWidth);
      }
      widths.add(w);
    }
    return widths;
  }

  double _widthOf(String s) {
    var em = 0.0;
    for (final r in s.runes) {
      final c = String.fromCharCode(r);
      em += _cjk(r)
          ? 1
          : _narrow.contains(c)
          ? 0.3
          : _wide.contains(c)
          ? 0.83
          : c != c.toLowerCase()
          ? 0.64
          : 0.54;
    }
    return em * emHeight * widthFactor;
  }

  static const _narrow = ' !"\'()*,-./:;I[\\]`fijlrt{|}';
  static const _wide = '@%MWmw';
}

/// Números que se van juntando en un solo bloque de memoria: un plano grande son millones y
/// en una lista corriente cada uno ocupa y cuesta aparte.
class Doubles {
  /// Donde se guardan; cambia al crecer.
  Float64List data = Float64List(64);
  int length = 0;

  /// Hace sitio para [n] más (a cero) y devuelve dónde empiezan en [data].
  int take(int n) {
    final at = length;
    length += n;
    if (length > data.length) data = Float64List(math.max(data.length * 2, length))..setRange(0, at, data);
    return at;
  }

  /// Lo guardado, sin copiarlo.
  Float64List get values => Float64List.sublistView(data, 0, length);
}
