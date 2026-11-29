import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:dovexa/io/dxf_loader.dart';
import 'package:dovexa/model/lines.dart';

void main() {
  test('una spline guardada por sus puntos de paso sale curva', () {
    // Cuarto de círculo de radio 100 con sus tangentes, sin puntos de control.
    const a = 100 * math.sqrt1_2;
    final dxf = [
      '0', 'SECTION', '2', 'ENTITIES', '0', 'SPLINE', '71', '3', //
      '12', '0', '22', '1', '13', '-1', '23', '0',
      '11', '100', '21', '0', '11', '$a', '21', '$a', '11', '0', '21', '100',
      '0', 'ENDSEC', '0', 'EOF',
    ].join('\n');
    final (lines, _) = parseDxfBytes(utf8.encode(dxf), 'a.dxf').build();
    final s = lines.vertices;
    expect(lines.vertexCount, greaterThan(40));
    for (var i = 0; i + 1 < s.length; i += LineSet.floatsPerVertex) {
      expect(math.sqrt(s[i] * s[i] + s[i + 1] * s[i + 1]), closeTo(100, 0.5));
    }
  });
}
