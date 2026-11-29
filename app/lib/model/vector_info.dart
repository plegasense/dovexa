/// Lo que se sabe de un SVG o un HPGL más allá de sus líneas: de dónde viene, qué tamaño dice
/// tener, qué no se ha podido dibujar y, en HPGL, cómo trabajaría el plóter.
class VectorPen {
  VectorPen(this.number);
  final int number;
  double? widthMm;
  int? rgb;
  double drawMm = 0;
  int strokes = 0;
}

class VectorInfo {
  VectorInfo(this.format);

  /// 'SVG', 'HPGL' o 'HPGL/2'.
  final String format;

  /// Programa que lo generó, si se reconoce (Inkscape, Illustrator, LightBurn, vpype…).
  String? generator;

  /// Tamaño físico declarado por el propio archivo (SVG con width/height en mm, cm, in o pt).
  double? declaredWidthMm, declaredHeightMm;

  bool usesCss = false;

  /// Cómo se han interpretado las unidades, en una frase.
  String unitNote = '';

  /// Elementos que el visor no representa o representa distinto, con su recuento.
  final Map<String, int> counts = {};

  /// Archivos que el dibujo usa y no vienen con él: nombre → 'xref', 'image' o 'underlay'.
  final Map<String, String> missingFiles = {};

  /// En un plano: fuentes de sus textos (se dibujan con la letra del sistema).
  final Set<String> fonts = {};

  /// En un plano: dónde está lo que no se dibuja (por nombre de [counts]) y los objetos
  /// sueltos que quedan fuera del encuadre, en coordenadas de [LineSet.origin].
  final Map<String, List<(double, double)>> places = {};
  List<(double, double)> far = const [];

  /// En un plano: sus propiedades ('title', 'subject', 'author', 'keywords', 'comments',
  /// 'savedby') tal como las escribió su autor.
  final Map<String, String> about = {};

  /// En un plano: día en que se guardó por última vez.
  DateTime? saved;

  /// Avisos legibles para el usuario (qué falta y por qué importa).
  final List<String> warnings = [];

  // ---- HPGL
  final List<VectorPen> pens = [];
  double drawMm = 0;
  double travelMm = 0;
  int lifts = 0;
  int labels = 0;
  bool encodedPolylines = false;
  final Set<String> unknownCommands = {};

  void count(String key, [int n = 1]) => counts[key] = (counts[key] ?? 0) + n;

  void warn(String text) {
    if (!warnings.contains(text)) warnings.add(text);
  }

  /// Parte del recorrido total que el plóter hace con la pluma levantada.
  double get travelShare {
    final t = drawMm + travelMm;
    return t <= 0 ? 0 : travelMm / t;
  }
}
