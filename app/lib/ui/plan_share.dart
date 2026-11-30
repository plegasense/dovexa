/// Compartir o guardar un plano: imagen o PDF de lo que se ve, o DXF de las capas visibles.
library;

import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../io/dxf_writer.dart';
import '../l10n/l10n.dart';
import '../model/plan_export.dart';
import '../render/camera.dart';
import 'plan_tools.dart';
import 'stl_tools.dart' show dovexaSheet, sheetTitle;
import 'theme.dart';

const _channel = MethodChannel('dovexa/intent');

enum _Kind { png, pdf, dxf }

/// Más trazos visibles que estos y el DXF (más de 120 MB) no cabe en la memoria del teléfono.
const maxDxfSegments = 1000000;

/// [view]: tamaño del visor en puntos de pantalla.
Future<void> showPlanShareSheet(BuildContext context, PlanController plan, OrbitCamera cam, Size view) =>
    dovexaSheet(context, _ShareSheet(plan, cam, view));

class _ShareSheet extends StatefulWidget {
  const _ShareSheet(this.plan, this.cam, this.view);
  final PlanController plan;
  final OrbitCamera cam;
  final Size view;

  @override
  State<_ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<_ShareSheet> {
  bool _marks = true;
  _Kind? _busy;
  bool _failed = false;

  String get _fileName {
    final doc = widget.plan.doc;
    var base = doc.name.replaceAll(RegExp(r'\.[^.]*$'), '');
    if (doc.sheet >= 0) base = '$base-${doc.sheets[doc.sheet]}';
    return base.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
  }

  Future<Uint8List> _make(_Kind kind) async {
    final c = widget.plan, cam = widget.cam, view = widget.view;
    if (kind == _Kind.dxf) {
      // Un momento para que se vea que está trabajando.
      await Future<void>.delayed(const Duration(milliseconds: 60));
      return writeDxf(c.doc, insUnits: c.units.chosenInsUnits);
    }
    final pxPerUnit = view.height / (2 * cam.distance * math.tan(cam.fovY / 2));
    final marks = _marks && c.saved.isNotEmpty;
    final drawing = buildExport(
      c.doc,
      matrix: cam.projection(view.width / view.height) * cam.viewMatrix(),
      width: view.width,
      height: view.height,
      pxPerUnit: pxPerUnit,
      marks: marks ? c.exportMarks(pxPerUnit) : const [],
      foot: marks && c.scale != 1 ? c.scaleText : null,
      paper: kind == _Kind.pdf,
    );
    return (await _channel.invokeMethod<Uint8List>('render', drawing))!;
  }

  Future<void> _run(_Kind kind, {bool save = false}) async {
    if (_busy != null) return;
    setState(() {
      _busy = kind;
      _failed = false;
    });
    try {
      final bytes = await _make(kind);
      final name = '$_fileName.${kind.name}';
      var done = true;
      if (save) {
        done = await FilePicker.saveFile(fileName: name, bytes: bytes) != null;
      } else {
        await _channel.invokeMethod<void>('share', {
          'name': name,
          'mime': switch (kind) {
            _Kind.png => 'image/png',
            _Kind.pdf => 'application/pdf',
            _Kind.dxf => 'application/dxf',
          },
          'bytes': bytes,
        });
      }
      if (done && mounted) Navigator.pop(context);
    } catch (e) {
      debugPrint('Compartir: $e');
      if (mounted) setState(() => _failed = true);
    }
    if (mounted) setState(() => _busy = null);
  }

  bool get _tooBigForDxf {
    final lines = widget.plan.doc.lines;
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
    trailing: IconButton(
      icon: const Icon(Icons.download_rounded),
      tooltip: tr('Guardar'),
      onPressed: enabled ? () => _run(kind, save: true) : null,
    ),
    onTap: () => _run(kind),
  );

  @override
  Widget build(BuildContext context) {
    final tooBig = _tooBigForDxf;
    return Material(
      type: MaterialType.transparency,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            sheetTitle(tr('Compartir')),
            _row(_Kind.png, Icons.image_outlined, tr('Imagen'), tr('Lo que se ve ahora')),
            _row(_Kind.pdf, Icons.picture_as_pdf_outlined, 'PDF', tr('Lo que se ve ahora, en papel blanco')),
            _row(
              _Kind.dxf,
              Icons.polyline_outlined,
              tr('DXF de las capas visibles'),
              tooBig ? tr('Demasiados trazos: apaga alguna capa') : tr('Líneas, arcos y textos'),
              enabled: !tooBig,
            ),
            if (widget.plan.saved.isNotEmpty)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Con las medidas')),
                // En pantalla solo se ve la última: se dice cuántas van.
                subtitle: Text(
                  widget.plan.saved.length > 1
                      ? tr('Las {n}, en la imagen y el PDF', {'n': widget.plan.saved.length})
                      : tr('En la imagen y el PDF'),
                  style: const TextStyle(color: DT.muted, fontSize: 12.5),
                ),
                value: _marks,
                onChanged: (v) => setState(() => _marks = v),
              ),
            if (_failed)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(tr('No se ha podido preparar el archivo.'), style: const TextStyle(color: DT.orangeSoft)),
              ),
          ],
        ),
      ),
    );
  }
}
