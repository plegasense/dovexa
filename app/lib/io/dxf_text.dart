/// Códigos de control de los textos DXF: de lo guardado en el archivo a lo que se lee en pantalla.
library;

final _unicode = RegExp(r'\\U\+([0-9A-Fa-f]{4})');
final _percent = RegExp(r'%%(\d{3}|[dDpPcCuUoOkK%])');
final _indent = RegExp(r'(?:^x?|,)([il])([^,]*)');

String _symbols(String s) => s.replaceAllMapped(_percent, (m) {
  final k = m[1]!;
  return switch (k.toLowerCase()) {
    'd' => '°',
    'p' => '±',
    'c' => 'Ø',
    '%' => '%',
    'u' || 'o' || 'k' => '', // subrayado, línea superior y tachado
    _ => String.fromCharCode(int.parse(k)),
  };
});

/// TEXT, ATTRIB y ATTDEF: `%%c`, `%%d`, `%%p`… y `\U+XXXX`.
String dxfPlainText(String s) => _symbols(
  s.replaceAllMapped(
    _unicode,
    (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)),
  ),
);

/// MTEXT: además, saltos de línea, fracciones y códigos de formato (que se quitan).
///
/// En [indents] deja la sangría de la primera línea de cada párrafo, en unidades del texto.
/// Se guarda así, salvo con `\px…`, que va en veces la altura de letra ([charHeight]).
String mtextPlain(String s, {List<double>? indents, double charHeight = 1}) {
  final out = StringBuffer();
  var first = 0.0, left = 0.0;
  void newLine() {
    indents?.add(left + first);
    out.write('\n');
  }

  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (c == '{' || c == '}') continue; // agrupan formato
    if (c == '^' && i + 1 < s.length) {
      final n = s[++i];
      if (n == 'J') {
        newLine();
        continue;
      }
      out.write(switch (n) {
        'I' => ' ',
        'M' => '',
        ' ' => '^',
        _ => '^$n',
      });
      continue;
    }
    if (c != r'\' || i + 1 >= s.length) {
      out.write(c);
      continue;
    }
    final n = s[++i];
    switch (n) {
      case r'\' || '{' || '}':
        out.write(n);
      case 'P' || 'N' || 'X':
        newLine();
      case '~':
        out.write('\u00A0');
      case 'L' || 'l' || 'O' || 'o' || 'K' || 'k':
        break;
      case 'U':
        final m = _unicode.matchAsPrefix(s, i - 1);
        if (m == null) {
          out.write(r'\U');
        } else {
          out.writeCharCode(int.parse(m[1]!, radix: 16));
          i = m.end - 1;
        }
      case 'S': // apilado: tolerancia o fracción «arriba^abajo;»
        final parts = [StringBuffer()];
        for (i++; i < s.length && s[i] != ';'; i++) {
          if (s[i] == r'\' && i + 1 < s.length) {
            parts.last.write(s[++i]);
          } else if (parts.length == 1 && '^/#'.contains(s[i])) {
            parts.add(StringBuffer());
          } else {
            parts.last.write(s[i]);
          }
        }
        final v = [
          for (final p in parts)
            if (p.toString().trim().isNotEmpty) p.toString().trim(),
        ];
        // «1½» se escribe 1\S1/2; : sin espacio se leería 11/2.
        if (v.length == 2 && RegExp(r'\d$').hasMatch(out.toString())) {
          out.write(' ');
        }
        out.write(v.join('/'));
      case 'p': // propiedades del párrafo; valen también para los siguientes
        final end = s.indexOf(';', i + 1);
        final body = s.substring(i + 1, end < 0 ? s.length : end);
        for (final m in _indent.allMatches(body)) {
          var v = (double.tryParse(m[2]!) ?? 0) * (body.startsWith('x') ? charHeight : 1);
          if (!(v.abs() < 1e9)) v = 0; // ni infinitos ni disparates
          m[1] == 'i' ? first = v : left = v;
        }
        i = end < 0 ? s.length : end;
      case 'f' || 'F' || 'H' || 'W' || 'Q' || 'T' || 'A' || 'C' || 'c':
        final end = s.indexOf(';', i + 1);
        i = end < 0 ? s.length : end;
      default:
        out.write('\\$n');
    }
  }
  indents?.add(left + first);
  return _symbols(out.toString());
}
