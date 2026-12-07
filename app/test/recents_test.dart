// Recientes borra archivos propios: se comprueba qué borra y qué no.
import 'dart:io';

import 'package:dovexa/io/loader.dart' show extraBase, extraFilesDir;
import 'package:dovexa/ui/recents.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Dirs extends PathProviderPlatform {
  _Dirs(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => '$root/files';
  @override
  Future<String?> getTemporaryPath() async => '$root/cache';
}

void main() {
  test('dos archivos de igual nombre y tamaño, y limpieza de la caché', () async {
    final root = Directory.systemTemp.createTempSync('recientes_test').path;
    addTearDown(() => Directory(root).deleteSync(recursive: true));
    PathProviderPlatform.instance = _Dirs(root);
    Directory('$root/files').createSync();
    extraBase = '$root/files';
    addTearDown(() => extraBase = null);
    File put(String path, String text) => File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(text);

    final a = put('$root/cache/file_picker/1/m.gltf', 'AAAA');
    put('${extraFilesDir(a.path)}/m.bin', 'x');
    await RecentsStore.add(a.path);
    // El que está a la vista no se toca.
    expect(a.existsSync(), isTrue);
    final copyA = RecentsStore.copies[a.path]!;
    expect(File('${extraFilesDir(copyA)}/m.bin').existsSync(), isTrue);

    final b = put('$root/cache/file_picker/2/m.gltf', 'BBBB');
    await RecentsStore.add(b.path);
    final list = await RecentsStore.load();
    expect(list.map((r) => File(r.path).readAsStringSync()), ['BBBB', 'AAAA']);
    expect(list.last.path, copyA);
    // Del anterior se va lo de la caché y queda su copia con lo añadido.
    expect(a.parent.existsSync(), isFalse);
    expect(Directory(extraFilesDir(a.path)).existsSync(), isFalse);
    expect(File('${extraFilesDir(copyA)}/m.bin').existsSync(), isTrue);

    // El mismo contenido por otra ruta no se repite.
    final again = put('$root/cache/file_picker/3/m.gltf', 'AAAA');
    await RecentsStore.add(again.path);
    expect((await RecentsStore.load()).map((r) => File(r.path).readAsStringSync()), ['AAAA', 'BBBB']);
    expect(b.existsSync(), isFalse);

    // Un archivo de fuera de la app nunca se borra.
    final mine = put('$root/mios/p.stl', 'p');
    await RecentsStore.add(mine.path);
    for (var i = 0; i < 13; i++) {
      await RecentsStore.add(put('$root/cache/file_picker/n$i/f$i.stl', '$i').path);
    }
    expect(mine.existsSync(), isTrue);
    expect((await RecentsStore.load()).length, 12);
    expect(File(copyA).existsSync(), isFalse);
    expect(Directory(extraFilesDir(copyA)).existsSync(), isFalse);
  });
}
