import 'package:dovexa/l10n/l10n.dart';
import 'package:dovexa/model/cloud_info.dart';
import 'package:dovexa/model/unit_system.dart';
import 'package:dovexa/ui/plan_tools.dart';
import 'package:dovexa/ui/stl_tools.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() {
    L.lang = 'es';
    Units.system = UnitSystem.auto;
  });

  test('medida tecleada con separador de miles', () {
    for (final t in ['1.234,5', '1,234.5', '1 234,5', '1234.5']) {
      expect(parseTyped(t), 1234.5, reason: t);
    }
    expect(parseTyped('12,5'), 12.5);
    expect(parseTyped('abc'), isNull);
  });

  test('¿cabe?: frases completas, con el eje en mayúscula y sin marcadores sueltos', () {
    for (final lang in L.names.keys) {
      L.lang = lang;
      for (final axis in [null, 'X']) {
        for (final fits in [true, false]) {
          final s = fitMessage(FitResult(axis, [1, 1, 1], fits, fits ? 0 : 5), kBeds.first);
          expect(s, isNot(contains('{')), reason: '$lang $axis $fits');
          if (axis != null) expect(s, contains('X'), reason: lang);
        }
      }
    }
  });

  test('porcentaje según el idioma', () {
    L.lang = 'tr';
    expect(pct(50), '%50');
    L.lang = 'id';
    expect(pct(50), '50%');
    L.lang = 'de';
    expect(pct(50), '50 %');
  });

  test('nube en pies con «Métrico» elegido pasa a metros', () {
    final i = CloudInfo('LAS')
      ..unit = 'ft'
      ..mmPerUnit = 304.8;
    Units.system = UnitSystem.metric;
    expect(Units.cloudFactor(i), closeTo(0.3048, 1e-9));
    expect(Units.cloudLabel(i), ' m');
    Units.system = UnitSystem.imperial;
    expect(Units.cloudFactor(i), 1);
    expect(Units.cloudLabel(i), ' ft');
  });
}
