import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import '../l10n/l10n.dart';
import 'iso_run.dart';
import '../model/lines.dart';
import '../model/mesh.dart';
import '../model/plan_geometry.dart';
import '../model/simplex_chars.dart';
import '../model/vector_info.dart';
import 'aci_colors.dart';
import 'dxf_fills.dart';
import 'dxf_text.dart';

/// Resultado transportable entre isolates.
class DxfData {
  DxfData(
    this.name,
    Float32List verts,
    this.layers,
    this.min,
    this.max,
    this.texts, [
    this.insUnits = 0,
    this.truncated = false,
  ]) : _data = TransferableTypedData.fromList([verts]);
  final String name;
  final TransferableTypedData _data;
  final List<(String, int, int)>
  layers; // nombre, primer vértice, nº de vértices
  final List<double> min, max;
  final List<DrawingText> texts;

  /// Valor de `$INSUNITS` del archivo (0 = sin unidad).
  final int insUnits;

  /// El archivo termina antes de su marca final (EOF): descarga cortada o copia incompleta.
  final bool truncated;

  /// Datos propios de SVG y HPGL (origen, avisos, plumas…).
  VectorInfo? info;

  /// Ver [LineSet.origin].
  (double, double) origin = (0, 0);

  /// Ver [DrawingDocument.layers].
  List<DrawingLayer> planLayers = const [];

  /// Ver [DrawingDocument.farObjects].
  bool farObjects = false;

  /// Ver [DrawingDocument.geometry].
  PlanGeometry? geometry;

  /// En un plano: dónde están los objetos que no se dibujan, por tipo, y las zonas con
  /// objetos sueltos que el encuadre deja fuera.
  Map<String, List<(double, double)>> missingAt = const {};
  List<(double, double)> farAt = const [];

  /// En un plano: sus presentaciones, cuál se muestra (-1: el modelo), si hay modelo y
  /// cuántas ventanas gráficas no se pueden respetar (en todo el archivo).
  List<String> sheets = const [];
  int sheet = -1;
  bool hasModel = true;
  int viewsHidden = 0, viewsUnclipped = 0;

  /// Capas apagadas o congeladas en el propio archivo cuyos objetos no se cargan.
  int hiddenDropped = 0;
  int pointsSkipped = 0;

  /// Unidad del papel de la presentación: 0 pulgadas, 1 milímetros, otra: no se sabe.
  int paperUnit = 2;

  /// Ver [DrawingDocument.fills].
  List<DrawingFill> fills = const [];

  /// Sombreados de rayas de los que solo se dibuja el contorno.
  int hatchOutlines = 0;

  /// Objetos cuyo tipo de línea lleva textos o símbolos, que no se dibujan.
  int lineTexts = 0;

  /// Por grupo con líneas discontinuas: ver [LineGroup.dashVertices] y [LineGroup.whole].
  Map<String, (int, Float32List)> dashed = const {};

  (LineSet, List<DrawingText>) build() {
    final v = _data.materialize().asFloat32List();
    return (
      LineSet(
        vertices: v,
        bounds: Bounds(min, max),
        origin: origin,
        groups: [for (final l in layers) _group(l, dashed[l.$1])],
      ),
      texts,
    );
  }

  static LineGroup _group((String, int, int) l, (int, Float32List)? dashed) {
    final key = l.$1.split(_gateMark);
    return LineGroup(
      key[0],
      l.$2,
      l.$3,
      visible: !isTravelLayerName(key[0]),
      gate: key.length > 1 ? key[1] : '',
      level: key.length > 2 ? int.parse(key[2]) : 0,
      weight: key.length > 3 ? int.parse(key[3]) : 0,
      dashVertices: dashed?.$1 ?? 0,
      whole: dashed?.$2,
    );
  }
}

/// En el nombre de un grupo, separa la capa, las que además lo ocultan (ver [LineGroup.gate]),
/// su nivel bajo las máscaras (ver [LineGroup.level]) y su grosor (ver [LineGroup.weight]).
const _gateMark = '\u0000';
String _key(String layer, String gate, [int level = 0, int weight = 0]) => weight > 0
    ? '$layer$_gateMark$gate$_gateMark$level$_gateMark$weight'
    : level > 0
    ? '$layer$_gateMark$gate$_gateMark$level'
    : gate.isEmpty
    ? layer
    : '$layer$_gateMark$gate';
int _levelOf(String key) {
  final p = key.split(_gateMark);
  return p.length > 2 ? int.parse(p[2]) : 0;
}

/// Clase de grosor (ver [LineGroup.weight]) de uno guardado en centésimas de milímetro.
/// Hasta 0,25 mm, y el grosor de serie, se ven finas.
int _weightClass(int lw) => lw >= 80
    ? 3
    : lw >= 50
    ? 2
    : lw >= 30
    ? 1
    : 0;

/// A partir de aquí, las máscaras de un plano se cuentan como no dibujadas.
const _maxMasks = 2000;

/// ¿Es la capa de viajes en vacío (pluma arriba) de un HPGL? Se reconoce por el nombre en cualquier idioma.
bool isTravelLayerName(String n) => n.startsWith('Viajes') || n.startsWith(tr('Viajes (pluma arriba)'));

Future<DxfData> loadDxf(String path) => isoRun(() => parseDxf(path));

abstract class _Pair {
  _Pair._(this.code);
  final int code;
  String get value;
  double get d;
  int get i => int.tryParse(value.trim()) ?? 0;
}

class _TextPair extends _Pair {
  _TextPair(super.code, this.value) : super._();
  @override
  final String value;
  // Se lee una vez: lo de un bloque se consulta en cada inserción.
  @override
  late final double d = double.tryParse(value.trim()) ?? 0;
}

/// Un número ya leído, sin su texto: un plano grande trae millones.
class _NumberPair extends _Pair {
  _NumberPair(super.code, this.d) : super._();
  @override
  final double d;
  @override
  String get value => '$d';
}

/// Códigos cuyo valor es un número con decimales.
bool _isReal(int c) =>
    c >= 10 && c <= 59 || c >= 110 && c <= 149 || c >= 210 && c <= 239 || c >= 460 && c <= 469 || c >= 1010 && c <= 1059;

/// Los pares leídos, en columnas y por tandas: un plano grande trae millones y un objeto por
/// cada uno llenaría la memoria. El de un número se arma al pedirlo.
class _Pairs {
  final _codes = <Int32List>[];
  final _numbers = <Float64List>[];
  final _texts = <List<_TextPair?>>[]; // null: es un número
  int length = 0;

  int _slot(int code) {
    final k = length & 0xFFFF;
    if (k == 0) {
      _codes.add(Int32List(0x10000));
      _numbers.add(Float64List(0x10000));
      _texts.add(List<_TextPair?>.filled(0x10000, null));
    }
    _codes[length++ >> 16][k] = code;
    return k;
  }

  void addNumber(int code, double d) {
    final k = _slot(code);
    _numbers.last[k] = d;
  }

  void addText(_TextPair p) {
    final k = _slot(p.code);
    _texts.last[k] = p;
  }

  int code(int i) => _codes[i >> 16][i & 0xFFFF];
  double number(int i) => _texts[i >> 16][i & 0xFFFF]?.d ?? _numbers[i >> 16][i & 0xFFFF];

  _Pair operator [](int i) => _texts[i >> 16][i & 0xFFFF] ?? _NumberPair(code(i), _numbers[i >> 16][i & 0xFFFF]);
}

/// El tramo de [_Pairs] que es de un objeto.
class _Slice extends ListBase<_Pair> {
  _Slice(this.all, this.from, this.to);
  final _Pairs all;
  int from, to;
  @override
  int get length => to - from;
  @override
  _Pair operator [](int i) => all[from + i];
  // El código y el número de un par, sin armarlo: lo que usan los recorridos largos.
  int code(int i) => all.code(from + i);
  double number(int i) => all.number(from + i);
  @override
  set length(int n) => throw UnsupportedError('solo se lee');
  @override
  void operator []=(int i, _Pair p) => throw UnsupportedError('solo se lee');
}

const _tens = [
  1.0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, //
  1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
];

/// El número escrito en [b] entre [from] y [to]. Los corrientes se leen sin pasar por un texto:
/// con las cifras en un entero exacto y una sola división sale el mismo valor.
double _number(Uint8List b, int from, int to) {
  var i = from;
  while (i < to && b[i] == 32) {
    i++;
  }
  final minus = i < to && b[i] == 45;
  if (minus) i++;
  var m = 0, digits = 0, decimals = -1;
  for (; i < to; i++) {
    final c = b[i] - 48;
    if (c >= 0 && c <= 9) {
      m = m * 10 + c;
      if (m > 0x20000000000000) break; // ya no es exacto
      digits++;
      if (decimals >= 0) decimals++;
    } else if (c == -2 && decimals < 0) {
      decimals = 0;
    } else {
      break;
    }
  }
  if (i == to && digits > 0 && decimals < _tens.length) {
    final v = decimals > 0 ? m / _tens[decimals] : m.toDouble();
    return minus ? -v : v;
  }
  return double.tryParse(String.fromCharCodes(b, from, to).trim()) ?? 0;
}

/// Los pares de un DXF de texto, leídos de los bytes: sin tener a la vez el texto entero,
/// sus líneas y los pares. [modern] (2007 en adelante): UTF-8.
_Pairs _textPairs(Uint8List b, bool modern) {
  // Antes de 2007 la página de códigos es ANSI, aunque muchos programas escriben UTF-8 igualmente.
  var utf = modern;
  if (!utf) {
    try {
      utf8.decode(b);
      utf = true;
    } on FormatException {
      // ANSI
    }
  }
  const lenient = Utf8Decoder(allowMalformed: true);
  final out = _Pairs();
  final shared = <int, Map<String, _TextPair>>{}; // los cortos que se repiten (capa, color…), una sola vez
  var p = utf && b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF ? 3 : 0;
  var from = 0, to = 0;
  bool line() {
    if (p >= b.length) return false;
    from = p;
    while (p < b.length && b[p] != 10 && b[p] != 13) {
      p++;
    }
    to = p;
    if (p < b.length && b[p++] == 13 && p < b.length && b[p] == 10) p++;
    return true;
  }

  String text() => utf ? lenient.convert(b, from, to) : String.fromCharCodes(b, from, to);
  int? code() {
    var i = from;
    while (i < to && b[i] == 32) {
      i++;
    }
    var v = 0, k = i;
    while (k < to && k - i < 9 && b[k] >= 48 && b[k] <= 57) {
      v = v * 10 + b[k++] - 48;
    }
    if (k > i) {
      while (k < to && b[k] == 32) {
        k++;
      }
      if (k == to) return v;
    }
    return int.tryParse(text().trim());
  }

  while (line()) {
    final c = code();
    if (c == null) continue; // desalineado: reintenta una línea después
    if (!line()) break;
    if (_isReal(c)) {
      out.addNumber(c, _number(b, from, to));
    } else {
      final v = text();
      out.addText(v.length > 24 ? _TextPair(c, v) : (shared[c] ??= {})[v] ??= _TextPair(c, v));
    }
  }
  return out;
}

class _Entity {
  _Entity(this.type, _Pairs all, [int from = 0, int? to]) : data = _Slice(all, from, to ?? from);
  final String type;
  final _Slice data;
  final List<_Entity> children = []; // VERTEX de un POLYLINE
  String? ownerLayer; // ATTRIB: capa del INSERT del que cuelga
  /// Su par [i]. Van seguidos; lo que llegue suelto (un archivo mal formado) no se toma.
  void add(int i) {
    if (data.to == data.from) {
      data
        ..from = i
        ..to = i + 1;
    } else if (data.to == i) {
      data.to = i + 1;
    }
  }

  /// El sitio en [data] del primer par con [code], o -1. Se mira solo el código: armar cada
  /// par para buscar uno costaba más que dibujar.
  int _find(int code) {
    final n = data.length;
    for (var i = 0; i < n; i++) {
      if (data.code(i) == code) return i;
    }
    return -1;
  }

  double? first(int code) {
    final i = _find(code);
    return i < 0 ? null : data.number(i);
  }

  int? firstInt(int code) {
    final i = _find(code);
    return i < 0 ? null : data[i].i;
  }

  String? firstStr(int code) => firstRaw(code)?.trim();

  String? firstRaw(int code) {
    final i = _find(code);
    return i < 0 ? null : data[i].value;
  }
}

/// Sobre fondo oscuro, los colores oscuros (azul ACI 5, rojo puro) se aclaran para que se lean.
(double, double, double) _lift(int rgb) {
  final r = ((rgb >> 16) & 255).toDouble();
  final g = ((rgb >> 8) & 255).toDouble();
  final b = (rgb & 255).toDouble();
  final lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
  final k = ((140 - lum) / 140).clamp(0.0, 1.0) * 0.7;
  return (r + (255 - r) * k, g + (255 - g) * k, b + (255 - b) * k);
}

/// Color con el que se ve [rgb]. En un plano ([faithful]) es el del archivo, salvo lo casi
/// negro, que AutoCAD guarda para papel blanco y pasa a blanco, y los grises oscuros (ACI 250),
/// que en la pantalla de una tableta no se leen y se quedan en un gris tenue.
(double, double, double) _screen(int rgb, bool faithful) {
  if (!faithful) return _lift(rgb);
  final r = (rgb >> 16) & 255, g = (rgb >> 8) & 255, b = rgb & 255;
  if (r < 30 && g < 30 && b < 30) return (255, 255, 255);
  if (r == g && g == b && r < 96) return (96, 96, 96);
  return (r.toDouble(), g.toDouble(), b.toDouble());
}

int _rgbOf((double, double, double) c) => (c.$1.round() << 16) | (c.$2.round() << 8) | c.$3.round();

final _widthCode = RegExp(r'\\W([0-9]*\.?[0-9]+)x?;');

/// Anchura de cada letra de AutoCAD (SHX) respecto a la del sistema, medida en planos reales.
const _shxWidth = {
  'txt': 1.17,
  'romans': 1.14,
  'simplex': 1.16,
  'romant': 1.25,
  'isocp': 0.8,
  'gbenor': 0.67,
  'cs_gost2304': 0.85,
};

/// Fuentes SHX que se dibujan con una letra libre parecida. El ajuste es la anchura de la
/// original respecto a esa letra (medida en los mismos planos) entre la de [_shxWidth].
const _shxFace = {
  'romans': TextFace('dovexa_simplex', 0.72, 0.95 / 1.14, 0.75),
  'txt': TextFace('dovexa_simplex', 0.72, 0.94 / 1.17, 0.75),
  'isocp': TextFace('dovexa_osifont', 1515 / 2048, 0.90 / 0.8, 890 / 1515),
  'cs_gost2304': TextFace('dovexa_osifont', 1515 / 2048, 1.02 / 0.85, 890 / 1515),
};

final _simplexRunes = simplexExtras.runes.toSet();

/// La letra Simplex no trae cirílico ni griego: un texto que no cubra entero va con la del sistema.
bool _inSimplex(int r) => r == 10 || (r >= 32 && r <= 126) || _simplexRunes.contains(r);

/// Estilo de texto: su anchura de letra, la que añade su fuente al verla con la del sistema y
/// la letra propia que le corresponde.
typedef _Style = ({double width, double fit, TextFace? face});

const _Style _plainStyle = (width: 1, fit: 1, face: null);

_Style _style(double width, String font) {
  var name = font.trim().toLowerCase().split(RegExp(r'[\\/]')).last;
  if (name.endsWith('.shx')) name = name.substring(0, name.length - 4);
  return (width: width > 0 && width < 100 ? width : 1, fit: _shxWidth[name] ?? 1, face: _shxFace[name]);
}

/// TEXT, MTEXT y atributos ya transformados por [m]; null si no hay nada que leer.
DrawingText? _text(_Entity e, _M m, String layer, int rgb, bool inBlock, bool faithful, _Style style) {
  final mtext = e.type == 'MTEXT';
  // Desde 2018 puede venir un objeto incrustado (101) que repite códigos: no se lee.
  final end = e.data.indexWhere((p) => p.code == 101);
  final own = end < 0 ? e : _Entity(e.type, e.data.all, e.data.from, e.data.from + end);
  final attr = e.type == 'ATTRIB' || e.type == 'ATTDEF';
  final flags = attr ? own.firstInt(70) ?? 0 : 0;
  if ((flags & 1) != 0) return null; // atributo invisible
  // La definición dentro de un bloque solo se ve si es constante (el valor llega en el ATTRIB).
  if (e.type == 'ATTDEF' && inBlock && (flags & 2) == 0) return null;
  // Un ATTDEF suelto enseña su etiqueta (2), no su valor por defecto.
  final raw = e.type == 'ATTDEF' && !inBlock
      ? own.firstRaw(2) ?? ''
      : [
          // MTEXT largo: trozos de 250 en el grupo 3 y el final en el 1.
          for (final p in own.data)
            if (p.code == 1 || (mtext && p.code == 3)) p.value,
        ].join();
  final height = own.first(40) ?? 2.5;
  final indents = <double>[];
  var text = mtext ? mtextPlain(raw, indents: indents, charHeight: height) : dxfPlainText(raw);
  if (text.trim().isEmpty) return null;
  var x = own.first(10), y = own.first(20);
  if (x == null || y == null) return null;
  final x1 = own.first(11), y1 = own.first(21);
  var angle = (own.first(50) ?? 0) * math.pi / 180;
  var alignX = 0;
  var alignY = TextAnchor.baseline;
  if (mtext) {
    final n = (own.firstInt(71) ?? 1).clamp(1, 9) - 1;
    alignX = n % 3;
    alignY = const [TextAnchor.top, TextAnchor.middle, TextAnchor.bottom][n ~/ 3];
    if (x1 != null && y1 != null) angle = math.atan2(y1, x1);
  } else {
    final h = own.firstInt(72) ?? 0;
    final v = own.firstInt(attr ? 74 : 73) ?? 0;
    if ((h != 0 || v != 0) && x1 != null && y1 != null) {
      if (h == 3 || h == 5) {
        // Alineado y ajustado: entre los puntos 10 y 11.
        angle = math.atan2(y1 - y, x1 - x);
      } else {
        x = x1;
        y = y1;
        alignX = h == 1 || h == 4 ? 1 : (h == 2 ? 2 : 0);
        alignY = h == 4 ? TextAnchor.middle : TextAnchor.values[v.clamp(0, 3)];
      }
    }
  }
  // En un párrafo la anchura es la de su estilo, salvo que el texto fije otra desde el
  // principio; un TEXT guarda la suya.
  var width = mtext ? style.width : own.first(41) ?? 1.0;
  final w = mtext ? _widthCode.firstMatch(raw) : null;
  if (w != null && mtextPlain(raw.substring(0, w.start)).trim().isEmpty) {
    width = double.tryParse(w[1]!) ?? 1;
  }
  if (width <= 0) width = 1;
  // La compensación es de las letras latinas: las ideográficas van en otra fuente.
  final ideographs = text.runes.any((r) => r >= 0x2E80);
  final fit = ideographs ? 1.0 : style.fit;
  var face = ideographs ? null : style.face;
  if (face?.family == 'dovexa_simplex' && !text.runes.every(_inSimplex)) face = null;
  // Sangrías de un párrafo anclado a la izquierda (así centran muchos cajetines): la común
  // mueve el punto y lo que cada renglón tenga de más se rellena con espacios.
  var shift = 0.0;
  if (mtext && alignX == 0 && height > 0 && indents.any((v) => v != 0)) {
    final lines = text.split('\n');
    // Un salto escrito como carácter (\U+000A) no trae sangría propia: vale la última.
    double indent(int i) => indents[math.min(i, indents.length - 1)];
    shift = [for (var i = 0; i < lines.length; i++) if (lines[i].trim().isNotEmpty) indent(i)].reduce(math.min);
    // Un espacio de la letra con que se verá.
    final space = height * width * fit * (face == null ? 0.34 : face.space * face.stretch);
    text = [
      for (var i = 0; i < lines.length; i++)
        '\u00A0' * ((indent(i) - shift) / space).clamp(0, 200).round() + lines[i],
    ].join('\n');
    x += shift * math.cos(angle);
    y += shift * math.sin(angle);
  }
  // Dirección y «arriba» del texto a través de las transformaciones de bloque.
  final c = math.cos(angle), s = math.sin(angle);
  final dx = m.a * c + m.c * s, dy = m.b * c + m.d * s;
  final len = math.sqrt(dx * dx + dy * dy);
  final det = m.a * m.d - m.b * m.c;
  if (len < 1e-12 || det.abs() < 1e-18) return null;
  var rotation = math.atan2(dy, dx) * 180 / math.pi;
  if (det < 0) {
    // En un bloque reflejado el texto se sigue leyendo: se invierte el anclaje.
    if (dx < -1e-9 * len) {
      rotation += rotation > 0 ? -180 : 180;
      alignX = 2 - alignX;
    } else {
      alignY = switch (alignY) {
        TextAnchor.middle => TextAnchor.middle,
        TextAnchor.top => TextAnchor.baseline,
        _ => TextAnchor.top,
      };
    }
  }
  final tall = det.abs() / len;
  var wrap = mtext ? math.max(0.0, own.first(41) ?? 0) : 0.0;
  if (shift > 0 && wrap > shift) wrap -= shift;
  return DrawingText(
    m.tx(x, y),
    m.ty(x, y),
    height * tall,
    rotation,
    text,
    layer: layer,
    color: _rgbOf(_screen(rgb, faithful)),
    alignX: alignX,
    alignY: alignY,
    wrapWidth: wrap * len,
    widthFactor: width * fit * len / tall,
    capHeight: true,
    multiline: mtext,
    face: face,
  );
}

class _Block {
  _Block(this.name);
  final String name;
  double bx = 0, by = 0;
  final List<_Entity> entities = [];
}

class _Layer {
  _Layer(this.name, this.color, this.off, this.frozen, [this.rgb, this.line = '', this.weight = -3]);
  final String line; // su tipo de línea, en mayúsculas
  final int weight; // su grosor en centésimas de mm (370); negativo: el de serie
  final String name;
  final int color;
  final bool off, frozen;
  bool get hidden => off || frozen;
  final int? rgb; // color verdadero (420)
}

/// Objetos cuyas coordenadas dependen de su dirección de extrusión (grupo 230).
const _ownCoordinates = {
  'CIRCLE', 'ARC', 'LWPOLYLINE', 'POLYLINE', 'TEXT', 'ATTRIB', 'ATTDEF', 'INSERT', 'SOLID', 'TRACE', 'HATCH', //
};

/// Matriz afín 2D: x' = a x + c y + e ; y' = b x + d y + f
class _M {
  const _M(this.a, this.b, this.c, this.d, this.e, this.f);
  static const identity = _M(1, 0, 0, 1, 0, 0);
  final double a, b, c, d, e, f;
  _M mul(_M o) => _M(
    a * o.a + c * o.b,
    b * o.a + d * o.b,
    a * o.c + c * o.d,
    b * o.c + d * o.d,
    a * o.e + c * o.f + e,
    b * o.e + d * o.f + f,
  );
  double tx(double x, double y) => a * x + c * y + e;
  double ty(double x, double y) => b * x + d * y + f;
  double get scale => math.sqrt((a * a + b * b + c * c + d * d) / 2);
}

class _Sheet {
  _Sheet(this.name, this.paper, this.paperDashes);
  final String name;
  final int paper;
  final bool paperDashes; // los trazos discontinuos se miden en el papel (PSLTSCALE)
  final List<_Entity> entities = [];
  final List<_View> views = [];
  bool sawPaper = false;
}

/// Ventana gráfica: su sitio en la hoja y cómo se pasa del modelo a ella.
class _View {
  _View(this.entity);
  final _Entity entity;

  double _v(int code) => entity.first(code) ?? 0;
  int get _status => entity.firstInt(90) ?? 0;
  bool get off => _status & 0x20000 != 0;

  /// Recorte no rectangular.
  bool get shaped => _status & 0x10000 != 0;
  double get scale => _v(41) / _v(45);

  late final Box box = (_v(10) - _v(40) / 2, _v(20) - _v(41) / 2, _v(10) + _v(40) / 2, _v(20) + _v(41) / 2);

  /// Solo vistas en planta y con sus datos (antes de 2000 el DWG no siempre los trae).
  late final bool drawable = () {
    final up = _v(36);
    return _v(40) > 0 &&
        _v(41) > 0 &&
        _v(45) > 0 &&
        up > 0 &&
        _v(16).abs() <= up * 1e-6 &&
        _v(26).abs() <= up * 1e-6 &&
        [scale, box.$1, box.$2, box.$3, box.$4, _v(12), _v(22), _v(17), _v(27), _v(51)].every((v) => v.isFinite) &&
        scale > 0;
  }();

  _M get toPaper {
    // hoja = centro + escala · (giro·(modelo − objetivo) − centro de la vista)
    final t = _v(51) * math.pi / 180, s = scale;
    final c = math.cos(t) * s, n = math.sin(t) * s;
    final tx = _v(17), ty = _v(27);
    return _M(c, n, -n, c, _v(10) - s * _v(12) - (c * tx - n * ty), _v(20) - s * _v(22) - (n * tx + c * ty));
  }

  late final Set<String> frozen = {
    for (final p in entity.data)
      if (p.code == 3) p.value.trim(),
  };
}

/// El texto puede asomar por la ventana (a ojo por exceso: lo que sobre se recorta al pintar).
bool _touches(DrawingText t, Box r) {
  final lines = '\n'.allMatches(t.text).length + 1 + (t.wrapWidth > 0 ? t.approxWidth ~/ t.wrapWidth : 0);
  final reach = math.max(t.approxWidth, t.wrapWidth) + t.emHeight * 1.5 * lines;
  return inBox(r, t.x, t.y, reach);
}

/// Un sombreado a rayas pendiente de saber si caben.
class _Hatch {
  _Hatch(this.layer, this.gate, this.clip, this.rgb, this.at, this.level, this.weight, this.loops, this.contour);
  final String layer, gate;
  final Box? clip;
  final int rgb, at; // [at]: sitio de su tono entre los rellenos, si acaba sin rayas
  final int level; // ver [LineGroup.level]
  final int weight; // ver [LineGroup.weight]
  final List<Float64List> loops;
  final List<List<double>> contour;
  Float64List? strokes; // null: sin rayas
  var tone = _toneAlpha; // el de su relleno si se queda sin ellas
}

class _Builder {
  _Builder(this.faithful) : geo = faithful ? PlanBuilder() : null;
  final bool faithful;
  final PlanBuilder? geo; // solo en planos
  String block = ''; // bloque insertado que se está dibujando
  bool inDimension = false; // la cota entera es un solo objeto
  /// Por [_key]. Por extremo: x, y y dónde está su color en [palette]; un plano grande son
  /// millones de extremos y la z y el color repetido se ponen al final.
  final Map<String, Doubles> perLayer = {};
  final List<double> palette = []; // r, g, b de 0 a 1
  final Map<int, int> _colorAt = {};
  // Lo del trazo anterior: casi siempre se repite.
  Map<String, Doubles>? _intoMap;
  Doubles? _into;
  var _intoLayer = '', _intoGate = '';
  var _rgb = -1, _color = 0.0;
  var _intoLevel = 0, _intoWeight = 0;
  int level = 0; // máscaras dibujadas hasta ahora (ver [LineGroup.level])
  int weight = 0; // clase de grosor de lo que se está dibujando (ver [LineGroup.weight])
  String gate = ''; // el del objeto que se está dibujando
  Box? clip; // ventana gráfica por la que se dibuja
  final List<DrawingText> texts = [];
  double tol = 0.01;

  /// Trazos y huecos (negativos), ya a escala, de la línea discontinua que se está dibujando;
  /// null: continua. Solo en planos: en un DXF cada trozo contaría como un corte.
  List<double>? dash;
  var _dashes = 0;
  final Map<String, Doubles> perLayerDash = {}, perLayerWhole = {}; // los trazos y sus líneas enteras

  bool get empty => perLayer.isEmpty && perLayerDash.isEmpty;

  /// Rellenos y puntos de un plano.
  final List<DrawingFill> fills = [];
  var _fillValues = 0, hatchOutlines = 0;
  final List<_Hatch> hatches = []; // en el orden del dibujo
  final List<_Hatch> _lightest = []; // las que de momento caben, de menos a más rayas
  var _hatchStrokes = 0, _hatchFull = false;

  /// Mientras no es null, apunta los trozos de un contorno de sombreado en vez de dibujarlos.
  List<List<double>>? trace;

  void fill(String layer, int rgb, List<Float64List> loops, [int alpha = 255]) {
    if (loops.isEmpty || _fillValues > _maxFillValues) return;
    var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    var values = 0;
    for (final l in loops) {
      values += l.length;
      for (var k = 0; k + 1 < l.length; k += 2) {
        if (!l[k].isFinite || !l[k + 1].isFinite) return;
        x0 = math.min(x0, l[k]);
        x1 = math.max(x1, l[k]);
        y0 = math.min(y0, l[k + 1]);
        y1 = math.max(y1, l[k + 1]);
      }
    }
    final window = clip;
    if (window != null && (x1 < window.$1 || x0 > window.$3 || y1 < window.$2 || y0 > window.$4)) return;
    _fillValues += values;
    fills.add(DrawingFill(layer, gate, _rgbOf(_screen(rgb, true)), loops, window)..alpha = alpha);
  }

  /// Una máscara: tapa lo dibujado hasta ahora. False si no cabe.
  bool mask(String layer, Float64List loop) {
    if (level >= _maxMasks) return false;
    var pts = [for (var i = 0; i + 1 < loop.length; i += 2) (loop[i], loop[i + 1])];
    final window = clip;
    if (window != null) pts = clipPolygon(window, pts);
    if (pts.length < 3) return true;
    final n = fills.length;
    fill(layer, 0xFFFFFF, [Float64List.fromList([for (final (x, y) in pts) ...[x, y]])]);
    if (fills.length > n) {
      fills.last.mask = true;
      level++;
    }
    return true;
  }

  /// Apunta un sombreado a rayas; se dibuja al final (ver [drawHatches]). Si no caben todos, se
  /// quedan sin ellas los de más rayas, para que unos pocos tupidísimos no se lo lleven todo.
  /// [contour] es lo que se exporta en su lugar, o lo que se ve si se queda sin rayas.
  void hatch(String layer, int rgb, List<HatchLine> defs, List<Float64List> loops, List<List<double>> contour, _M m) {
    if (contour.isEmpty) return;
    final window = clip;
    if (window != null) {
      var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
      for (final p in contour) {
        for (var i = 0; i + 1 < p.length; i += 2) {
          x0 = math.min(x0, p[i]);
          x1 = math.max(x1, p[i]);
          y0 = math.min(y0, p[i + 1]);
          y1 = math.max(y1, p[i + 1]);
        }
      }
      if (x1 < window.$1 || x0 > window.$3 || y1 < window.$2 || y0 > window.$4) return;
    }
    final h = _Hatch(layer, gate, window, rgb, fills.length, level, weight, loops, contour);
    hatches.add(h);
    if (defs.isEmpty) return;
    final transform = [m.a, m.b, m.c, m.d, m.e, m.f];
    if (denseHatch(defs, loops, transform)) h.tone = _denseAlpha;
    // Lleno el cupo, no se calcula entero lo que no va a caber.
    final most = _hatchFull ? _lightest.last.strokes!.length ~/ 4 : maxHatchSegments;
    final strokes = hatchLines(defs, loops, transform, most);
    if (strokes == null || strokes.isEmpty) return;
    h.strokes = Float64List.fromList(strokes);
    var at = _lightest.length;
    while (at > 0 && _lightest[at - 1].strokes!.length > strokes.length) {
      at--;
    }
    _lightest.insert(at, h);
    _hatchStrokes += strokes.length ~/ 4;
    while (_hatchStrokes > _maxHatchStrokes) {
      final heavy = _lightest.removeLast();
      _hatchStrokes -= heavy.strokes!.length ~/ 4;
      heavy.strokes = null;
      _hatchFull = true;
    }
  }

  /// Dibuja los sombreados apuntados: sus rayas, o su contorno y un tono. En [missingAt] quedan
  /// los sitios de los que se han quedado sin rayas.
  void drawHatches(Map<String, List<(double, double)>> missingAt) {
    final last = level;
    dash = null;
    for (final h in hatches) {
      final s = h.strokes;
      if (s == null) continue;
      gate = h.gate;
      clip = h.clip;
      level = h.level;
      weight = h.weight;
      for (var i = 0; i + 3 < s.length; i += 4) {
        _stroke(perLayerDash, h.layer, h.rgb, s[i], s[i + 1], s[i + 2], s[i + 3]);
      }
      perLayerWhole.putIfAbsent(_key(h.layer, h.gate, h.level, h.weight), Doubles.new);
      for (final p in h.contour) {
        for (var i = 0; i + 3 < p.length; i += 2) {
          _stroke(perLayerWhole, h.layer, h.rgb, p[i], p[i + 1], p[i + 2], p[i + 3]);
        }
      }
    }
    // Del último al primero, para que cada tono caiga en su sitio entre los rellenos.
    for (final h in hatches.reversed) {
      if (h.strokes != null) continue;
      gate = h.gate;
      clip = h.clip;
      level = h.level;
      weight = h.weight;
      for (final p in h.contour) {
        polyline(h.layer, h.rgb, p, record: false);
      }
      final n = fills.length;
      fill(h.layer, h.rgb, h.loops, h.tone); // un tono dice que ahí hay un sombreado
      if (fills.length > n) fills.insert(h.at, fills.removeLast());
      hatchOutlines++;
      final at = missingAt.putIfAbsent('HATCH', () => []);
      final x = h.contour.first[0], y = h.contour.first[1];
      if (at.length < 200 && x.isFinite && y.isFinite && (clip == null || inBox(clip!, x, y))) at.add((x, y));
    }
    gate = '';
    clip = null;
    level = last;
    weight = 0;
    hatches.clear();
  }

  void segment(
    String layer,
    int rgb,
    double x0,
    double y0,
    double x1,
    double y1, {
    bool record = true,
  }) {
    if (record) geo?.line(x0, y0, x1, y1);
    if (trace != null) {
      trace!.add([x0, y0, x1, y1]);
      return;
    }
    if (dash != null && _dashed(layer, rgb, [x0, y0, x1, y1])) return;
    _stroke(perLayer, layer, rgb, x0, y0, x1, y1);
  }

  void _stroke(Map<String, Doubles> into, String layer, int rgb, double x0, double y0, double x1, double y1) {
    final window = clip;
    if (window != null) {
      final c = clipLine(window, x0, y0, x1, y1);
      if (c == null) return;
      (x0, y0, x1, y1) = c;
    }
    if (!identical(into, _intoMap) ||
        layer != _intoLayer ||
        gate != _intoGate ||
        level != _intoLevel ||
        weight != _intoWeight) {
      final key = _key(_intoLayer = layer, _intoGate = gate, _intoLevel = level, _intoWeight = weight);
      _into = (_intoMap = into).putIfAbsent(key, Doubles.new);
    }
    if (rgb != _rgb) {
      _rgb = rgb;
      _color = _colorAt.putIfAbsent(rgb, () {
        final (r, g, b) = _screen(rgb, faithful);
        palette.addAll([r / 255, g / 255, b / 255]);
        return palette.length - 3;
      }).toDouble();
    }
    final l = _into!;
    final k = l.take(6);
    final d = l.data;
    d[k] = x0;
    d[k + 1] = y0;
    d[k + 3] = x1;
    d[k + 4] = y1;
    d[k + 2] = d[k + 5] = _color;
  }

  void polyline(
    String layer,
    int rgb,
    List<double> pts, {
    bool closed = false,
    bool record = true,
  }) {
    final path = closed && pts.length > 4 ? [...pts, pts[0], pts[1]] : pts;
    if (record) {
      for (var i = 0; i + 3 < path.length; i += 2) {
        geo?.line(path[i], path[i + 1], path[i + 2], path[i + 3]);
      }
    }
    if (trace != null) {
      trace!.add(path);
      return;
    }
    if (dash != null && _dashed(layer, rgb, path)) return;
    for (var i = 0; i + 3 < path.length; i += 2) {
      _stroke(perLayer, layer, rgb, path[i], path[i + 1], path[i + 2], path[i + 3]);
    }
  }

  /// Dibuja el camino a trazos, como AutoCAD: empieza y acaba con trazo. Si no cabe el patrón
  /// (o saldrían demasiados trozos) devuelve false y la línea se dibuja continua.
  bool _dashed(String layer, int rgb, List<double> pts) {
    final pattern = dash!;
    final lengths = [
      for (var i = 0; i + 3 < pts.length; i += 2)
        _length(pts[i + 2] - pts[i], pts[i + 3] - pts[i + 1]),
    ];
    final total = lengths.fold(0.0, (a, l) => a + l);
    final period = pattern.fold(0.0, (a, l) => a + l.abs());
    final first = math.max(pattern.first, 0.0);
    if (!(total >= period + first) || total / period > 1000 || _dashes > _maxDashes) return false;
    final n = (total - first) ~/ period;
    final shift = (total - n * period - first) / 2;
    var s = 0, from = 0.0; // tramo del camino por el que se va y lo recorrido hasta él
    for (var k = 0; k <= n; k++) {
      var at = shift + k * period;
      for (var j = 0; j < (k == n ? 1 : pattern.length); j++) {
        final p = pattern[j];
        if (p >= 0) {
          var a = at, z = at + (p > 0 ? p : period * 0.02); // un punto: un trazo diminuto
          if (first > 0 && j == 0) {
            if (k == 0) a = 0;
            if (k == n) z = total;
          }
          z = math.min(z, total);
          while (s + 1 < lengths.length && from + lengths[s] <= a) {
            from += lengths[s++];
          }
          for (var i = s, start = from; i < lengths.length && start < z; start += lengths[i++]) {
            final l = lengths[i];
            if (l <= 0) continue;
            final u = math.max(a - start, 0.0) / l, v = math.min(z - start, l) / l;
            if (v <= u) continue;
            final x = pts[i * 2], y = pts[i * 2 + 1], dx = pts[i * 2 + 2] - x, dy = pts[i * 2 + 3] - y;
            _stroke(perLayerDash, layer, rgb, x + dx * u, y + dy * u, x + dx * v, y + dy * v);
            _dashes++;
          }
        }
        at += p.abs();
      }
    }
    for (var i = 0; i + 3 < pts.length; i += 2) {
      _stroke(perLayerWhole, layer, rgb, pts[i], pts[i + 1], pts[i + 2], pts[i + 3]);
    }
    return true;
  }
}

double _length(double dx, double dy) => math.sqrt(dx * dx + dy * dy);

/// Más trozos que estos en un plano y el resto de líneas discontinuas se dibuja continuo.
const _maxDashes = 600000;

/// Topes de memoria: coordenadas de rellenos, y de rayas de sombreado, en todo el plano.
const _maxFillValues = 2000000, _maxHatchStrokes = 200000;
const _toneAlpha = 80, _denseAlpha = 200;

/// Trazos de la marca de un punto según PDMODE, en veces su tamaño (x, y…): 2 cruz, 3 aspa,
/// 4 raya hacia arriba; 32 añade un círculo y 64 un cuadrado.
List<List<double>> _pointMark(int mode) => [
  ...switch (mode & 7) {
    2 => [[-1, 0, 1, 0], [0, -1, 0, 1]],
    3 => [[-1, -1, 1, 1], [-1, 1, 1, -1]],
    4 => [[0, 0, 0, 0.5]],
    _ => const <List<double>>[],
  },
  if (mode & 64 != 0) [-0.5, -0.5, 0.5, -0.5, 0.5, 0.5, -0.5, 0.5, -0.5, -0.5],
  if (mode & 32 != 0)
    [for (var i = 0; i <= 32; i++) ...[0.5 * math.cos(i * math.pi / 16), 0.5 * math.sin(i * math.pi / 16)]],
];

/// Objetos a los que se aplica su tipo de línea.
const _dashable = {'LINE', 'CIRCLE', 'ARC', 'ELLIPSE', 'LWPOLYLINE', 'POLYLINE', 'SPLINE'};

int _segmentsFor(double radius, double sweep, double tol) {
  if (radius <= 0) return 4;
  final step = 2 * math.acos((1 - tol / radius).clamp(-1.0, 1.0));
  if (step.isNaN || step <= 0) return 64;
  // Un círculo pequeño frente al plano también tiene que verse redondo al acercarse.
  final round = (sweep.abs() * 24 / (2 * math.pi)).ceil();
  return math.max((sweep.abs() / step).ceil(), math.max(round, 4)).clamp(4, 720);
}

DxfData parseDxf(String path) =>
    parseDxfBytes(File(path).readAsBytesSync(), path.split('/').last);

/// Con [plan] (un DWG) las capas ocultas también se cargan, para poder encenderlas.
/// [sheet] elige qué presentación de un plano se muestra (-1: el modelo; null: el modelo,
/// o la primera presentación si el modelo no tiene nada).
DxfData parseDxfBytes(Uint8List bytes, String fileName, {bool plan = false, int? sheet}) {
  final head = latin1.decode(bytes.sublist(0, math.min(4000, bytes.length)));
  // R2007+ (AC1021): UTF-8.
  final modern = RegExp(r'AC10(2[1-9]|[3-9]\d)').hasMatch(head);
  if (bytes.isEmpty) throw Exception(tr('El archivo está vacío.'));
  final binary = head.startsWith('AutoCAD Binary DXF');
  // Un fragmento de entidades sin secciones (p. ej. copiado de un editor) también se abre.
  final fragment = RegExp(
    r'^\s*0\s*\n\s*(ENTITIES|LINE|LWPOLYLINE|POLYLINE|CIRCLE|ARC|SPLINE|ELLIPSE)\b',
    multiLine: true,
  ).hasMatch(head);
  if (!binary && !head.contains('SECTION') && !fragment) {
    throw Exception(
      '${tr('Este archivo no parece un DXF (no tiene secciones).')} '
      '${tr('Comprueba que no sea otro formato con la extensión cambiada.')}',
    );
  }
  final pairs = binary ? _binaryPairs(bytes) : _textPairs(bytes, modern);

  final layers = <String, _Layer>{};
  final styles = <String, _Style>{}; // estilos de texto, por nombre en mayúsculas
  final lineTypes = <String, List<double>>{}; // trazos y huecos de cada tipo de línea discontinuo
  final textedTypes = <String>{}; // los que además llevan textos o símbolos
  var lineTexts = 0;
  var ltScale = 1.0;
  var showWeights = false; // $LWDISPLAY: el autor los dejó a la vista
  final blocks = <String, _Block>{};
  final modelEntities = <_Entity>[];
  var insUnits = 0;

  var i = 0;
  String? section = fragment ? 'ENTITIES' : null;
  _Block? curBlock;
  _Entity? polyline; // POLYLINE abierto esperando VERTEX/SEQEND
  _Entity? cur;
  String? tableName;
  String? insertLayer; // la del último INSERT, para sus atributos

  void flush(List<_Entity> into) {
    if (cur == null) return;
    final e = cur!;
    cur = null;
    if (e.type == 'POLYLINE') {
      polyline = e;
      into.add(e);
    } else if (e.type == 'VERTEX' && polyline != null) {
      polyline!.children.add(e);
    } else if (e.type == 'SEQEND') {
      polyline = null;
    } else {
      if (e.type == 'INSERT') insertLayer = e.firstStr(8);
      if (e.type == 'ATTRIB') e.ownerLayer = insertLayer;
      into.add(e);
    }
  }

  while (i < pairs.length) {
    // Casi todo son los datos de un objeto: se apuntan sin llegar a armar el par.
    if ((section == 'ENTITIES' || section == 'BLOCKS') && pairs.code(i) != 0) {
      cur?.add(i);
      i++;
      continue;
    }
    final p = pairs[i];
    if (p.code == 0) {
      final v = p.value.trim();
      if (v == 'SECTION') {
        i++;
        if (i < pairs.length && pairs[i].code == 2)
          section = pairs[i].value.trim();
        i++;
        continue;
      }
      if (v == 'ENDSEC') {
        if (section == 'ENTITIES') flush(modelEntities);
        if (section == 'BLOCKS' && curBlock != null) {
          flush(curBlock.entities);
          curBlock = null;
        }
        section = null;
        i++;
        continue;
      }
      if (section == 'TABLES') {
        if (v == 'TABLE') {
          i++;
          if (i < pairs.length && pairs[i].code == 2)
            tableName = pairs[i].value.trim();
          continue;
        }
        if (v == 'LTYPE' && plan) {
          var name = '';
          final dashes = <double>[];
          i++;
          while (i < pairs.length && pairs[i].code != 0) {
            final q = pairs[i];
            if (q.code == 2) name = q.value.trim().toUpperCase();
            if (q.code == 49 && q.d.isFinite) dashes.add(q.d);
            if (q.code == 74 && (q.i & 6) != 0) textedTypes.add(name);
            i++;
          }
          // Sin huecos es una línea continua.
          if (dashes.any((d) => d < 0)) lineTypes[name] = dashes;
          continue;
        }
        if (v == 'STYLE') {
          var name = '', font = '';
          var width = 1.0;
          i++;
          while (i < pairs.length && pairs[i].code != 0) {
            final q = pairs[i];
            if (q.code == 2) name = q.value.trim().toUpperCase();
            if (q.code == 3) font = q.value;
            if (q.code == 41 && q.d.isFinite) width = q.d;
            i++;
          }
          styles[name] = _style(width, font);
          continue;
        }
        if (v == 'LAYER') {
          String name = '0';
          var color = 7, flags = 0;
          int? rgb;
          var line = '';
          var weight = -3;
          i++;
          while (i < pairs.length && pairs[i].code != 0) {
            final q = pairs[i];
            if (q.code == 370) weight = q.i;
            if (q.code == 2) name = q.value.trim();
            if (q.code == 62) color = q.i;
            if (q.code == 70) flags = q.i;
            if (q.code == 420) rgb = q.i & 0xFFFFFF;
            if (q.code == 6) line = q.value.trim().toUpperCase();
            i++;
          }
          layers[name] = _Layer(name, color.abs(), color < 0, (flags & 1) != 0, rgb, line, weight);
          continue;
        }
        i++;
        continue;
      }
      if (section == 'BLOCKS') {
        if (v == 'BLOCK') {
          if (curBlock != null) flush(curBlock.entities);
          final b = _Block('');
          i++;
          while (i < pairs.length && pairs[i].code != 0) {
            final q = pairs[i];
            if (q.code == 2 && b.name.isEmpty) {
              curBlock = _Block(q.value.trim());
              curBlock
                ..bx = 0
                ..by = 0;
            }
            if (q.code == 10 && curBlock != null) curBlock.bx = q.d;
            if (q.code == 20 && curBlock != null) curBlock.by = q.d;
            i++;
          }
          if (curBlock != null) blocks[curBlock.name] = curBlock;
          polyline = null;
          continue;
        }
        if (v == 'ENDBLK') {
          if (curBlock != null) flush(curBlock.entities);
          curBlock = null;
          i++;
          continue;
        }
        if (curBlock != null) {
          flush(curBlock.entities);
          cur = _Entity(v, pairs);
        }
        i++;
        continue;
      }
      if (section == 'ENTITIES') {
        flush(modelEntities);
        cur = _Entity(v, pairs);
        i++;
        continue;
      }
      i++;
      continue;
    }
    if (section == 'HEADER') {
      if (p.code == 9 && p.value.trim() == r'$INSUNITS' && i + 1 < pairs.length)
        insUnits = pairs[i + 1].i;
      if (p.code == 9 && p.value.trim() == r'$LTSCALE' && i + 1 < pairs.length && pairs[i + 1].d > 0)
        ltScale = pairs[i + 1].d;
      if (plan && p.code == 9 && p.value.trim() == r'$LWDISPLAY' && i + 1 < pairs.length)
        showWeights = pairs[i + 1].i != 0;
      i++;
      continue;
    }
    i++;
  }
  tableName; // sin uso: solo para legibilidad del recorrido

  // ---------- Generación de geometría ----------
  final b = _Builder(plan);
  // Tolerancia de teselado: relativa al tamaño del dibujo (se afina tras una primera pasada barata).
  var mnx = double.infinity,
      mny = double.infinity,
      mxx = -double.infinity,
      mxy = -double.infinity;
  var huge = false;
  final xs = <double>[], ys = <double>[];
  void check(_Slice data) {
    for (var k = data.from; k < data.to; k++) {
      final c = data.all.code(k);
      if ((c >= 10 && c <= 38) || (c >= 40 && c <= 43)) {
        final v = data.all.number(k);
        if (v.isNaN || v.abs() >= 1e12) huge = true;
      }
    }
  }

  void scanBounds(List<_Entity> es, {bool measure = true}) {
    for (final e in es) {
      check(e.data);
      for (final c in e.children) {
        check(c.data);
      }
      final x = e.first(10), y = e.first(20);
      if (measure && x != null && y != null && e.type != 'INSERT') {
        mnx = math.min(mnx, x);
        mxx = math.max(mxx, x);
        mny = math.min(mny, y);
        mxy = math.max(mxy, y);
        if (plan) {
          xs.add(x);
          ys.add(y);
        }
      }
    }
  }

  // Un DWG trae cada presentación detrás de su marca DVXSHEET.
  var model = modelEntities;
  final all = <_Sheet>[];
  // Plano de Inventor: cada vista del modelo dice en qué ventana se ve (331).
  final linked = <String>{
    if (plan)
      for (final e in modelEntities) ?e.firstStr(331),
  };
  if (plan) {
    final first = modelEntities.indexWhere((e) => e.type == 'DVXSHEET');
    if (first >= 0) {
      model = modelEntities.sublist(0, first);
      for (final e in modelEntities.skip(first)) {
        if (e.type == 'DVXSHEET') {
          all.add(_Sheet(e.firstStr(2) ?? '', e.firstInt(70) ?? 2, e.firstInt(71) != 0));
        } else if (e.type == 'DVXVIEWPORT') {
          // La primera ventana de cada hoja es la propia hoja.
          if (all.last.sawPaper) {
            // Una ventana invisible solo cuenta si alguna vista se ve en ella.
            if (e.firstInt(60) != 1 || linked.contains(e.firstStr(5))) all.last.views.add(_View(e));
          } else {
            all.last.sawPaper = true;
          }
        } else {
          all.last.entities.add(e);
        }
      }
    }
  }
  final sheets = [for (final p in all) if (p.entities.any((e) => e.type != 'DVXMISSING') || p.views.isNotEmpty) p];
  // En un plano de Inventor el modelo amontona las vistas: se abre la presentación.
  final wanted = sheet ?? (model.isEmpty || linked.isNotEmpty ? 0 : -1);
  final shownSheet = wanted >= 0 && wanted < sheets.length ? sheets[wanted] : null;

  scanBounds(modelEntities, measure: all.isEmpty);
  if (all.isNotEmpty) {
    scanBounds(shownSheet?.entities ?? model);
    for (final v in shownSheet?.views ?? const <_View>[]) {
      if (!v.drawable) continue;
      mnx = math.min(mnx, v.box.$1);
      mny = math.min(mny, v.box.$2);
      mxx = math.max(mxx, v.box.$3);
      mxy = math.max(mxy, v.box.$4);
    }
  }
  if (huge || !mnx.isInfinite && !((mxx - mnx).abs() < 1e12 && (mxy - mny).abs() < 1e12 && mnx.abs() < 1e12 && mny.abs() < 1e12)) {
    throw FormatException(tr('Coordenadas fuera de rango (más de un billón de unidades)'));
  }
  var diag = mnx.isInfinite
      ? 1000.0
      : math.sqrt(math.pow(mxx - mnx, 2) + math.pow(mxy - mny, 2));
  if (xs.length >= 50) {
    // Con objetos sueltos muy lejos, las curvas se afinan según el cuerpo del dibujo.
    final (x0, x1) = _trimmed(xs);
    final (y0, y1) = _trimmed(ys);
    final body = math.sqrt(math.pow(x1 - x0, 2) + math.pow(y1 - y0, 2));
    if (body > 0 && diag > body * 8) diag = body;
  }
  b.tol = math.max(diag * 1e-4, 1e-6);

  int colorOf(_Entity e, String layerName, int blockColor) {
    final tc = e.firstInt(420);
    if (tc != null) return tc & 0xFFFFFF;
    var c = e.firstInt(62);
    if (c == null || c == 256) {
      final l = layers[layerName];
      return l?.rgb ?? aciColor(l?.color ?? 7);
    }
    if (c == 0) return blockColor; // POR BLOQUE
    return aciColor(c.abs());
  }

  void arcPoints(
    List<double> out,
    double cx,
    double cy,
    double r,
    double a0,
    double a1,
    _M m,
  ) {
    var sweep = a1 - a0;
    if (sweep <= 0) sweep += 2 * math.pi;
    final n = _segmentsFor(r * m.scale, sweep, b.tol);
    for (var k = 0; k <= n; k++) {
      final a = a0 + sweep * k / n;
      final x = cx + r * math.cos(a), y = cy + r * math.sin(a);
      out
        ..add(m.tx(x, y))
        ..add(m.ty(x, y));
    }
  }

  // Arco exacto si el bloque no deforma el círculo; si lo deforma, cuerdas.
  void arcGeometry(List<double> pts, double cx, double cy, double r, double a0, double sweep, _M m) {
    final g = b.geo;
    if (g == null) return;
    final u = m.a * m.a + m.b * m.b, v = m.c * m.c + m.d * m.d;
    if ((u - v).abs() <= 1e-9 * (u + v) && (m.a * m.c + m.b * m.d).abs() <= 1e-9 * (u + v)) {
      final c = math.cos(a0), s = math.sin(a0);
      final start = math.atan2(m.b * c + m.d * s, m.a * c + m.c * s);
      final mirrored = m.a * m.d - m.b * m.c < 0;
      g.arc(m.tx(cx, cy), m.ty(cx, cy), r * math.sqrt(u), start, mirrored ? -sweep : sweep);
    } else {
      g.curve(pts);
      g.centre(m.tx(cx, cy), m.ty(cx, cy));
    }
  }

  // De [a0] a [a1] en sentido antihorario; [backwards]: el contorno lo recorre al revés.
  void drawArc(String layer, int rgb, double cx, double cy, double r, double a0, double a1, _M m, {bool backwards = false}) {
    final out = <double>[];
    arcPoints(out, cx, cy, r, a0, a1, m);
    b.polyline(layer, rgb, out, record: false);
    var sweep = a1 - a0;
    if (sweep <= 0) sweep += 2 * math.pi;
    arcGeometry(out, cx, cy, r, backwards ? a0 + sweep : a0, backwards ? -sweep : sweep, m);
  }

  void drawCurve(String layer, int rgb, List<double> pts) {
    b.polyline(layer, rgb, pts, record: false);
    b.geo?.curve(pts);
  }

  void bulgeSegment(
    List<double> out,
    double x0,
    double y0,
    double x1,
    double y1,
    double bulge,
    _M m,
  ) {
    if (bulge.abs() < 1e-9) {
      out
        ..add(m.tx(x1, y1))
        ..add(m.ty(x1, y1));
      b.geo?.line(m.tx(x0, y0), m.ty(x0, y0), m.tx(x1, y1), m.ty(x1, y1));
      return;
    }
    final theta = 4 * math.atan(bulge); // ángulo incluido con signo
    final dx = x1 - x0, dy = y1 - y0;
    final chord = math.sqrt(dx * dx + dy * dy);
    if (chord < 1e-12) return;
    final r = chord / (2 * math.sin(theta.abs() / 2));
    final mx = (x0 + x1) / 2, my = (y0 + y1) / 2;
    final h =
        r * math.cos(theta / 2); // distancia del centro a la cuerda (con signo)
    final nx = -dy / chord, ny = dx / chord;
    final cx =
        mx +
        nx *
            h *
            (theta > 0 ? 1 : 1) *
            (bulge > 0 ? 1 : -1) *
            (bulge > 0 ? 1 : 1);
    final cy = my + ny * h * (bulge > 0 ? 1 : -1);
    final a0 = math.atan2(y0 - cy, x0 - cx);
    final from = out.length - 2;
    final n = _segmentsFor(r * m.scale, theta, b.tol);
    for (var k = 1; k <= n; k++) {
      final a = a0 + theta * k / n;
      final x = cx + r.abs() * math.cos(a), y = cy + r.abs() * math.sin(a);
      out
        ..add(m.tx(x, y))
        ..add(m.ty(x, y));
    }
    if (b.geo != null) arcGeometry(out.sublist(from), cx, cy, r.abs(), a0, theta, m);
  }

  void spline(_Entity e, String layer, int rgb, _M m) {
    final deg = e.firstInt(71) ?? 3;
    final knots = <double>[];
    final ctrl = <List<double>>[];
    final fit = <List<double>>[];
    final weights = <double>[];
    double? px;
    var mode = 0;
    final data = e.data;
    for (var i = 0; i < data.length; i++) {
      switch (data.code(i)) {
        case 40:
          knots.add(data.number(i));
        case 41:
          weights.add(data.number(i));
        case 10:
          px = data.number(i);
          mode = 10;
        case 20:
          if (px != null && mode == 10) ctrl.add([px, data.number(i)]);
          px = null;
        case 11:
          px = data.number(i);
          mode = 11;
        case 21:
          if (px != null && mode == 11) fit.add([px, data.number(i)]);
          px = null;
      }
    }
    final out = <double>[];
    final sampled = _bsplinePoints(deg, knots, ctrl, weights);
    if (sampled != null) {
      for (var q = 0; q + 1 < sampled.length; q += 2) {
        out
          ..add(m.tx(sampled[q], sampled[q + 1]))
          ..add(m.ty(sampled[q], sampled[q + 1]));
      }
    } else {
      List<double>? tangent(int x, int y) {
        final tx = e.first(x), ty = e.first(y);
        return tx == null || ty == null || (tx == 0 && ty == 0) ? null : [tx, ty];
      }

      final pts = fit.length > 2
          ? _fitSplinePoints(fit, tangent(12, 22), tangent(13, 23), ((e.firstInt(70) ?? 0) & 1) != 0)
          : fit.isNotEmpty
          ? fit
          : ctrl;
      for (final p in pts) {
        out
          ..add(m.tx(p[0], p[1]))
          ..add(m.ty(p[0], p[1]));
      }
    }
    drawCurve(layer, rgb, out);
  }

  final missingAt = <String, List<(double, double)>>{};
  var viewFrozen = const <String>{}; // capas congeladas en la ventana por la que se dibuja
  var viewDashScale = 1.0; // lo que la ventana escala los trazos discontinuos
  var blockLine = ''; // tipo de línea «por bloque»: el de la inserción o cota que se dibuja
  var blockWeight = -3; // y su grosor

  // [frozen]: capas congeladas de las inserciones que contienen el objeto.
  final droppedHidden = <String>{};
  var pointsSkipped = 0;
  void emit(_Entity e, _M m, String blockLayer, int blockColor, int depth, [Set<String> frozen = const {}]) {
    if (depth > 12) return;
    // Objeto que el lector de DWG no dibuja: solo se apunta dónde está.
    if (e.type == 'DVXMISSING') {
      final kind = e.firstStr(2), x = e.first(10), y = e.first(20);
      if (plan && kind != null && x != null && y != null) {
        final at = missingAt.putIfAbsent(kind, () => []);
        final px = m.tx(x, y), py = m.ty(x, y);
        if (at.length < 200 && px.isFinite && py.isFinite && (b.clip == null || inBox(b.clip!, px, py))) at.add((px, py));
      }
      return;
    }
    // Oculto: p. ej. los otros estados de un bloque dinámico.
    if (e.firstInt(60) == 1) return;
    var layer = e.firstStr(8) ?? '0';
    // Un atributo en la capa 0 va con la de su INSERT (y se apaga con ella).
    if (layer == '0') layer = e.ownerLayer ?? '0';
    if (layer == '0' && blockLayer != '0') layer = blockLayer;
    final lay = layers[layer];
    if (!plan && lay != null && lay.hidden) {
      droppedHidden.add(layer);
      return;
    }
    // Congelada solo en esta ventana: ahí no existe (ni lo que cuelgue de un bloque en ella).
    if (viewFrozen.contains(layer) || viewFrozen.contains(e.ownerLayer)) return;
    if (plan) {
      // Un atributo se oculta también con la capa congelada de su inserción.
      final owner = e.ownerLayer;
      if (owner != null && (layers[owner]?.frozen ?? false)) frozen = {...frozen, owner};
      b.gate = frozen.isEmpty ? '' : ([...frozen.where((n) => n != layer)]..sort()).join('\n');
    }
    if (b.geo != null && !b.inDimension && e.type != 'INSERT') {
      b.geo!.begin(
        PlanObject(
          e.type,
          layer,
          b.gate,
          block: b.block,
          dim: e.type != 'DIMENSION'
              ? null
              : PlanDim(
                  (e.firstInt(70) ?? 0) & 7,
                  e.first(42) ?? 0,
                  e.first(144) ?? 1,
                  mtextPlain(e.firstRaw(1) ?? ''),
                ),
        ),
      );
    }
    // Lo que cuelga de un bloque insertado en una capa congelada no se ve aunque esté en otra.
    final inner = plan && (lay?.frozen ?? false) ? {...frozen, layer} : frozen;
    final rgb = colorOf(e, layer, blockColor);
    final line = switch (e.firstStr(6)?.trim().toUpperCase()) {
      null || 'BYLAYER' => lay?.line ?? '',
      'BYBLOCK' => blockLine,
      final own => own,
    };
    final thick = switch (e.firstInt(370)) {
      null || -1 => lay?.weight ?? -3,
      -2 => blockWeight,
      final own => own,
    };
    b.weight = showWeights ? _weightClass(thick) : 0;
    // La escala del bloque no estira los trazos; la del dibujo y la del objeto, sí.
    final pattern = _dashable.contains(e.type) ? lineTypes[line] : null;
    if (_dashable.contains(e.type) && textedTypes.contains(line)) lineTexts++;
    final k = ltScale * (e.first(48) ?? 1) * viewDashScale;
    b.dash = pattern == null || !(k > 0) ? null : [for (final d in pattern) d * k];
    // Extrusión hacia -Z: las coordenadas propias del objeto van reflejadas en X.
    final flipped = (e.first(230) ?? 1) < 0;
    if (flipped &&
        _ownCoordinates.contains(e.type) &&
        (e.type != 'POLYLINE' || ((e.firstInt(70) ?? 0) & 8) == 0)) {
      m = m.mul(const _M(-1, 0, 0, 1, 0, 0));
    }
    switch (e.type) {
      case 'LINE' || '3DLINE':
        final x0 = e.first(10) ?? 0,
            y0 = e.first(20) ?? 0,
            x1 = e.first(11) ?? 0,
            y1 = e.first(21) ?? 0;
        b.segment(
          layer,
          rgb,
          m.tx(x0, y0),
          m.ty(x0, y0),
          m.tx(x1, y1),
          m.ty(x1, y1),
        );
      case 'CIRCLE':
        drawArc(layer, rgb, e.first(10) ?? 0, e.first(20) ?? 0, e.first(40) ?? 0, 0, 2 * math.pi, m);
      case 'ARC':
        drawArc(
          layer,
          rgb,
          e.first(10) ?? 0,
          e.first(20) ?? 0,
          e.first(40) ?? 0,
          (e.first(50) ?? 0) * math.pi / 180,
          (e.first(51) ?? 360) * math.pi / 180,
          m,
        );
      case 'ELLIPSE':
        final cx = e.first(10) ?? 0, cy = e.first(20) ?? 0;
        final ax = e.first(11) ?? 1, ay = e.first(21) ?? 0;
        // En una elipse (coordenadas generales) la extrusión -Z solo invierte el giro.
        final ratio = (flipped ? -1 : 1) * (e.first(40) ?? 1);
        final t0 = e.first(41) ?? 0, t1 = e.first(42) ?? 2 * math.pi;
        var sweep = t1 - t0;
        if (sweep <= 0) sweep += 2 * math.pi;
        final rMaj = math.sqrt(ax * ax + ay * ay);
        final n = _segmentsFor(rMaj * m.scale, sweep, b.tol);
        final out = <double>[];
        for (var k = 0; k <= n; k++) {
          final t = t0 + sweep * k / n;
          final x = cx + ax * math.cos(t) - ay * ratio * math.sin(t);
          final y = cy + ay * math.cos(t) + ax * ratio * math.sin(t);
          out
            ..add(m.tx(x, y))
            ..add(m.ty(x, y));
        }
        drawCurve(layer, rgb, out);
        b.geo?.centre(m.tx(cx, cy), m.ty(cx, cy));
      case 'LWPOLYLINE':
        final closed = ((e.firstInt(70) ?? 0) & 1) != 0;
        final xs = <double>[], ys = <double>[], bulges = <double>[];
        final all = e.first(43) ?? 0;
        final widths = <(double, double)>[];
        double? cx;
        final data = e.data;
        for (var i = 0; i < data.length; i++) {
          final code = data.code(i);
          if (code == 10) {
            cx = data.number(i);
          } else if (code == 20 && cx != null) {
            xs.add(cx);
            ys.add(data.number(i));
            bulges.add(0);
            widths.add((all, all));
            cx = null;
          } else if (code == 42 && bulges.isNotEmpty) {
            bulges[bulges.length - 1] = data.number(i);
          } else if (code == 40 && widths.isNotEmpty) {
            widths.last = (data.number(i), widths.last.$2);
          } else if (code == 41 && widths.isNotEmpty) {
            widths.last = (widths.last.$1, data.number(i));
          }
        }
        final each = b.dash != null && ((e.firstInt(70) ?? 0) & 128) == 0;
        _vertexPath(b, layer, rgb, xs, ys, bulges, closed, m, bulgeSegment, eachSide: each, widths: plan ? widths : null);
      case 'POLYLINE':
        final flags = e.firstInt(70) ?? 0;
        if ((flags & 16) != 0 || (flags & 64) != 0)
          return; // malla 3D: no se dibuja en 2D
        final closed = (flags & 1) != 0;
        final xs = <double>[], ys = <double>[], bulges = <double>[];
        final widths = <(double, double)>[];
        for (final v in e.children) {
          if (((v.firstInt(70) ?? 0) & 16) != 0)
            continue; // vértice de ajuste de spline
          xs.add(v.first(10) ?? 0);
          ys.add(v.first(20) ?? 0);
          bulges.add(v.first(42) ?? 0);
          widths.add((v.first(40) ?? e.first(40) ?? 0, v.first(41) ?? e.first(41) ?? 0));
        }
        final each = b.dash != null && (flags & 128) == 0;
        _vertexPath(b, layer, rgb, xs, ys, bulges, closed, m, bulgeSegment, eachSide: each, widths: plan ? widths : null);
      case 'SPLINE':
        spline(e, layer, rgb, m);
      case 'WIPEOUT' when plan:
        // Contorno en píxeles de una imagen sin imagen: esquina (10), lados de un píxel (11, 12),
        // tamaño (13) y vértices (14); dos vértices son un rectángulo.
        final ux = e.first(11) ?? 0, uy = e.first(21) ?? 0, vx = e.first(12) ?? 0, vy = e.first(22) ?? 0;
        final tall = e.first(23) ?? 0;
        final us = [for (final p in e.data) if (p.code == 14) p.d];
        final vs = [for (final p in e.data) if (p.code == 24) p.d];
        var corners = [for (var i = 0; i < math.min(us.length, vs.length); i++) (us[i], vs[i])];
        if (corners.length == 2) {
          final [(ax, ay), (cx, cy)] = corners;
          corners = [(ax, ay), (cx, ay), (cx, cy), (ax, cy)];
        }
        final ox = (e.first(10) ?? 0) + (ux - vx) / 2, oy = (e.first(20) ?? 0) + (uy - vy) / 2;
        final loop = Float64List(corners.length * 2);
        for (var i = 0; i < corners.length; i++) {
          final (px, py) = corners[i];
          final x = ox + ux * px + vx * (tall - py), y = oy + uy * px + vy * (tall - py);
          loop[2 * i] = m.tx(x, y);
          loop[2 * i + 1] = m.ty(x, y);
        }
        if (corners.length < 3 || !b.mask(layer, loop)) {
          final x = m.tx(e.first(10) ?? 0, e.first(20) ?? 0), y = m.ty(e.first(10) ?? 0, e.first(20) ?? 0);
          missingAt.putIfAbsent('WIPEOUT', () => []).add((x, y));
        }
      case 'SOLID' || 'TRACE' || '3DFACE':
        final pts = <double>[];
        for (final (cx, cy) in [(10, 20), (11, 21), (12, 22), (13, 23)]) {
          final x = e.first(cx), y = e.first(cy);
          if (x != null && y != null)
            pts
              ..add(m.tx(x, y))
              ..add(m.ty(x, y));
        }
        if (e.type != '3DFACE' && pts.length >= 8) {
          // SOLID y TRACE guardan el orden 1,2,4,3
          final t = [
            pts[0],
            pts[1],
            pts[2],
            pts[3],
            pts[6],
            pts[7],
            pts[4],
            pts[5],
          ];
          b.polyline(layer, rgb, t, closed: true);
          if (plan) b.fill(layer, rgb, [Float64List.fromList(t)]);
        } else {
          b.polyline(layer, rgb, pts, closed: true);
          if (plan && e.type != '3DFACE' && pts.length >= 6) b.fill(layer, rgb, [Float64List.fromList(pts)]);
        }
      case 'POINT':
        final x = e.first(10), y = e.first(20);
        if (x == null || y == null) return;
        if (!plan) {
          if (layer.toUpperCase() != 'DEFPOINTS') pointsSkipped++;
          return;
        }
        final px = m.tx(x, y), py = m.ty(x, y);
        if (b.clip != null && !inBox(b.clip!, px, py)) return;
        b.geo?.centre(px, py);
        // El intermedio de un DWG lleva el modo y el tamaño de la marca (PDMODE, PDSIZE).
        final mode = e.firstInt(70) ?? 0, size = e.first(40) ?? 0;
        if (mode & 7 != 1) b.fill(layer, rgb, [Float64List.fromList([px, py])]);
        if (size <= 0) return;
        b.dash = null; // las marcas son siempre de trazo continuo
        final turn = -(e.first(50) ?? 0) * math.pi / 180;
        final c = size * math.cos(turn), s = size * math.sin(turn);
        for (final p in _pointMark(mode)) {
          b.polyline(layer, rgb, [
            for (var i = 0; i < p.length; i += 2) ...[
              m.tx(x + c * p[i] - s * p[i + 1], y + s * p[i] + c * p[i + 1]),
              m.ty(x + c * p[i] - s * p[i + 1], y + s * p[i] + c * p[i + 1]),
            ],
          ], record: false);
        }
      case 'DIMENSION':
        // La cota guarda su dibujo en un bloque anónimo (*D1…), que se inserta en el punto 12
        // (cero salvo en cotas copiadas o continuadas).
        final bn = e.firstStr(2);
        final blk = bn == null ? null : blocks[bn];
        if (blk != null) {
          final at = m.mul(_M(1, 0, 0, 1, e.first(12) ?? 0, e.first(22) ?? 0));
          b.inDimension = true;
          final around = blockLine;
          blockLine = line;
          final aroundWeight = blockWeight;
          blockWeight = thick;
          for (final be in blk.entities) {
            emit(be, at, layer, rgb, depth + 1, inner);
          }
          blockLine = around;
          blockWeight = aroundWeight;
          b.inDimension = false;
        }
      case 'HATCH':
        // Se dibuja el contorno de cada trayecto del relleno (líneas, arcos y polilíneas).
        // Los contornos del relleno van a una capa propia para no contarlos dos veces al cortar.
        // En un plano no se corta nada: cada cosa se queda en su capa.
        final hl = plan ? layer : tr('{l} (relleno)', {'l': layer});
        final d = e.data;
        var i = 0;
        while (i < d.length && d.code(i) != 91) {
          i++;
        }
        if (i >= d.length) return;
        final paths = d[i].i;
        i++;
        double num(int code) {
          // Siguiente valor con ese código, sin pasar de un código de borde (72/92/97).
          while (i < d.length) {
            if (d.code(i++) == code) return d.number(i - 1);
          }
          return 0;
        }

        // En un plano se apunta cada contorno y al final se decide qué se dibuja.
        final contours = <(int, List<List<double>>)>[];
        for (var pth = 0; pth < paths && i < d.length; pth++) {
          while (i < d.length && d.code(i) != 92) {
            i++;
          }
          if (i >= d.length) break;
          final flags = d[i].i;
          i++;
          contours.add((flags, b.trace = []));
          if ((flags & 2) != 0) {
            final hasBulge = num(72) != 0;
            final closed = num(73) != 0;
            final n = num(93).round();
            final xs = <double>[], ys = <double>[], bulges = <double>[];
            for (var k = 0; k < n && i < d.length; k++) {
              final x = num(10);
              final y = num(20);
              var bu = 0.0;
              if (hasBulge && i < d.length && d.code(i) == 42) bu = d.number(i++);
              xs.add(x);
              ys.add(y);
              bulges.add(bu);
            }
            _vertexPath(b, hl, rgb, xs, ys, bulges, closed, m, bulgeSegment);
          } else {
            final edges = num(93).round();
            for (var k = 0; k < edges && i < d.length; k++) {
              final type = num(72).round();
              if (type == 1) {
                final x0 = num(10), y0 = num(20), x1 = num(11), y1 = num(21);
                b.segment(
                  hl,
                  rgb,
                  m.tx(x0, y0),
                  m.ty(x0, y0),
                  m.tx(x1, y1),
                  m.ty(x1, y1),
                );
              } else if (type == 2) {
                final cx = num(10), cy = num(20), r = num(40);
                final a0 = num(50) * math.pi / 180,
                    a1 = num(51) * math.pi / 180;
                final ccw = num(73) != 0;
                // En sentido horario el DXF guarda los ángulos cambiados de signo.
                drawArc(hl, rgb, cx, cy, r, ccw ? a0 : -a1, ccw ? a1 : -a0, m, backwards: !ccw);
              } else if (type == 3) {
                final cx = num(10), cy = num(20), ax = num(11), ay = num(21);
                final ratio = num(40);
                final s0 = num(50) * math.pi / 180,
                    s1 = num(51) * math.pi / 180;
                final ccw = num(73) != 0;
                // Son ángulos reales (en horario, cambiados de signo), no el parámetro.
                double param(double a) => math.atan2(math.sin(a), ratio * math.cos(a));
                final t0 = param(ccw ? s0 : -s1);
                var sweep = param(ccw ? s1 : -s0) - t0;
                if (sweep <= 1e-9 || (s1 - s0).abs() >= 2 * math.pi - 1e-9) sweep += 2 * math.pi;
                if (sweep > 2 * math.pi + 1e-9) sweep -= 2 * math.pi;
                final rMaj = math.sqrt(ax * ax + ay * ay);
                final nn = _segmentsFor(rMaj * m.scale, sweep, b.tol);
                final out = <double>[];
                for (var kk = 0; kk <= nn; kk++) {
                  final t = t0 + sweep * kk / nn;
                  final x = cx + ax * math.cos(t) - ay * ratio * math.sin(t);
                  final y = cy + ay * math.cos(t) + ax * ratio * math.sin(t);
                  out
                    ..add(m.tx(x, y))
                    ..add(m.ty(x, y));
                }
                drawCurve(hl, rgb, out);
              } else if (type == 4) {
                // Spline: grado, racional, periódico, nudos, puntos de control (y pesos).
                final deg = num(94).round();
                final rational = num(73) != 0;
                num(74);
                final nk = num(95).round(), nc = num(96).round();
                final knots = <double>[
                  for (var q = 0; q < nk && i < d.length; q++) num(40),
                ];
                final ctrl = <List<double>>[];
                final weights = <double>[];
                for (var q = 0; q < nc && i < d.length; q++) {
                  final x = num(10), y = num(20);
                  ctrl.add([x, y]);
                  if (rational && i < d.length && d.code(i) == 42) {
                    weights.add(d.number(i++));
                  }
                }
                final pts = _bsplinePoints(deg, knots, ctrl, weights);
                final out = <double>[];
                if (pts != null) {
                  for (var q = 0; q + 1 < pts.length; q += 2) {
                    out
                      ..add(m.tx(pts[q], pts[q + 1]))
                      ..add(m.ty(pts[q], pts[q + 1]));
                  }
                } else {
                  for (final c in ctrl) {
                    out
                      ..add(m.tx(c[0], c[1]))
                      ..add(m.ty(c[0], c[1]));
                  }
                }
                // Datos de ajuste opcionales (97 + puntos): se saltan.
                while (i < d.length &&
                    d.code(i) != 72 &&
                    d.code(i) != 97 &&
                    d.code(i) != 92) {
                  i++;
                }
                drawCurve(hl, rgb, out);
              } else {
                // Tipo desconocido: se salta hasta el siguiente borde.
                while (i < d.length &&
                    d.code(i) != 72 &&
                    d.code(i) != 97 &&
                    d.code(i) != 92) {
                  i++;
                }
              }
            }
          }
          // Objetos de origen del contorno (97 + 330…).
          while (i < d.length && d.code(i) != 92 && d.code(i) != 75) {
            i++;
          }
          b.trace = null;
        }
        if (!plan) {
          // Sin modo plano solo se añade el relleno macizo; el contorno ya está dibujado.
          if ((e.firstInt(70) ?? 0) == 0) return;
          final loops = [
            for (final c in contours)
              if (hatchLoop(c.$2) case final loop when loop.length >= 6) loop,
          ];
          b.fill(hl, rgb, loops);
          return;
        }
        var style = 0;
        final defs = <HatchLine>[];
        for (final q in d.skip(i)) {
          if (q.code == 98) break;
          if (q.code == 75) style = q.i;
          if (q.code == 53) defs.add(HatchLine(q.d));
          if (defs.isEmpty) continue;
          if (q.code == 43) defs.last.bx = q.d;
          if (q.code == 44) defs.last.by = q.d;
          if (q.code == 45) defs.last.ox = q.d;
          if (q.code == 46) defs.last.oy = q.d;
          if (q.code == 49) defs.last.dashes.add(q.d);
        }
        // Estilo: 0 alterna dentro y fuera; 1 solo lo exterior; 2 ignora las islas.
        var used = contours.where((c) => style == 1 ? c.$1 & 17 != 0 : style != 2 || c.$1 & 1 != 0).toList();
        if (used.isEmpty) used = contours;
        final loops = [
          for (final c in used)
            if (hatchLoop(c.$2) case final loop when loop.length >= 6) loop,
        ];
        final pieces = [for (final c in contours) ...c.$2];
        final solid = (e.firstInt(70) ?? 0) != 0;
        if (!solid) {
          b.hatch(hl, rgb, defs, loops, pieces, m);
          return;
        }
        for (final p in pieces) {
          b.polyline(hl, rgb, p, record: false);
        }
        b.fill(hl, rgb, loops);
      case 'TEXT' || 'MTEXT' || 'ATTRIB' || 'ATTDEF':
        final style = styles[(e.firstStr(7) ?? 'STANDARD').trim().toUpperCase()] ?? _plainStyle;
        final t = _text(e, m, layer, rgb, depth > 0, plan, style);
        if (t != null && (b.clip == null || _touches(t, b.clip!))) {
          t.clip = b.clip;
          b.texts.add(
            t
              ..gate = b.gate
              ..level = b.level
              ..object = (b.geo?.objects.length ?? 0) - 1,
          );
        }
      case 'INSERT':
        final name = e.firstStr(2) ?? '';
        final blk = blocks[name];
        if (blk == null) return;
        final ix = e.first(10) ?? 0, iy = e.first(20) ?? 0;
        final sx = e.first(41) ?? 1, sy = e.first(42) ?? 1;
        final rot = (e.first(50) ?? 0) * math.pi / 180;
        final cols = math.max(1, e.firstInt(70) ?? 1),
            rows = math.max(1, e.firstInt(71) ?? 1);
        final dx = e.first(44) ?? 0, dy = e.first(45) ?? 0;
        final cr = math.cos(rot), sr = math.sin(rot);
        for (var r = 0; r < rows; r++) {
          for (var c = 0; c < cols; c++) {
            // x' = R·S·(p - base) + ins + R·(c·dx, r·dy)
            final ox = ix + cr * (c * dx) - sr * (r * dy);
            final oy = iy + sr * (c * dx) + cr * (r * dy);
            final local = _M(
              cr * sx,
              sr * sx,
              -sr * sy,
              cr * sy,
              ox - (cr * sx * blk.bx - sr * sy * blk.by),
              oy - (sr * sx * blk.bx + cr * sy * blk.by),
            );
            final mm = m.mul(local);
            final outer = b.block;
            if (outer.isEmpty && !name.startsWith('*')) b.block = name;
            final around = blockLine;
            blockLine = line;
            final aroundWeight = blockWeight;
            blockWeight = thick;
            for (final be in blk.entities) {
              emit(be, mm, layer, rgb, depth + 1, inner);
            }
            blockLine = around;
            blockWeight = aroundWeight;
            b.block = outer;
          }
        }
    }
  }

  void emitAll(List<_Entity> es) {
    for (final e in es) {
      emit(e, _M.identity, '0', 0xFFFFFF, 0);
    }
  }

  if (shownSheet != null) {
    emitAll(shownSheet.entities);
    for (final v in shownSheet.views) {
      // El marco es de la capa de la ventana; lo de dentro se ve aunque esa capa esté apagada.
      final layer = v.entity.firstStr(8) ?? '0';
      final (x0, y0, x1, y1) = v.box;
      if (!(x1 > x0 && y1 > y0 && (x1 - x0).isFinite && (y1 - y0).isFinite)) continue;
      b.gate = '';
      b.dash = null;
      b.weight = 0;
      if (v.entity.firstInt(60) != 1) {
        b.geo?.begin(PlanObject('VIEWPORT', layer, ''));
        b.polyline(layer, colorOf(v.entity, layer, 0xFFFFFF), [x0, y0, x1, y0, x1, y1, x0, y1], closed: true, record: false);
      }
      if (v.off) continue;
      if (!v.drawable) {
        missingAt.putIfAbsent('VIEWPORT', () => []).add(((x0 + x1) / 2, (y0 + y1) / 2));
        continue;
      }
      viewFrozen = v.frozen;
      viewDashScale = shownSheet.paperDashes ? 1 : v.scale;
      b.clip = v.box;
      final to = v.toPaper;
      final g = b.geo;
      if (g != null) {
        g.viewports.add(PlanViewport(v.box, v.scale, [to.a, to.b, to.c, to.d, to.e, to.f]));
        g.viewport = g.viewports.length - 1;
      }
      // Una ventana con vistas propias no enseña las de otras, aunque en el modelo se solapen.
      final id = v.entity.firstStr(5);
      for (final e in model) {
        final own = e.firstStr(331);
        if (own != null && own != id && linked.contains(id)) continue;
        if (e.firstInt(67) != 1) emit(e, to, '0', 0xFFFFFF, 0);
      }
      viewFrozen = const {};
      viewDashScale = 1;
      b.clip = null;
      g?.viewport = -1;
    }
  } else {
    for (final e in model) {
      if (e.firstInt(67) != 1) emit(e, _M.identity, '0', 0xFFFFFF, 0);
    }
    if (b.empty && b.texts.isEmpty && b.fills.isEmpty && b.hatches.isEmpty) {
      // El modelo no dibuja nada: se muestra la primera presentación.
      if (sheets.isNotEmpty && sheet == null) return parseDxfBytes(bytes, fileName, plan: plan, sheet: 0);
      // Un DXF cuyo dibujo solo vive en el espacio papel.
      if (all.isEmpty) emitAll([for (final e in model) if (e.firstInt(67) == 1) e]);
    }
  }
  // Solo textos o puntos: una marca diminuta en cada uno mantiene el encuadre y la carga.
  b.drawHatches(missingAt);
  if (b.empty) {
    b.weight = 0;
    for (final t in b.texts) {
      b.gate = t.gate;
      b.segment(t.layer!, 0x808080, t.x, t.y, t.x + t.height * 0.02, t.y, record: false);
    }
    for (final f in b.fills) {
      if (f.mask) continue;
      b.gate = f.gate;
      final p = f.loops.first;
      b.segment(f.layer, f.color, p[0], p[1], p[0] + b.tol * 0.01, p[1], record: false);
    }
  }

  // Una capa que solo tiene textos también es una capa: se puede ocultar.
  for (final t in b.texts) {
    b.perLayer.putIfAbsent(_key(t.layer!, t.gate), Doubles.new);
  }
  for (final f in b.fills) {
    b.perLayer.putIfAbsent(_key(f.layer, f.gate), Doubles.new);
  }
  // Cada grupo lleva sus trazos continuos y detrás los discontinuos.
  final solid = <String, int>{};
  final strokes = <String, Float64List>{};
  for (final k in {...b.perLayer.keys, ...b.perLayerDash.keys}) {
    final s = b.perLayer[k]?.values, d = b.perLayerDash[k]?.values;
    solid[k] = s?.length ?? 0;
    strokes[k] = d == null
        ? s!
        : (Float64List(solid[k]! + d.length)
            ..setRange(0, solid[k]!, s ?? d)
            ..setRange(solid[k]!, solid[k]! + d.length, d));
  }
  final whole = {for (final e in b.perLayerWhole.entries) e.key: e.value.values};
  // Lo que dibujó el autor (las discontinuas, enteras): sus trozos no cuentan de más al encuadrar.
  List<Float64List> written(String k) => [
    Float64List.sublistView(strokes[k]!, 0, solid[k]),
    if (whole[k] != null) whole[k]!,
  ];

  // Antes de pasar a precisión simple, todo se acerca al origen.
  final (ox, oy) = _localOrigin(strokes.values);
  if (ox != 0 || oy != 0) {
    for (final l in [...strokes.values, ...whole.values]) {
      for (var k = 0; k < l.length; k += 3) {
        l[k] -= ox;
        l[k + 1] -= oy;
      }
    }
    for (final t in b.texts) {
      t.x -= ox;
      t.y -= oy;
      final c = t.clip;
      if (c != null) t.clip = (c.$1 - ox, c.$2 - oy, c.$3 - ox, c.$4 - oy);
    }
    for (final f in b.fills) {
      for (final l in f.loops) {
        for (var k = 0; k + 1 < l.length; k += 2) {
          l[k] -= ox;
          l[k + 1] -= oy;
        }
      }
      final c = f.clip;
      if (c != null) f.clip = (c.$1 - ox, c.$2 - oy, c.$3 - ox, c.$4 - oy);
    }
  }

  // Une las capas en un solo buffer; con máscaras, primero lo que queda debajo.
  final levels = {for (final k in strokes.keys) k: _levelOf(k)};
  final names = strokes.keys.toList()
    ..sort((x, y) => levels[x] != levels[y] ? levels[x]!.compareTo(levels[y]!) : x.compareTo(y));
  final total = strokes.values.fold<int>(0, (a, l) => a + l.length);
  // A precisión simple: x, y, z (cero), r, g, b por extremo.
  void expand(Float64List l, Float32List into, int at) {
    for (var k = 0; k < l.length; k += 3, at += 6) {
      final c = l[k + 2].toInt();
      into[at] = l[k];
      into[at + 1] = l[k + 1];
      into[at + 3] = b.palette[c];
      into[at + 4] = b.palette[c + 1];
      into[at + 5] = b.palette[c + 2];
    }
  }

  final verts = Float32List(total * 2);
  final groups = <(String, int, int)>[];
  var off = 0;
  final mn = [double.infinity, double.infinity, 0.0],
      mx = [-double.infinity, -double.infinity, 0.0];
  // Un plano se encuadra con lo que su autor dejó a la vista (si lo ocultó todo, con todo).
  bool shown(String key) {
    final p = key.split(_gateMark);
    return (p.length < 2 || p[1].isEmpty) && !(layers[p[0]]?.hidden ?? false);
  }
  final anyShown = plan && strokes.entries.any((e) => e.value.isNotEmpty && shown(e.key));
  for (final n in names) {
    final l = strokes[n]!;
    expand(l, verts, off);
    groups.add((n, off ~/ 6, l.length ~/ 3));
    off += l.length * 2;
    if (anyShown && !shown(n)) continue;
    for (var k = 0; k < l.length; k += 3) {
      if (l[k] < mn[0]) mn[0] = l[k];
      if (l[k] > mx[0]) mx[0] = l[k];
      if (l[k + 1] < mn[1]) mn[1] = l[k + 1];
      if (l[k + 1] > mx[1]) mx[1] = l[k + 1];
    }
  }
  for (final f in b.fills) {
    if (f.mask || f.clip != null || anyShown && !shown(_key(f.layer, f.gate))) continue;
    for (final l in f.loops) {
      for (var k = 0; k + 1 < l.length; k += 2) {
        mn[0] = math.min(mn[0], l[k]);
        mx[0] = math.max(mx[0], l[k]);
        mn[1] = math.min(mn[1], l[k + 1]);
        mx[1] = math.max(mx[1], l[k + 1]);
      }
    }
  }
  final core = plan ? _core([for (final n in names) if (!anyShown || shown(n)) ...written(n)]) : null;
  if (core != null) {
    mn
      ..[0] = core.$1
      ..[1] = core.$2;
    mx
      ..[0] = core.$3
      ..[1] = core.$4;
  }
  if (mn[0].isInfinite) {
    throw Exception(
      '${tr('El DXF no tiene dibujo en el espacio modelo ni en el papel')} '
      '${tr('(solo define bloques, capas o tablas).')}',
    );
  }
  insUnits; // unidades: se muestran más adelante
  final farAt = core == null ? const <(double, double)>[] : _farAt([for (final n in names) if (!anyShown || shown(n)) ...written(n)], core);
  final dashed = {
    for (final e in whole.entries)
      e.key: ((strokes[e.key]!.length - solid[e.key]!) ~/ 3, Float32List(e.value.length * 2)),
  };
  for (final e in dashed.entries) {
    expand(whole[e.key]!, e.value.$2, 0);
  }
  return DxfData(
    fileName,
    verts,
    groups,
    mn,
    mx,
    b.texts,
    insUnits,
    !latin1
        .decode(bytes.sublist(math.max(0, bytes.length - 120)))
        .contains('EOF'),
  )
    ..origin = (ox, oy)
    ..dashed = dashed
    ..farObjects = core != null
    ..farAt = farAt
    ..fills = b.fills
    ..hatchOutlines = b.hatchOutlines
    ..lineTexts = lineTexts
    ..missingAt = {
      for (final e in missingAt.entries) e.key: [for (final (x, y) in e.value) (x - ox, y - oy)],
    }
    ..geometry = b.geo?.build(ox, oy)
    ..sheets = [for (final p in sheets) p.name]
    ..sheet = shownSheet == null ? -1 : wanted
    ..hasModel = model.isNotEmpty
    ..paperUnit = shownSheet?.paper ?? 2
    ..hiddenDropped = droppedHidden.length
    ..pointsSkipped = pointsSkipped
    ..viewsHidden = [for (final p in sheets) ...p.views].where((v) => !v.off && !v.drawable).length
    ..viewsUnclipped = [for (final p in sheets) ...p.views].where((v) => v.drawable && !v.off && v.shaped).length
    ..planLayers = [
      if (plan)
        for (final n in _byName({
          for (final k in names)
            for (final part in k.split(_gateMark).take(2))
              for (final name in part.split('\n'))
                if (name.isNotEmpty) name,
        }))
          DrawingLayer(
            n,
            color: _rgbOf(_screen(layers[n]?.rgb ?? aciColor(layers[n]?.color ?? 7), true)),
            off: layers[n]?.off ?? false,
            frozen: layers[n]?.frozen ?? false,
          ),
    ];
}

/// Extremos de [v] sin el 2 % de cada lado. Ordena la lista.
(double, double) _trimmed(List<double> v) {
  v.sort();
  final lo = v.length ~/ 50;
  return (v[lo], v[v.length - 1 - lo]);
}

/// Caja del cuerpo del dibujo cuando hay objetos sueltos tan lejos que lo dejarían como
/// un punto (la caja entera es más de ocho veces la de casi todos los trazos); si no, null.
(double, double, double, double)? _core(List<Float64List> layers) {
  final total = layers.fold<int>(0, (a, l) => a + l.length ~/ 6);
  if (total < 50) return null;
  // La caja entera, con todos los trazos; para la del cuerpo basta una muestra (ordenar
  // cientos de miles de números tarda segundos en una tableta).
  final step = math.max<int>(1, total ~/ 10000);
  final xs = <double>[], ys = <double>[];
  var left = double.infinity, low = double.infinity, right = -double.infinity, high = -double.infinity;
  var seen = 0;
  for (final l in layers) {
    for (var k = 0; k + 5 < l.length; k += 6) {
      final x = (l[k] + l[k + 3]) / 2, y = (l[k + 1] + l[k + 4]) / 2;
      if (x < left) left = x;
      if (x > right) right = x;
      if (y < low) low = y;
      if (y > high) high = y;
      if (seen++ % step == 0) {
        xs.add(x);
        ys.add(y);
      }
    }
  }
  final (tx0, tx1) = _trimmed(xs);
  final (ty0, ty1) = _trimmed(ys);
  final w = tx1 - tx0, h = ty1 - ty0;
  final core = math.sqrt(w * w + h * h);
  final fw = right - left, fh = high - low;
  if (core <= 0 || math.sqrt(fw * fw + fh * fh) <= core * 8) return null;
  // Lo que queda a menos de un cuerpo de distancia sigue siendo del dibujo, y lo que
  // entra agranda el cuerpo: unos pocos trazos muy densos no dejan fuera el marco.
  var box = (tx0, ty0, tx1, ty1);
  for (var pass = 0; pass < 4; pass++) {
    final reach = math.sqrt(math.pow(box.$3 - box.$1, 2) + math.pow(box.$4 - box.$2, 2));
    final x0 = box.$1 - reach, x1 = box.$3 + reach, y0 = box.$2 - reach, y1 = box.$4 + reach;
    var a = double.infinity, b = double.infinity, c = -double.infinity, d = -double.infinity;
    var out = false;
    for (final l in layers) {
      for (var k = 0; k + 5 < l.length; k += 6) {
        final ax = l[k], ay = l[k + 1], bx = l[k + 3], by = l[k + 4];
        if (ax < x0 || ax > x1 || bx < x0 || bx > x1 || ay < y0 || ay > y1 || by < y0 || by > y1) {
          out = true;
          continue;
        }
        a = math.min(a, math.min(ax, bx));
        b = math.min(b, math.min(ay, by));
        c = math.max(c, math.max(ax, bx));
        d = math.max(d, math.max(ay, by));
      }
    }
    // Si no queda nada fuera, no hay objetos lejanos que apartar.
    if (!out || !a.isFinite) return null;
    if ((a, b, c, d) == box) break;
    box = (a, b, c, d);
  }
  return box;
}

/// Un punto por cada zona con trazos fuera de la caja del cuerpo (hasta veinte).
List<(double, double)> _farAt(List<Float64List> layers, (double, double, double, double) core) {
  final (x0, y0, x1, y1) = core;
  final near = (x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0);
  final out = <(double, double)>[];
  for (final l in layers) {
    for (var k = 0; k + 5 < l.length && out.length < 20; k += 6) {
      final x = (l[k] + l[k + 3]) / 2, y = (l[k + 1] + l[k + 4]) / 2;
      if (x >= x0 && x <= x1 && y >= y0 && y <= y1) continue;
      if (out.any((p) => (p.$1 - x) * (p.$1 - x) + (p.$2 - y) * (p.$2 - y) < near)) continue;
      out.add((x, y));
    }
  }
  return out;
}

/// Orden de lectura, sin distinguir mayúsculas: «Capa 2» antes que «Capa 10».
List<String> _byName(Set<String> names) {
  String key(String n) => n.toLowerCase().replaceAllMapped(RegExp(r'\d+'), (m) => m[0]!.padLeft(20, '0'));
  return names.toList()..sort((a, b) => key(a).compareTo(key(b)));
}

/// Punto al que acercar un dibujo lejano. La mediana, para que un objeto suelto lejos
/// del plano no lo arrastre; cerca del origen no se mueve nada.
(double, double) _localOrigin(Iterable<Float64List> layers) {
  final xs = <double>[], ys = <double>[];
  for (final l in layers) {
    final step = 3 * math.max<int>(1, l.length ~/ 3000); // hasta unas 1000 muestras por capa
    for (var k = 0; k < l.length; k += step) {
      xs.add(l[k]);
      ys.add(l[k + 1]);
    }
  }
  double pick(List<double> v) {
    if (v.isEmpty) return 0;
    v.sort();
    final m = v[v.length ~/ 2];
    return m.isFinite && m.abs() > 1e4 ? m.roundToDouble() : 0;
  }

  return (pick(xs), pick(ys));
}

void _vertexPath(
  _Builder b,
  String layer,
  int rgb,
  List<double> xs,
  List<double> ys,
  List<double> bulges,
  bool closed,
  _M m,
  void Function(List<double>, double, double, double, double, double, _M)
  bulgeSegment, {
  bool eachSide = false,
  List<(double, double)>? widths, // anchura al empezar y al acabar cada tramo
}) {
  final n = xs.length;
  if (n < 2) return;
  final out = <double>[m.tx(xs[0], ys[0]), m.ty(xs[0], ys[0])];
  final last = closed ? n : n - 1;
  // Una línea discontinua no se rellena.
  final wide = b.dash == null && widths != null && widths.any((w) => w.$1 > 0 || w.$2 > 0);
  final sides = <(List<double>, double, double)>[]; // tramo y anchuras, para unir las esquinas
  for (var i = 0; i < last; i++) {
    final j = (i + 1) % n, from = out.length - 2;
    bulgeSegment(out, xs[i], ys[i], xs[j], ys[j], bulges[i], m);
    // Salvo que el plano diga otra cosa, los trazos vuelven a empezar en cada vértice.
    if (eachSide) b.polyline(layer, rgb, out.sublist(from), record: false);
    if (wide && out.length - from >= 4) {
      final side = (out.sublist(from), widths[i].$1 * m.scale, widths[i].$2 * m.scale);
      final outline = wideSegment(side.$1, side.$2, side.$3);
      if (outline != null) b.fill(layer, rgb, [outline]);
      sides.add(side);
    }
  }
  if (!eachSide) b.polyline(layer, rgb, out, record: false);
  for (var i = closed ? 0 : 1; i < sides.length; i++) {
    final a = sides[(i - 1 + sides.length) % sides.length], z = sides[i];
    for (final corner in wideJoint(a.$1, z.$1, math.min(a.$3, z.$2))) {
      b.fill(layer, rgb, [corner]);
    }
  }
}

/// Antes de 2007 la página de códigos es ANSI, aunque muchos programas escriben UTF-8 igualmente.
String _ansi(Uint8List bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return latin1.decode(bytes);
  }
}

/// DXF binario: cabecera «AutoCAD Binary DXF\r\n\x1a\0» y grupos (código + valor tipado).
_Pairs _binaryPairs(Uint8List b) {
  final out = _Pairs();
  if (b.length < 25) return out;
  final bd = ByteData.sublistView(b);
  // R13+ usa códigos de 2 bytes; R12 y anteriores, 1 byte (y 255 + 2 bytes si es extendido).
  final wide = b[23] != 0x53;
  var p = 22;
  String cstr() {
    final st = p;
    while (p < b.length && b[p] != 0) {
      p++;
    }
    final v = _ansi(b.sublist(st, p));
    p++;
    return v;
  }

  bool inR(int c, int a, int z) => c >= a && c <= z;
  while (p < b.length) {
    int code;
    if (wide) {
      if (p + 2 > b.length) break;
      code = bd.getUint16(p, Endian.little);
      p += 2;
    } else {
      code = b[p++];
      if (code == 255) {
        if (p + 2 > b.length) break;
        code = bd.getUint16(p, Endian.little);
        p += 2;
      }
    }
    if (p >= b.length + 1) break;
    if (inR(code, 10, 59) ||
        inR(code, 110, 149) ||
        inR(code, 210, 239) ||
        inR(code, 460, 469) ||
        inR(code, 1010, 1059)) {
      if (p + 8 > b.length) break;
      out.addText(_TextPair(code, bd.getFloat64(p, Endian.little).toString()));
      p += 8;
    } else if (inR(code, 60, 79) ||
        inR(code, 170, 179) ||
        inR(code, 270, 289) ||
        inR(code, 370, 389) ||
        inR(code, 400, 409) ||
        inR(code, 1060, 1070)) {
      if (p + 2 > b.length) break;
      out.addText(_TextPair(code, bd.getInt16(p, Endian.little).toString()));
      p += 2;
    } else if (inR(code, 90, 99) ||
        inR(code, 420, 429) ||
        inR(code, 440, 459) ||
        code == 1071) {
      if (p + 4 > b.length) break;
      out.addText(_TextPair(code, bd.getInt32(p, Endian.little).toString()));
      p += 4;
    } else if (inR(code, 160, 169)) {
      if (p + 8 > b.length) break;
      out.addText(_TextPair(code, bd.getInt64(p, Endian.little).toString()));
      p += 8;
    } else if (inR(code, 290, 299)) {
      if (p + 1 > b.length) break;
      out.addText(_TextPair(code, b[p].toString()));
      p += 1;
    } else if (inR(code, 310, 319)) {
      if (p + 1 > b.length) break;
      final n = b[p++];
      p += n;
    } else {
      out.addText(_TextPair(code, cstr()));
    }
  }
  return out;
}

/// Puntos (x, y, x, y…) de una B-spline racional; null si los nudos no cuadran con los puntos de control.
/// Curva cúbica que pasa por los puntos de ajuste, para las splines guardadas
/// sin puntos de control. Parámetro: longitud de cuerda, como AutoCAD.
List<List<double>> _fitSplinePoints(List<List<double>> fit, List<double>? start, List<double>? end, bool closed) {
  var p = [fit.first];
  for (final q in fit) {
    if (q[0] != p.last[0] || q[1] != p.last[1]) p.add(q);
  }
  var from = 0, to = p.length - 1;
  if (closed && p.length > 2) {
    if (p.first[0] == p.last[0] && p.first[1] == p.last[1]) p.removeLast();
    // Se repiten unos puntos a cada lado para que la costura salga suave.
    final k = p.length, pad = math.min(3, k - 1);
    p = [for (var i = -pad; i <= k + pad; i++) p[i % k]];
    from = pad;
    to = pad + k;
    start = end = null;
  }
  final n = p.length - 1;
  if (n < 2) return p;
  final h = [
    for (var i = 0; i < n; i++)
      math.sqrt(math.pow(p[i + 1][0] - p[i][0], 2) + math.pow(p[i + 1][1] - p[i][1], 2)),
  ];
  // Derivada en cada punto: sistema tridiagonal (algoritmo de Thomas) por eje.
  final d = [for (var i = 0; i <= n; i++) <double>[0, 0]];
  for (var axis = 0; axis < 2; axis++) {
    double slope(int i) => (p[i + 1][axis] - p[i][axis]) / h[i];
    double unit(List<double> t) => t[axis] / math.sqrt(t[0] * t[0] + t[1] * t[1]);
    final upper = List<double>.filled(n + 1, 0), r = List<double>.filled(n + 1, 0);
    for (var i = 0; i <= n; i++) {
      double a = 0, b = 1, c = 0, v;
      if (i == 0) {
        if (start != null) {
          v = unit(start);
        } else {
          (b, c, v) = (2, 1, 3 * slope(0));
        }
      } else if (i == n) {
        if (end != null) {
          v = unit(end);
        } else {
          (a, b, v) = (1, 2, 3 * slope(n - 1));
        }
      } else {
        (a, b, c) = (h[i], 2 * (h[i - 1] + h[i]), h[i - 1]);
        v = 3 * (h[i] * slope(i - 1) + h[i - 1] * slope(i));
      }
      final den = b - (i > 0 ? a * upper[i - 1] : 0);
      upper[i] = c / den;
      r[i] = (v - (i > 0 ? a * r[i - 1] : 0)) / den;
    }
    for (var i = n; i >= 0; i--) {
      d[i][axis] = r[i] - (i < n ? upper[i] * d[i + 1][axis] : 0);
    }
  }
  final steps = (20000 ~/ n).clamp(2, 64);
  return [
    p[from],
    for (var i = from; i < to; i++)
      for (var s = 1; s <= steps; s++)
        () {
          final t = s / steps, t2 = t * t, t3 = t2 * t;
          return [
            for (var k = 0; k < 2; k++)
              (2 * t3 - 3 * t2 + 1) * p[i][k] +
                  (t3 - 2 * t2 + t) * h[i] * d[i][k] +
                  (3 * t2 - 2 * t3) * p[i + 1][k] +
                  (t3 - t2) * h[i] * d[i + 1][k],
          ];
        }(),
  ];
}

List<double>? _bsplinePoints(
  int deg,
  List<double> knots,
  List<List<double>> ctrl,
  List<double> weights,
) {
  if (!(ctrl.length > deg && knots.length == ctrl.length + deg + 1))
    return null;
  final out = <double>[];
  final tMin = knots[deg], tMax = knots[ctrl.length];
  final n = math.max(32, ctrl.length * 12);
  for (var s = 0; s <= n; s++) {
    final t = s == n
        ? tMax - (tMax - tMin) * 1e-12
        : tMin + (tMax - tMin) * s / n;
    var span = deg;
    while (span < ctrl.length - 1 && t >= knots[span + 1]) {
      span++;
    }
    final d = <List<double>>[
      for (var j = 0; j <= deg; j++)
        () {
          final idx = span - deg + j;
          final w = idx < weights.length ? weights[idx] : 1.0;
          return [ctrl[idx][0] * w, ctrl[idx][1] * w, w];
        }(),
    ];
    for (var r = 1; r <= deg; r++) {
      for (var j = deg; j >= r; j--) {
        final i = span - deg + j;
        final den = knots[i + deg - r + 1] - knots[i];
        final alpha = den == 0 ? 0.0 : (t - knots[i]) / den;
        for (var k = 0; k < 3; k++) {
          d[j][k] = (1 - alpha) * d[j - 1][k] + alpha * d[j][k];
        }
      }
    }
    final w = d[deg][2] == 0 ? 1.0 : d[deg][2];
    out
      ..add(d[deg][0] / w)
      ..add(d[deg][1] / w);
  }
  return out;
}
