import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path_provider/path_provider.dart';

import '../io/loader.dart' show extraFilesDir;

/// Archivos abiertos recientemente (se guardan en el propio dispositivo).
class RecentFile {
  RecentFile(this.path, this.name, this.openedAt, [this.src]);
  final String path;
  final String name;
  final DateTime openedAt;

  /// De dónde salió la copia propia: lo que quede allí se borra al abrir otro archivo.
  final String? src;

  String get ext =>
      name.contains('.') ? name.split('.').last.toLowerCase() : '';
}

class RecentsStore {
  /// Rutas que otra vista (Multivista, Comparar) sigue usando: la limpieza de la caché no las borra.
  static final pinned = <String>{};

  static Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/recientes.json');
  }

  static Future<List<RecentFile>> load() async {
    try {
      final f = await _file();
      if (!f.existsSync()) return [];
      final list = jsonDecode(await f.readAsString()) as List;
      return [
        for (final e in list)
          if (File(e['path'] as String).existsSync())
            RecentFile(
              e['path'] as String,
              e['name'] as String,
              DateTime.parse(e['at'] as String),
              e['src'] as String?,
            ),
      ];
    } catch (_) {
      return [];
    }
  }

  /// Los archivos del selector o de «Abrir con» viven en la caché y Android la vacía:
  /// para que Recientes siga funcionando se guarda una copia propia (hasta 50 MB).
  static Future<String> _keep(String path, String name, int size) async {
    final cache = (await getTemporaryDirectory()).path;
    if (!path.startsWith(cache) || size > 50 * 1024 * 1024) return path;
    final base = '${(await getApplicationSupportDirectory()).path}/recientes';
    var dst = '$base/$size/$name';
    // Otro archivo distinto con el mismo nombre y tamaño va a su propia carpeta.
    for (var i = 2; File(dst).existsSync() && !await _same(path, dst); i++) {
      dst = '$base/$size-$i/$name';
    }
    if (!File(dst).existsSync()) {
      File(dst).parent.createSync(recursive: true);
      await File(path).copy(dst);
    }
    // Los archivos que el usuario añadió al modelo (texturas, .bin) siguen al archivo a su copia propia.
    try {
      final from = Directory(extraFilesDir(path));
      if (from.existsSync()) {
        final to = Directory(extraFilesDir(dst))..createSync(recursive: true);
        for (final f in from.listSync().whereType<File>()) {
          await f.copy('${to.path}/${f.path.split('/').last}');
        }
      }
    } catch (_) {}
    return dst;
  }

  /// Copia propia de cada archivo abierto en esta sesión, por si Android vacía la caché.
  static final copies = <String, String>{};

  static Future<bool> _same(String a, String b) async => a == b || await Isolate.run(() => _sameBytes(a, b));

  // Altas en cola: dos seguidas no se pisan al reescribir la lista.
  static Future<void> _queue = Future.value();
  static Future<void> add(String path) => _queue = _queue.then((_) => _add(path)).catchError((_) {});

  static Future<void> _add(String path) async {
    try {
      final all = await load();
      final name = path.split('/').last;
      final size = File(path).lengthSync();
      final kept = await _keep(path, name, size);
      if (kept != path) copies[path] = kept;
      // El selector copia cada archivo a una ruta nueva: se compara por contenido.
      final gone = [
        for (final r in all)
          if (r.path == kept || (r.name == name && File(r.path).lengthSync() == size && await _same(r.path, kept))) r,
      ];
      all.removeWhere(gone.contains);
      all.insert(0, RecentFile(kept, name, DateTime.now(), kept == path ? null : path));
      final shown = all.take(12).toList();
      // Se borra lo propio que ya no hace falta: lo que sale de la lista y, de lo abierto
      // antes, la copia que quedó en la caché. El archivo a la vista no se toca.
      final own = [
        '${(await getApplicationSupportDirectory()).path}/recientes/',
        '${(await getTemporaryDirectory()).path}/',
      ];
      final used = {path, ...pinned, for (final r in shown) r.path};
      final stale = {
        for (final r in [...gone, ...all.skip(12)]) r.path,
        for (final r in [...gone, ...all]) r.src,
      };
      for (final p in stale.nonNulls) {
        if (used.contains(p) || !own.any(p.startsWith)) continue;
        try {
          final ex = Directory(extraFilesDir(p));
          if (ex.existsSync()) ex.deleteSync(recursive: true);
          if (File(p).existsSync()) File(p).deleteSync();
          final dir = File(p).parent; // solo si quedó vacía, y nunca la propia carpeta de la app
          if (!own.contains('${dir.path}/')) dir.deleteSync();
        } catch (_) {}
      }
      final f = await _file();
      await f.writeAsString(
        jsonEncode([
          for (final r in shown)
            {
              'path': r.path,
              'name': r.name,
              'at': r.openedAt.toIso8601String(),
              if (r.path == kept && r.src != null) 'src': r.src,
            },
        ]),
      );
    } catch (_) {
      // Sin historial no pasa nada.
    }
  }
}

bool _sameBytes(String a, String b) {
  final x = File(a).openSync(), y = File(b).openSync();
  try {
    if (x.lengthSync() != y.lengthSync()) return false;
    while (true) {
      final p = x.readSync(1 << 16), q = y.readSync(1 << 16);
      if (p.isEmpty) return true;
      for (var i = 0; i < p.length; i++) {
        if (p[i] != q[i]) return false;
      }
    }
  } finally {
    x.closeSync();
    y.closeSync();
  }
}
