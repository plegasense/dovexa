import 'package:dovexa/l10n/l10n.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => L.lang = 'es');

  test('puntos y triángulos concuerdan con la cifra', () {
    const cases = {
      'es': ['punto', 'puntos', 'puntos', 'puntos', 'puntos', 'puntos'],
      'pl': ['punkt', 'punkty', 'punktów', 'punktów', 'punkty', 'punktów'],
      'cs': ['bod', 'body', 'bodů', 'bodů', 'bodů', 'bodů'],
      'ru': ['точка', 'точки', 'точек', 'точка', 'точки', 'точек'],
      'uk': ['точка', 'точки', 'точок', 'точка', 'точки', 'точок'],
    };
    cases.forEach((lang, words) {
      L.lang = lang;
      expect([for (final n in [1, 2, 12, 21, 22, 110000]) pointsWord(n)], words, reason: lang);
    });
    L.lang = 'pl';
    expect(trianglesWord(225706), 'trójkątów');
    L.lang = 'ru';
    expect(trianglesWord(3), 'треугольника');
  });
}
