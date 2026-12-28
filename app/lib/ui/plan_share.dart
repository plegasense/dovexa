/// Compartir o guardar un dibujo: el archivo original, imagen o PDF de lo que se ve,
/// PDF del dibujo entero o, en un plano con capas, DXF de las visibles.
library;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../io/dxf_writer.dart';
import '../io/loader.dart' show extraFilesDir;
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/lines.dart';
import '../model/mesh.dart';
import '../model/plan_export.dart';
import '../render/camera.dart';
import 'drawing_tools.dart' show DrawingController;
import 'plan_sheet.dart';
import 'plan_tools.dart';
import 'recents.dart';
import 'stl_tools.dart' show dovexaSheet, sheetTitle;
import 'theme.dart';

const _channel = MethodChannel('dovexa/intent');

enum _Kind { original, png, pdf, pdfAll, dxf, scaled }

/// El archivo abierto y los que se le añadieron (texturas, .bin, .mtl).
/// Si Android vació la caché, vale la copia de Recientes; si no la hay (más de 50 MB),
/// el primero no existe y se avisa con [originalGone].
List<String> originalFiles(String path) {
  final main = File(path).existsSync() ? path : RecentsStore.copies[path] ?? path;
  final extra = Directory(extraFilesDir(path));
  return [main, if (extra.existsSync()) for (final f in extra.listSync().whereType<File>()) f.path];
}

String originalGone() => tr('El archivo ya no está en Dovexa. Vuelve a abrirlo desde su carpeta.');

/// A otra app, sin tocarlos.
Future<void> shareFiles(List<String> paths) => _channel.invokeMethod<void>('shareFiles', paths);

/// [b] ensanchada con los rótulos a la vista: no entran en [DrawingDocument.viewBounds] y los de
/// fuera de la geometría (nombres de vista, notas) se quedarían sin salir.
Bounds _withTexts(DrawingDocument doc, Bounds b) {
  final hidden = {
    for (final g in doc.lines.groups)
      if (!g.visible) (g.name, g.gate),
  };
  final all = doc.lines.bounds;
  var x0 = b.min[0], y0 = b.min[1], x1 = b.max[0], y1 = b.max[1];
  for (final t in doc.texts) {
    if (t.text.trim().isEmpty || hidden.contains((t.layer, t.gate))) continue;
    if (doc.farObjects && (t.x < all.min[0] || t.x > all.max[0] || t.y < all.min[1] || t.y > all.max[1])) continue;
    final widths = t.lineWidths;
    final w = widths.reduce(math.max), step = t.emHeight * 1.17, last = (widths.length - 1) * step;
    final top = switch (t.alignY) {
      TextAnchor.baseline => t.height,
      TextAnchor.bottom => t.height + last,
      TextAnchor.middle => (last + t.height) / 2,
      TextAnchor.top => 0.0,
    };
    final r = t.rotation * math.pi / 180, c = math.cos(r), s = math.sin(r);
    var left = double.infinity, low = double.infinity, right = -double.infinity, high = -double.infinity;
    for (final u in [-w * t.alignX / 2, w * (1 - t.alignX / 2)]) {
      for (final v in [top, top - last - t.height]) {
        final x = t.x + u * c - v * s, y = t.y + u * s + v * c;
        left = math.min(left, x);
        right = math.max(right, x);
        low = math.min(low, y);
        high = math.max(high, y);
      }
    }
    final clip = t.clip;
    if (clip != null) {
      left = math.max(left, clip.$1);
      low = math.max(low, clip.$2);
      right = math.min(right, clip.$3);
      high = math.min(high, clip.$4);
      if (left > right || low > high) continue;
    }
    x0 = math.min(x0, left);
    y0 = math.min(y0, low);
    x1 = math.max(x1, right);
    y1 = math.max(y1, high);
  }
  return Bounds([x0, y0, b.min[2]], [x1, y1, b.max[2]]);
}

/// Cámara y vista (en puntos) que recogen el dibujo entero, con el mismo giro que [from].
(OrbitCamera, Size) wholeView(DrawingDocument doc, OrbitCamera from) {
  final b = _withTexts(doc, doc.viewBounds);
  final co = math.cos(from.yaw + math.pi / 2).abs(), si = math.sin(from.yaw + math.pi / 2).abs();
  final wide = b.size[0] * co + b.size[1] * si, tall = b.size[0] * si + b.size[1] * co;
  final aspect = wide > 0 && tall > 0 ? (wide / tall).clamp(0.05, 20.0) : 1.0;
  // 1000 puntos en el lado largo: los rótulos de las medidas quedan legibles en una A4.
  final view = aspect >= 1 ? Size(1000, 1000 / aspect) : Size(1000 * aspect, 1000);
  final cam = OrbitCamera()
    ..ortho = from.ortho
    ..yaw = from.yaw
    ..pitch = from.pitch
    ..fovY = from.fovY
    ..aspect = aspect
    ..fitPlane(b, margin: 1.1);
  return (cam, view);
}

/// Más trazos visibles que estos y el DXF (más de 120 MB) no cabe en la memoria del teléfono.
const maxDxfSegments = 1000000;

/// [view]: tamaño del visor en puntos de pantalla. [files]: ver [originalFiles].
/// Un plano con capas trae [plan]; en los demás dibujos, [measure] es la medida a la vista.
Future<void> showDrawingShareSheet(
  BuildContext context,
  DrawingDocument doc,
  OrbitCamera cam,
  Size view,
  List<String> files, {
  PlanController? plan,
  DrawingController? draw,
  ExportMark? measure,
}) => dovexaSheet(context, _ShareSheet(doc, cam, view, files, plan, measure, draw));

class _ShareSheet extends StatefulWidget {
  const _ShareSheet(this.doc, this.cam, this.view, this.files, this.plan, this.measure, this.draw);
  final DrawingDocument doc;
  final OrbitCamera cam;
  final Size view;
  final List<String> files;
  final PlanController? plan;
  final ExportMark? measure;
  final DrawingController? draw;

  @override
  State<_ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<_ShareSheet> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool _marks = true;
  _Kind? _busy;
  String? _error;

  int get _measures => widget.plan?.saved.length ?? (widget.measure == null ? 0 : 1);

  String get _fileName {
    final doc = widget.doc;
    var base = doc.name.replaceAll(RegExp(r'\.[^.]*$'), '');
    if (doc.sheet >= 0) base = '$base-${doc.sheets[doc.sheet]}';
    return base.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
  }

  Future<Uint8List> _make(_Kind kind) async {
    final plan = widget.plan;
    if (kind == _Kind.dxf) {
      // Un momento para que se vea que está trabajando.
      await Future<void>.delayed(const Duration(milliseconds: 60));
      return writeDxf(widget.doc, insUnits: plan!.units.chosenInsUnits);
    }
    var (cam, view) = kind == _Kind.pdfAll ? wholeView(widget.doc, widget.cam) : (widget.cam, widget.view);
    final paper = kind != _Kind.png;
    // Rótulos y medidas tienen un tamaño fijo en puntos: con 700 en el lado largo se leen en una A4.
    if (paper && view.longestSide > 700) view = view * (700 / view.longestSide);
    final pxPerUnit = view.height / (2 * cam.distance * math.tan(cam.fovY / 2));
    final marks = _marks && _measures > 0;
    final drawing = buildExport(
      widget.doc,
      matrix: cam.projection(view.width / view.height) * cam.viewMatrix(),
      width: view.width,
      height: view.height,
      pxPerUnit: pxPerUnit,
      marks: !marks ? const [] : plan?.exportMarks(pxPerUnit) ?? [widget.measure!],
      foot: marks && plan != null && plan.scale != 1 ? plan.scaleText : null,
      paper: paper,
    );
    return (await _channel.invokeMethod<Uint8List>('render', drawing))!;
  }

  /// Unidades reales de un punto del dibujo en milímetros; null si el plano no dice su unidad.
  double? get _mmPerUnit {
    final plan = widget.plan;
    if (plan != null) {
      if (widget.doc.sheet >= 0) return plan.paperUnit?.mmPerUnit;
      return plan.units.unitDeclared ? plan.units.unit.mmPerUnit * plan.scale : null;
    }
    final d = widget.draw;
    if (d == null) return null;
    if (widget.doc.sheet >= 0) {
      return switch (widget.doc.paperUnit) {
        0 => 25.4,
        1 => 1.0,
        _ => null,
      };
    }
    return d.unitDeclared ? d.unit.mmPerUnit : null;
  }

  Future<void> _openSheet() async {
    final plan = widget.plan;
    var (cam, view) = wholeView(widget.doc, widget.cam);
    if (view.longestSide > 700) view = view * (700 / view.longestSide);
    final pxPerUnit = view.height / (2 * cam.distance * math.tan(cam.fovY / 2));
    final marks = _marks && _measures > 0;
    final drawing = buildExport(
      widget.doc,
      matrix: cam.projection(view.width / view.height) * cam.viewMatrix(),
      width: view.width,
      height: view.height,
      pxPerUnit: pxPerUnit,
      marks: !marks ? const [] : plan?.exportMarks(pxPerUnit) ?? [widget.measure!],
      paper: true,
    );
    final nav = Navigator.of(context);
    nav.pop();
    await nav.push(MaterialPageRoute<void>(builder: (_) => PlanSheetPage(drawing, pxPerUnit, _mmPerUnit, _fileName, layout: widget.doc.sheet >= 0, blank: widget.doc.lines.groups.isNotEmpty && !widget.doc.lines.groups.any((g) => g.visible) && !widget.doc.fills.any((f) => f.visible), someHidden: widget.doc.hiddenDropped > 0 || widget.doc.lines.groups.any((g) => !g.visible))));
  }

  Future<void> _run(_Kind kind, {bool save = false}) async {
    if (_busy != null) return;
    if (kind == _Kind.scaled) return _openSheet();
    setState(() {
      _busy = kind;
      _error = null;
    });
    try {
      var done = true;
      String? saved; // dónde se guardó
      final original = kind == _Kind.original;
      final pdf = kind == _Kind.pdf || kind == _Kind.pdfAll;
      final source = widget.files.first;
      final mime = switch (kind) {
        _Kind.original => 'application/octet-stream',
        _Kind.png => 'image/png',
        _Kind.dxf => 'application/dxf',
        _ => 'application/pdf',
      };
      if (original && !File(source).existsSync()) {
        setState(() => _error = originalGone());
        done = false;
      } else if (original && !save) {
        await shareFiles(widget.files);
      } else {
        // El original no se carga en memoria: se copia de archivo a archivo.
        final bytes = original ? null : await _make(kind);
        final name = original ? source.split('/').last : '$_fileName.${pdf ? 'pdf' : kind.name}';
        Future<bool> store() async {
          saved = await _channel.invokeMethod<String>('save', {
            'name': name,
            'mime': mime,
            'path': original ? source : null,
            'bytes': bytes,
          });
          return saved != null;
        }

        if (save) {
          done = await store();
        } else if (pdf) {
          // El PDF se enseña antes: ahí se elige compartirlo o guardarlo.
          done = await _preview(bytes!, store) != null;
        }
        if (done && saved == null) {
          await _channel.invokeMethod<void>('share', {'name': name, 'mime': mime, 'bytes': bytes});
        }
      }
      if (done && mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        final uri = saved;
        if (uri != null) {
          messenger.showSnackBar(
            SnackBar(
              content: Text(tr('Guardado')),
              persist: false,
              action: pdf || kind == _Kind.png
                  ? SnackBarAction(
                      label: tr('Abrir'),
                      onPressed: () => _channel.invokeMethod<void>('view', {'uri': uri, 'mime': mime}),
                    )
                  : null,
            ),
          );
        }
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Compartir: $e');
      if (mounted) setState(() => _error = tr('No se ha podido preparar el archivo.'));
    }
    if (mounted) setState(() => _busy = null);
  }

  /// La hoja tal como saldrá. Devuelve true si se guardó, false para compartirla, null si se cierra.
  /// Cancelar el guardado deja la vista previa abierta.
  Future<bool?> _preview(Uint8List pdf, Future<bool> Function() store) async {
    Uint8List? page;
    try {
      page = await _channel.invokeMethod<Uint8List>('preview', pdf);
    } catch (e) {
      if (kDebugMode) debugPrint('Vista previa: $e'); // sin ella se puede compartir y guardar igual
    }
    if (!mounted) return null;
    return showDialog<bool>(
      context: context,
      // Tapa también los márgenes del sistema: si no, asoma la hoja de detrás.
      useSafeArea: false,
      builder: (context) => Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(title: Text(tr('Vista previa'))),
          body: page == null
              ? Center(child: Text(tr('No se puede mostrar la vista previa.')))
              : InteractiveViewer(
                  maxScale: 8,
                  child: Center(
                    child: Padding(padding: const EdgeInsets.all(12), child: Image.memory(page)),
                  ),
                ),
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.download_rounded),
                      label: Text(tr('Guardar')),
                      onPressed: () async {
                        try {
                          if (await store() && context.mounted) Navigator.pop(context, true);
                        } catch (e) {
                          if (kDebugMode) debugPrint('Guardar: $e');
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(tr('No se ha podido preparar el archivo.'))),
                            );
                          }
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.ios_share_rounded),
                      label: Text(tr('Compartir')),
                      onPressed: () => Navigator.pop(context, false),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool get _tooBigForDxf {
    final lines = widget.doc.lines;
    final vertices = lines.groups.isEmpty
        ? lines.vertexCount
        : lines.groups.fold(0, (n, g) => g.visible ? n + g.unbrokenCount : n);
    return vertices ~/ 2 > maxDxfSegments;
  }

  Widget _row(_Kind kind, IconData icon, String title, String sub, {bool enabled = true}) => ListTile(
    enabled: enabled,
    contentPadding: EdgeInsets.zero,
    leading: _busy == kind
        ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
        : Icon(icon, color: enabled ? DT.orange : DT.muted),
    title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
    subtitle: Text(sub, style: const TextStyle(color: DT.muted, fontSize: 12.5)),
    trailing: kind == _Kind.scaled
        ? const Icon(Icons.chevron_right_rounded, color: DT.muted) // abre sus ajustes; no guarda directamente
        : IconButton(
            icon: const Icon(Icons.download_rounded),
            tooltip: '${tr('Guardar')}: $title', // si no, los cuatro se llaman igual
            onPressed: enabled ? () => _run(kind, save: true) : null,
          ),
    onTap: () => _run(kind),
  );

  @override
  Widget build(BuildContext context) {
    final tooBig = widget.plan != null && _tooBigForDxf;
    return Material(
      type: MaterialType.transparency,
      // La barra a la vista: con la letra grande no se notaba que hay más debajo.
      child: Scrollbar(
        controller: _scroll,
        thumbVisibility: true,
        child: SingleChildScrollView(
          controller: _scroll,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              sheetTitle(tr('Compartir')),
              _row(
                _Kind.original,
                Icons.insert_drive_file_outlined,
                tr('El archivo original'),
                widget.files.first.split('/').last,
              ),
              _row(_Kind.png, Icons.image_outlined, tr('Imagen'), tr('Lo que se ve ahora')),
              _row(
                _Kind.pdf,
                Icons.picture_as_pdf_outlined,
                'PDF',
                tr('Lo que se ve ahora, en papel blanco'),
              ),
              _row(
                _Kind.pdfAll,
                Icons.fit_screen_outlined,
                tr('PDF de todo el dibujo'),
                tr('Entero, aunque ahora veas solo una parte'),
              ),
              _row(
                _Kind.scaled,
                Icons.straighten_outlined,
                tr('PDF a escala'),
                tr('Papel, escala y marco a tu gusto'),
              ),
              if (widget.plan != null)
                _row(
                  _Kind.dxf,
                  Icons.polyline_outlined,
                  tr('DXF de las capas visibles'),
                  tooBig ? tr('Demasiados trazos: apaga alguna capa') : tr('Líneas, arcos y textos'),
                  enabled: !tooBig,
                ),
              if (_measures > 0)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('Con las medidas')),
                  // En pantalla solo se ve la última: se dice cuántas van.
                  subtitle: Text(
                    _measures > 1
                        ? tr('Las {n}, en la imagen y el PDF', {'n': _measures})
                        : tr('En la imagen y el PDF'),
                    style: const TextStyle(color: DT.muted, fontSize: 12.5),
                  ),
                  value: _marks,
                  onChanged: (v) => setState(() => _marks = v),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(_error!, style: const TextStyle(color: DT.orangeSoft)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
