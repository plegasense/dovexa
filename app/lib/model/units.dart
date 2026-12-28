import '../l10n/l10n.dart';
import 'unit_system.dart';

/// Unidad de longitud para mostrar medidas. La geometría interna siempre está en milímetros.
class LengthUnit {
  const LengthUnit(this._symbol, this._name, this.mmPerUnit);
  final String _symbol;
  String get symbol => Units.sym(_symbol);
  final String _name;

  /// Nombre largo de la unidad, en el idioma de la interfaz.
  String get name => tr(_name);
  final double mmPerUnit;

  static const mm = LengthUnit('mm', 'milímetros', 1);
  static const cm = LengthUnit('cm', 'centímetros', 10);
  static const m = LengthUnit('m', 'metros', 1000);
  static const inch = LengthUnit('in', 'pulgadas', 25.4);
  static const foot = LengthUnit('ft', 'pies', 304.8);
  static const um = LengthUnit('µm', 'micras', 0.001);
  static const px96 = LengthUnit('px', 'píxeles a 96 ppp', 25.4 / 96);
  static const pt72 = LengthUnit('pt', 'puntos a 72 ppp', 25.4 / 72);

  // Unidades poco corrientes que puede declarar un DXF o DWG: se nombran por su símbolo.
  static const mile = LengthUnit('mi', 'mi', 1609344);
  static const km = LengthUnit('km', 'km', 1e6);
  static const microinch = LengthUnit('µin', 'µin', 25.4e-6);
  static const mil = LengthUnit('mil', 'mil', 0.0254);
  static const yard = LengthUnit('yd', 'yd', 914.4);
  static const angstrom = LengthUnit('Å', 'Å', 1e-7);
  static const nm = LengthUnit('nm', 'nm', 1e-6);
  static const dm = LengthUnit('dm', 'dm', 100);
  static const dam = LengthUnit('dam', 'dam', 1e4);
  static const hm = LengthUnit('hm', 'hm', 1e5);
  static const gigametre = LengthUnit('Gm', 'Gm', 1e12);
  static const au = LengthUnit('au', 'au', 1.495978707e14);
  static const lightYear = LengthUnit('ly', 'ly', 9.4607304725808e18);
  static const parsec = LengthUnit('pc', 'pc', 3.0856775814913673e19);
  static const usFoot = LengthUnit('ft', 'ft EE. UU.', 1000 * 1200 / 3937);
  static const usInch = LengthUnit('in', 'in US', 25.4 * 1.000002);
  static const usYard = LengthUnit('yd', 'yd US', 914.4 * 1.000002);
  static const usMile = LengthUnit('mi', 'mi US', 1609347.2186944);

  /// Unidad declarada en el archivo STEP (nombres de Open CASCADE o de la norma).
  static LengthUnit fromFile(String name) {
    final n = name.toUpperCase().trim();
    if (n.contains('INCH') || n == 'IN') return inch;
    if (n.contains('FOOT') || n.contains('FEET') || n == 'FT') return foot;
    if (n.contains('MICRO')) return um;
    if (n.contains('CENTI') || n == 'CM') return cm;
    if (n.contains('METRE') && !n.contains('MILLI')) return m;
    if (n == 'M') return m;
    return mm;
  }

  double fromMm(double v) => v / mmPerUnit;

  /// Tres medidas con la unidad una sola vez: "599,1 × 300,0 × 600,0 mm".
  String dims(List<double> mm) {
    final big = mm.map((v) => fromMm(v).abs()).reduce((a, b) => a > b ? a : b);
    final inch = identical(this, LengthUnit.inch) || identical(this, usInch);
    final d = inch ? Units.inDigits(big) : (big >= 10 ? 1 : (big >= 1 ? 2 : (big >= 0.1 ? 3 : 4)));
    String n(double v) => _num(fromMm(v), d);
    return '${n(mm[0])} × ${n(mm[1])} × ${n(mm[2])} $symbol';
  }

  /// Masa en g o kg con coma decimal.
  static String mass(double grams) {
    if (grams >= 1000) return '${_num(grams / 1000, 2)} ${Units.sym('kg')}';
    if (grams > 0 && grams < 1) return '${_num(grams * 1000, grams < 0.01 ? 2 : 1)} ${Units.sym('mg')}';
    return '${_num(grams, 1)} ${Units.sym('g')}';
  }

  /// Longitud con la cantidad justa de decimales: "8,00 mm", "1 234,5 mm".
  String length(double mmValue, {int? digits}) {
    final v = fromMm(mmValue).abs() < 1e-9 ? 0.0 : fromMm(mmValue);
    final d = digits != null ? (_fineInch ? digits + 2 : digits) : _digits(v.abs());
    return '${_num(v, d)} $symbol';
  }

  String area(double mm2) {
    final v = mm2 / (mmPerUnit * mmPerUnit);
    return '${_num(v, _digits2(v.abs()))} $symbol²';
  }

  String volume(double mm3) {
    final v = mm3 / (mmPerUnit * mmPerUnit * mmPerUnit);
    return '${_num(v, _digits2(v.abs()))} $symbol³';
  }

  /// Áreas y volúmenes: desde mil, la décima ya no dice nada.
  int _digits2(double a) => _fineInch ? Units.inDigits2(a) : (a >= 1000 ? 0 : _digits(a));

  /// En imperial las pulgadas necesitan más decimales que los milímetros (0,0394 in).
  bool get _fineInch => identical(this, inch) || identical(this, usInch);

  int _digits(double a) => _fineInch ? Units.inDigits(a) : (a >= 1000 ? 1 : (a == 0 || a >= 0.1 ? 2 : (a >= 0.01 ? 3 : 4)));

  /// Número con los separadores del idioma y [digits] decimales (para [Units]).
  static String numText(double v, int digits) => _num(v, digits);

  static String _num(double v, int digits) {
    if (!v.isFinite) return '—';
    if (v.abs() >= 1e15) return v.toStringAsExponential(2).ldec;
    var s = v.toStringAsFixed(digits).noNegZero;
    final neg = s.startsWith('-');
    if (neg) s = s.substring(1);
    final parts = s.split('.');
    final intPart = parts[0];
    final buf = StringBuffer();
    for (var i = 0; i < intPart.length; i++) {
      if (i > 0 && (intPart.length - i) % 3 == 0) buf.write(L.thousands);
      buf.write(intPart[i]);
    }
    final frac = parts.length > 1 ? '${L.decimal}${parts[1]}' : '';
    return '${neg ? '-' : ''}$buf$frac';
  }
}

/// Nombre corriente del protocolo STEP a partir del identificador de esquema del archivo.
String stepProtocol(String schema) {
  final s = schema.toUpperCase();
  if (s.contains('AP242') || s.contains('MANAGED_MODEL_BASED'))
    return 'STEP AP242';
  if (s.contains('AUTOMOTIVE_DESIGN')) return 'STEP AP214';
  if (s.contains('CONFIG_CONTROL') || s.contains('AP203')) return 'STEP AP203';
  if (s.contains('AP214')) return 'STEP AP214';
  return s.isEmpty ? '' : 'STEP';
}

/// Densidades habituales para estimar la masa (g/cm³).
List<(String, double)> get kMaterials => [
  (tr('Acero'), 7.85),
  (tr('Acero inoxidable'), 8.0),
  (tr('Aluminio'), 2.70),
  (tr('Latón'), 8.50),
  (tr('Cobre'), 8.96),
  (tr('Titanio'), 4.51),
  (tr('Plástico ABS'), 1.05),
  (tr('Nailon'), 1.14),
];
