import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import '../l10n/l10n.dart';
import '../model/vector_info.dart';
import 'dxf_loader.dart';
import 'iso_run.dart';

// core/src/dovexa_dwg.c: LibreDWG escribe lo que dibuja el intérprete de DXF.
@Native<Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Int32)>(symbol: 'dovexa_dwg_to_dxf')
external int _dwgToDxf(Pointer<Utf8> input, Pointer<Utf8> output, int timeoutSeconds);

/// Un DWG que no se puede abrir; [message] ya viene traducido.
class DwgError implements Exception {
  DwgError(this.message);
  final String message;
  @override
  String toString() => message;
}

Future<DxfData> loadDwg(String path, {int? sheet}) => isoRun(() => parseDwg(path, sheet: sheet));

DxfData parseDwg(String path, {int timeoutSeconds = 60, int? sheet}) {
  final dir = Directory.systemTemp.createTempSync('dovexa_dwg');
  try {
    final dxf = '${dir.path}/plano.dxf';
    final cin = path.toNativeUtf8(), cout = dxf.toNativeUtf8();
    final int code;
    try {
      code = _dwgToDxf(cin, cout, timeoutSeconds);
    } finally {
      malloc
        ..free(cin)
        ..free(cout);
    }
    if (code != 0) {
      final reason = switch (code) {
        // Con una versión conocida no es cuestión de formato: el archivo está mal.
        1 when !_versions.containsKey(_magic(path)) => tr('no es un DWG o su versión no se admite'),
        4 => tr('tarda demasiado en leerse'),
        5 => tr('está protegido con contraseña'),
        6 => tr('no hay memoria o espacio suficiente'),
        _ => tr('el archivo está dañado o incompleto'),
      };
      throw DwgError(
        tr('No se puede leer este plano: {m}. Pide que lo guarden como DWG 2018 o como DXF.', {'m': reason}),
      );
    }
    final info = _info(path, File('$dxf.info'));
    try {
      final data = parseDxfBytes(File(dxf).readAsBytesSync(), path.split('/').last, plan: true, sheet: sheet)..info = info;
      if (data.viewsHidden > 0) info.count(_kind('VIEWPORT'), data.viewsHidden);
      if (data.hatchOutlines > 0) info.count(_kind('HATCH'), data.hatchOutlines);
      if (data.lineTexts > 0) info.count(tr('textos y símbolos de tipos de línea'), data.lineTexts);
      for (final e in data.missingAt.entries) {
        info.places.putIfAbsent(_kind(e.key), () => []).addAll(e.value);
      }
      info.far = data.farAt;
      return data;
    } on Exception {
      // Se leyó, pero no hay nada que enseñar: se dice qué contiene.
      throw DwgError(sheet != null
          ? tr('Esa presentación no tiene líneas ni textos que se puedan mostrar.')
          : [tr('Este plano no tiene líneas ni textos que se puedan mostrar.'), ...info.warnings].join(' '));
    }
  } finally {
    dir.deleteSync(recursive: true);
  }
}

/// Versión según los seis primeros bytes del archivo.
const _versions = {
  'AC1003': 'R2.6',
  'AC1004': 'R9',
  'AC1006': 'R10',
  'AC1009': 'R11/R12',
  'AC1012': 'R13',
  'AC1014': 'R14',
  'AC1015': '2000',
  'AC1018': '2004',
  'AC1021': '2007',
  'AC1024': '2010',
  'AC1027': '2013',
  'AC1032': '2018',
};

String _magic(String path) {
  try {
    final f = File(path).openSync();
    try {
      return latin1.decode(f.readSync(6));
    } finally {
      f.closeSync();
    }
  } on FileSystemException {
    return '';
  }
}

VectorInfo _info(String path, File report) {
  final v = VectorInfo('DWG');
  final version = _versions[_magic(path)];
  if (version != null) v.generator = 'DWG $version';
  final missing = <String, int>{};
  final files = v.missingFiles;
  // La ruta que guarda el plano es del equipo de quien lo hizo: basta el nombre.
  // En un archivo dañado el nombre puede ser basura.
  String? base(String full) {
    final name = full.split(RegExp(r'[/\\]')).last;
    return name.isNotEmpty && name.length <= 100 && !name.runes.any((r) => r < 32 || r == 0xFFFD) ? name : null;
  }

  for (final line in const LineSplitter().convert(utf8.decode(report.readAsBytesSync(), allowMalformed: true))) {
    final p = line.split('\t');
    if (p[0] == 'missing' && p.length > 2) {
      final name = _kind(p[1]);
      missing[name] = (missing[name] ?? 0) + (int.tryParse(p[2]) ?? 0);
    } else if (const {'xref', 'image', 'underlay'}.contains(p[0]) && p.length > 1) {
      final name = base(p.last.isNotEmpty ? p.last : p[1]);
      if (name != null) files[name] = p[0];
    } else if (p[0] == 'meta' && p.length > 2) {
      if (p[1] == 'updated') {
        // Días julianos: 2451545 es el 1 de enero de 2000. Fuera de lo creíble, nada.
        final days = (int.tryParse(p[2]) ?? 0) - 2451545;
        if (days > -7305 && days < 36525) v.saved = DateTime(2000, 1, 1 + days);
      } else {
        final text = p[2].trim();
        if (text.isNotEmpty && !text.runes.any((r) => r < 32 || r == 0xFFFD)) {
          v.about[p[1]] = text.length > 500 ? '${text.substring(0, 500)}…' : text;
        }
      }
    } else if (p[0] == 'font' && p.length > 1) {
      final name = base(p[1]);
      if (name != null) v.fonts.add(name);
    }
  }
  v.counts.addAll(missing);
  if (missing.isNotEmpty) {
    v.warn(tr('No se dibuja: {l}.', {'l': [for (final e in missing.entries) '${e.key} (${e.value})'].join(', ')}));
  }
  if (files.isNotEmpty) {
    final shown = files.keys.take(6).join(', ');
    v.warn(tr('Faltan archivos que el plano usa: {l}.', {'l': files.length > 6 ? '$shown…' : shown}));
  }
  return v;
}

/// Nombre para el usuario de un tipo de objeto que no se dibuja.
String _kind(String type) {
  if (type == 'DAMAGED') return tr('objetos dañados');
  if (type == 'PROXY') return tr('objetos de otro programa (proxy)');
  if (type == 'POINT') return tr('puntos');
  if (type == 'HATCH') return tr('rayas de sombreado');
  if (type == 'VIEWPORT') return tr('ventanas gráficas 3D o sin datos de vista');
  if (type == 'RAY' || type == 'XLINE') return tr('líneas infinitas');
  if (type == 'MLINE' || type == 'MULTILEADER' || type == 'TOLERANCE') {
    return tr('líneas múltiples, directrices y tolerancias');
  }
  if (type.endsWith('TABLE')) return tr('tablas');
  // Una cota sin su dibujo (la que no guardó el programa que escribió el plano).
  if (type.contains('DIMENSION')) return tr('cotas');
  if (type.endsWith('UNDERLAY') || type.startsWith('OLE') || type == 'IMAGE' || type == 'WIPEOUT') {
    return tr('imágenes y calcos');
  }
  if (type.endsWith('SURFACE') || const {'3DSOLID', 'REGION', 'BODY', 'MESH', 'POLYLINE_MESH', 'POLYLINE_PFACE'}.contains(type)) {
    return tr('sólidos, superficies y mallas 3D');
  }
  return tr('otros objetos');
}
