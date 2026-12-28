import 'package:flutter/material.dart';

import '../model/document.dart';
import '../model/lines.dart';
import 'theme.dart';
import '../l10n/l10n.dart';

/// Panel de capas de un dibujo 2D: visibilidad por capa.
class LayersPanel extends StatefulWidget {
  const LayersPanel({super.key, required this.lines, required this.onChanged, this.fills = const []});
  final LineSet lines;
  final List<DrawingFill> fills;
  final VoidCallback onChanged;

  @override
  State<LayersPanel> createState() => _LayersPanelState();
}

class _LayersPanelState extends State<LayersPanel> {
  /// Los rellenos siguen a su capa: visibles si algún grupo de ese nombre lo está.
  void _sync() {
    final gs = widget.lines.groups;
    for (final f in widget.fills) {
      final same = gs.where((g) => g.name == f.layer);
      f.visible = same.isEmpty || same.any((g) => g.visible);
    }
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final groups = widget.lines.groups;
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    tr('Capas'),
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                ),
                Text(
                  '${groups.length}',
                  style: const TextStyle(color: DT.muted),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: groups.length,
              itemBuilder: (context, i) {
                final g = groups[i];
                return ListTile(
                  dense: true,
                  leading: Icon(
                    g.visible ? Icons.visibility : Icons.visibility_off,
                    size: 20,
                  ),
                  title: Text(g.name, overflow: TextOverflow.ellipsis),
                  subtitle: g.vertexCount > 0
                      ? null
                      : Text(widget.fills.any((f) => f.layer == g.name) ? tr('Rellenos') : tr('textos')),
                  onTap: () {
                    setState(() => g.visible = !g.visible);
                    _sync();
                  },
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                TextButton.icon(
                  onPressed: () {
                    setState(() {
                      for (final g in groups) {
                        g.visible = true;
                      }
                    });
                    _sync();
                  },
                  icon: const Icon(Icons.visibility),
                  label: Text(tr('Todas')),
                ),
                TextButton.icon(
                  onPressed: () {
                    setState(() {
                      for (final g in groups) {
                        g.visible = false;
                      }
                    });
                    _sync();
                  },
                  icon: const Icon(Icons.visibility_off),
                  label: Text(tr('Ninguna')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Capas de un plano: se abren como las dejó su autor; las ocultas se ven y se pueden encender.
class PlanLayersPanel extends StatefulWidget {
  const PlanLayersPanel({super.key, required this.doc, required this.onChanged});
  final DrawingDocument doc;
  final VoidCallback onChanged;

  @override
  State<PlanLayersPanel> createState() => _PlanLayersPanelState();
}

class _PlanLayersPanelState extends State<PlanLayersPanel> {
  String _query = '';

  void _set(bool Function(DrawingLayer) on) {
    setState(() {
      for (final l in widget.doc.layers) {
        l.on = on(l);
      }
    });
    widget.doc.applyLayers();
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final all = widget.doc.layers;
    final q = _query.trim().toLowerCase();
    final shown = q.isEmpty ? all : [for (final l in all) if (l.name.toLowerCase().contains(q)) l];
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: keyboard),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                '${tr('Capas')} · ${all.length}',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search, size: 20),
                  hintText: tr('Buscar capa'),
                ),
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: shown.length,
                itemBuilder: (context, i) {
                  final l = shown[i];
                  return ListTile(
                    dense: true,
                    leading: Container(
                      width: 16,
                      height: 16,
                      decoration: BoxDecoration(
                        color: Color(0xFF000000 | l.color),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    // Dos líneas: en un móvil, muchas capas solo se distinguen por el final.
                    title: Text(l.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: l.frozen
                        ? Text(tr('congelada'))
                        : l.off
                        ? Text(tr('apagada en el archivo'))
                        : null,
                    trailing: Switch(value: l.on, onChanged: (v) => _set((o) => o == l ? v : o.on)),
                    onTap: () => _set((o) => o == l ? !o.on : o.on),
                    onLongPress: () => _set((o) => o == l),
                  );
                },
              ),
            ),
            if (keyboard == 0) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: () => _set((l) => !l.off && !l.frozen),
                      child: Text(tr('Como en el archivo')),
                    ),
                    OutlinedButton(onPressed: () => _set((_) => true), child: Text(tr('Todas'))),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                child: Text(
                  tr('Mantén pulsada una capa para ver solo esa.'),
                  style: const TextStyle(color: DT.muted, fontSize: 12),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
