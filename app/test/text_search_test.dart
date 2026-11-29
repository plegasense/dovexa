import 'package:dovexa/model/lines.dart';
import 'package:dovexa/model/text_search.dart';
import 'package:flutter_test/flutter_test.dart';

DrawingText _t(String s, [double x = 0, double y = 0]) => DrawingText(x, y, 1, 0, s);

void main() {
  test('sin mayúsculas, acentos ni saltos de línea', () {
    final texts = [_t('CIMENTACIÓN'), _t('Muro de\ncontención'), _t('⌀12'), _t('İZMİR'), _t('Фундамент')];
    expect(findTexts(texts, 'cimentacion').single.text, 'CIMENTACIÓN');
    expect(findTexts(texts, 'de contencion').single.text, 'Muro de\ncontención');
    expect(findTexts(texts, 'ø12').single.text, '⌀12');
    expect(findTexts(texts, 'izmir').single.text, 'İZMİR');
    expect(findTexts(texts, 'фунд').single.text, 'Фундамент');
    expect(findTexts(texts, '  '), isEmpty);
    expect(findTexts(texts, 'viga'), isEmpty);
  });

  test('se recorren de arriba abajo y de izquierda a derecha', () {
    final texts = [_t('P3', 0, 0), _t('P2', 9, 5), _t('P1', 1, 5)];
    expect(findTexts(texts, 'p').map((t) => t.text), ['P1', 'P2', 'P3']);
  });
}
