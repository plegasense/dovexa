import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

import '../l10n/l10n.dart';
import 'compare_page.dart' show ComparePage;
import 'home_view.dart' show iconForExt;
import 'stl_tools.dart' show dovexaSheet, sheetTitle;
import 'theme.dart';

/// Ejemplo elegido en la lista (ruta ya en disco); lo abre el visor.
final sampleRequest = ValueNotifier<String?>(null);

const _folder = 'dovexa_ejemplos';

/// Los ejemplos no entran en recientes ni cuentan como archivo propio.
bool isSample(String path) => File(path).parent.path.endsWith('/$_folder');

/// La pieza de Dovexa en un archivo de cada tipo (assets/samples, generados por tools/make_samples.py).
List<(String, String)> get _samples => [
      ('step', tr('Pieza CAD')),
      ('stl', tr('Malla 3D')),
      ('dxf', tr('Plano con capas y cotas')),
      ('svg', tr('Dibujo para corte')),
      ('gcode', tr('Impresión por capas')),
      ('nc', tr('Mecanizado CNC')),
      ('ply', tr('Nube de puntos en color')),
    ];

/// Pares para probar Comparar: la revisión A es el ejemplo de siempre y la B cambia un taladro, la altura de la tapa, etc.
List<(String, String)> get _pairs => [
      ('dxf', tr('Dos revisiones de un plano')),
      ('stl', tr('Dos versiones de una pieza 3D')),
      ('nc', tr('Dos programas de mecanizado')),
    ];

Future<File> _copy(String asset, String name) async {
  final data = await rootBundle.load('assets/samples/$asset');
  final dir = Directory('${(await getApplicationSupportDirectory()).path}/$_folder');
  await dir.create(recursive: true);
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
  return file;
}

Future<void> _choosePair(BuildContext context, String ext) async {
  final nav = Navigator.of(context);
  nav.pop();
  final a = await _copy('dovexa.$ext', 'dovexa_revA.$ext');
  final b = await _copy('dovexa_b.$ext', 'dovexa_revB.$ext');
  await nav.push(MaterialPageRoute(builder: (_) => ComparePage(pathA: a.path, pathB: b.path)));
}

Future<void> _choose(BuildContext context, String ext) async {
  Navigator.of(context).pop();
  final data = await rootBundle.load('assets/samples/dovexa.$ext');
  final dir = Directory('${(await getApplicationSupportDirectory()).path}/$_folder');
  await dir.create(recursive: true);
  final file = File('${dir.path}/dovexa.$ext');
  await file.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
  sampleRequest.value = file.path;
}

Future<void> showSamplesSheet(BuildContext context) => dovexaSheet(
      context,
      Builder(
        builder: (ctx) => SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              sheetTitle(tr('Archivos de ejemplo')),
              for (final (ext, title) in _samples)
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _choose(ctx, ext),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    child: Row(
                      children: [
                        Icon(iconForExt(ext == 'ply' ? 'xyz' : ext), color: DT.orangeSoft, size: 20),
                        const SizedBox(width: 14),
                        Expanded(child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
                        Text(ext == 'gcode' ? 'G-code' : ext.toUpperCase(),
                            style: const TextStyle(fontSize: 13, color: DT.muted)),
                      ],
                    ),
                  ),
                ),
              sheetTitle(tr('Para comparar')),
              for (final (ext, title) in _pairs)
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _choosePair(ctx, ext),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    child: Row(
                      children: [
                        const Icon(Icons.compare_rounded, color: DT.orangeSoft, size: 20),
                        const SizedBox(width: 14),
                        Expanded(child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
                        Text(ext.toUpperCase(), style: const TextStyle(fontSize: 13, color: DT.muted)),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
