import 'dart:io';

import 'package:dovexa/io/obj_loader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('una referencia no sale de la carpeta del modelo ni del ZIP extraído', () {
    final t = Directory.systemTemp.createTempSync('dovexa_sib').path;
    void make(String p) => File('$t/$p')
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
    make('privado.json');
    make('m/a.png');
    make('m/tex/b.png');
    final sib = SiblingFiles(['$t/m']);
    expect(sib.find('a.png'), '$t/m/a.png');
    expect(sib.find('./tex\\b.png'), '$t/m/tex/b.png');
    expect(sib.find('tex/../a.png'), '$t/m/a.png');
    expect(sib.find('../privado.json'), isNull);
    expect(sib.find('tex/../../privado.json'), isNull);
    expect(sib.find('file://$t/privado.json'), isNull);

    // un ZIP puede traer el modelo y las texturas en carpetas hermanas
    make('dovexa_zip/12/models/m.gltf');
    make('dovexa_zip/12/textures/c.png');
    final zip = SiblingFiles(['$t/dovexa_zip/12/models']);
    expect(zip.find('../textures/c.png'), '$t/dovexa_zip/12/textures/c.png');
    expect(zip.find('../../../privado.json'), isNull);
  });
}
