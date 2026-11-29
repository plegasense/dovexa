/// Búsqueda de textos en un plano.
library;

import 'lines.dart';

const _accents = {
  'a': 'áàâäãåāăą', 'c': 'çćĉċč', 'd': 'ďđ', 'e': 'éèêëēĕėęě', 'g': 'ĝğġģ', 'i': 'íìîïĩīĭįı', 'l': 'ĺļľłŀ', //
  'n': 'ñńņň', 'o': 'óòôöõøōŏő⌀', 'r': 'ŕŗř', 's': 'śŝşšș', 't': 'ţťŧț', 'u': 'úùûüũūŭůűų', 'y': 'ýÿŷ', 'z': 'źżž',
};

final _plain = {
  for (final e in _accents.entries)
    for (final r in e.value.runes) r: e.key.codeUnitAt(0),
};

/// Sin mayúsculas, acentos ni saltos de línea: «Cimentacion» encuentra «CIMENTACIÓN».
String foldText(String s) => String.fromCharCodes([
  for (final r in s.toLowerCase().runes)
    if (r < 0x300 || r > 0x36F) _plain[r] ?? r,
]).replaceAll(RegExp(r'\s+'), ' ');

/// Los textos que contienen [query], de arriba abajo y de izquierda a derecha.
List<DrawingText> findTexts(Iterable<DrawingText> texts, String query) {
  final q = foldText(query).trim();
  if (q.isEmpty) return const [];
  return [
    for (final t in texts)
      if (foldText(t.text).contains(q)) t,
  ]..sort((a, b) => a.y != b.y ? b.y.compareTo(a.y) : a.x.compareTo(b.x));
}
