import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/l10n.dart';

import '../render/camera.dart';
import 'compare_page.dart';
import 'glass.dart';
import 'home_view.dart' show iconForExt;
import 'plan_share.dart' show originalFiles, originalGone, shareFiles;
import 'recents.dart';
import 'stl_tools.dart' show sidePanel;
import 'theme.dart';
import 'viewer_page.dart';

/// Piezas que se ven a la vez: las mismas en todos los dispositivos.
const kMaxViews = 3;

String _name(String p) => p.split('/').last;

/// Nombre acortado por el medio: el final (la extensión, el número de versión) es lo que distingue.
String _tabName(String p, int max) {
  final s = _name(p);
  return s.length <= max ? s : '${s.substring(0, max ~/ 2 - 1)}…${s.substring(s.length - (max ~/ 2 - 1))}';
}

/// Abre el selector del sistema (se pueden marcar varios archivos).
Future<List<String>> pickPaths() async {
  final files = await FilePicker.pickFiles();
  final r = [for (final f in files) if (f.path != null) f.path!];
  RecentsStore.pinned.addAll(r);
  return r;
}

void _note(BuildContext c, String m) =>
    ScaffoldMessenger.maybeOf(c)?.showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 7)));

/// Con poca memoria y archivos grandes, dos vistas en vez de tres.
Future<int> _room(List<String> paths) async {
  try {
    final ram = await const MethodChannel('dovexa/intent').invokeMethod<int>('ramMb') ?? 99999;
    final size = paths.take(kMaxViews).fold<int>(0, (s, p) => s + (File(p).existsSync() ? File(p).lengthSync() : 0));
    if (ram < 4000 && size > 60 * 1048576) return kMaxViews - 1;
  } catch (_) {}
  return kMaxViews;
}

Future<void> _together(BuildContext context, List<String> paths) async {
  RecentsStore.pinned.addAll(paths);
  final max = await _room(paths);
  if (!context.mounted) return;
  if (paths.length > max) _note(context, tr('Máximo {n} vistas a la vez', {'n': max}));
  await Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => MultiviewPage(paths: paths.take(max).toList())),
  );
}

Future<void> _compare(BuildContext context, String a, String b) {
  RecentsStore.pinned.addAll([a, b]);
  return Navigator.of(context).push(MaterialPageRoute(builder: (_) => ComparePage(pathA: a, pathB: b)));
}

/// Ver juntos o comparar con los archivos ya elegidos (los dos o tres que se marcaron).
Future<void> viewTogether(BuildContext context, List<String> paths) => _together(context, paths);

Future<void> compareTwo(BuildContext context, List<String> paths) => _compare(context, paths[0], paths[1]);

// ---------------------------------------------------------------- hojas

Widget _option(IconData icon, String title, String sub, VoidCallback? onTap, {bool main = false}) {
  return Opacity(
    opacity: onTap == null ? 0.45 : 1,
    child: Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Material(
        color: main ? DT.orange.withValues(alpha: 0.14) : DT.surface2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: main ? DT.orange : DT.border, width: main ? 1.5 : 1),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(color: DT.orange.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(14)),
                  child: Icon(icon, color: DT.orange),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(sub, style: const TextStyle(fontSize: 13.5, color: DT.muted)),
                    ],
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

Future<T?> _sheet<T>(BuildContext context, Widget Function(BuildContext) b) => showModalBottomSheet<T>(
      context: context,
      backgroundColor: DT.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(child: Padding(padding: const EdgeInsets.fromLTRB(22, 18, 22, 18), child: b(ctx))),
      ),
    );

Widget _title(String t, [String? sub]) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(t, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w600)),
        if (sub != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(sub, style: const TextStyle(color: DT.muted, fontSize: 14))),
      ],
    );

/// Botón «Abrir» de Home: pregunta si es un archivo, varios o comparar dos.
Future<void> showOpenSheet(BuildContext context, {required VoidCallback onOne}) async {
  final what = await _sheet<String>(
    context,
    (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title(tr('Abrir'), tr('¿Qué quieres hacer?')),
        _option(Icons.insert_drive_file_outlined, tr('Un archivo'), tr('Lo abre en el visor'), () => Navigator.pop(ctx, 'one'), main: true),
        _option(Icons.view_agenda_outlined, tr('Varios archivos'), tr('Hasta {n}. En el selector, mantén pulsado para marcar varios', {'n': kMaxViews}), () => Navigator.pop(ctx, 'many')),
        _option(Icons.compare_rounded, tr('Comparar dos'), tr('A y B. En el selector, mantén pulsado para marcar dos'), () => Navigator.pop(ctx, 'cmp')),
        const SizedBox(height: 8),
      ],
    ),
  );
  if (what == null || !context.mounted) return;
  if (what == 'one') return onOne();
  final paths = await pickPaths();
  if (paths.isEmpty || !context.mounted) return;
  // Un toque suelto en el selector devuelve un solo archivo: se guarda y se pide el siguiente.
  if (paths.length == 1) {
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        content: Text('${paths.first.split('/').last}\n\n${tr('Elige ahora el siguiente archivo')}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Cancelar'))),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Siguiente'))),
        ],
      ),
    );
    if (go != true || !context.mounted) return;
    final more = await pickPaths();
    if (!context.mounted) return;
    paths.addAll(more.where((m) => !paths.contains(m)));
  }
  if (what == 'cmp') {
    if (paths.length != 2) return _note(context, tr('Elige dos archivos para compararlos'));
    return _compare(context, paths[0], paths[1]);
  }
  return _together(context, paths);
}

/// Llegan varios archivos desde «Abrir con» o «Compartir».
Future<void> openMany(BuildContext context, List<String> paths, [int total = 0]) async {
  final what = await _sheet<String>(
    context,
    (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title(tr('Has recibido {n} archivos', {'n': total > paths.length ? total : paths.length}),
            total > paths.length ? tr('Caben {n}: se abren los {n} primeros', {'n': paths.length}) : null),
        const SizedBox(height: 8),
        for (final p in paths)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(children: [
              Icon(iconForExt(p.split('.').last.toLowerCase()), color: DT.orangeSoft, size: 20),
              const SizedBox(width: 12),
              Expanded(child: Text(_name(p), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16))),
            ]),
          ),
        _option(Icons.view_agenda_outlined, tr('Ver juntos'), tr('Cada uno en su vista, cámaras libres'), () => Navigator.pop(ctx, 'together'), main: true),
        _option(
          Icons.compare_rounded,
          tr('Comparar'),
          paths.length == 2 ? tr('{a} como A · {b} como B', {'a': _name(paths[0]), 'b': _name(paths[1])}) : tr('Solo se comparan dos archivos'),
          paths.length == 2 ? () => Navigator.pop(ctx, 'compare') : null,
        ),
      ],
    ),
  );
  if (what == null || !context.mounted) return;
  if (what == 'compare') return _compare(context, paths[0], paths[1]);
  return _together(context, paths);
}

String _lastMode = 'together';

/// Icono del visor: sumar otro archivo, para verlo al lado o para compararlo.
/// [room]: cuántos se pueden añadir; sin [canCompare] (ya en Multivista) no hay interruptor.
Future<List<String>?> chooseOther(BuildContext context, {required String current, required int room, bool canCompare = true, List<String> exclude = const []}) async {
  final recents = (await RecentsStore.load()).where((r) => r.path != current && !exclude.contains(r.path) && !exclude.any((e) => _name(e) == r.name)).take(8).toList();
  if (!context.mounted) return null;
  var mode = canCompare ? _lastMode : 'together';
  return _sheet<List<String>>(
    context,
    (ctx) => StatefulBuilder(
      builder: (ctx, set) {
        final cmp = mode == 'compare';
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _title(canCompare ? tr('Con otro archivo') : tr('Añadir vista')),
            if (canCompare)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(value: 'together', label: Text(tr('Ver juntos'))),
                    ButtonSegment(value: 'compare', label: Text(tr('Comparar'))),
                  ],
                  selected: {mode},
                  onSelectionChanged: (s) => set(() => _lastMode = mode = s.first),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 4),
              child: Text(
                cmp ? tr('{a} será A. Toca el archivo que será B.', {'a': _name(current)}) : tr('Se abre junto a {a}. Toca el archivo.', {'a': _name(current)}),
                style: const TextStyle(color: DT.muted, fontSize: 14),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final r in recents)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(iconForExt(r.ext), color: DT.orangeSoft),
                      title: Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      onTap: () => Navigator.pop(ctx, [r.path]),
                    ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.folder_open_rounded),
                    title: Text(tr('Elegir archivos…')),
                    subtitle: cmp ? null : Text(tr('Puedes marcar varios a la vez (hasta {n} más)', {'n': room})),
                    onTap: () async {
                      final p = await pickPaths();
                      if (ctx.mounted && p.isNotEmpty) Navigator.pop(ctx, p);
                    },
                  ),
                ],
              ),
            ),
          ],
        );
      },
    ),
  ).then((r) {
    if (r == null) return null;
    // La modalidad va delante: ['compare', ...]
    return [mode, ...r];
  });
}

/// Desde el visor: abre lo que se haya elegido.
Future<void> openWithOther(BuildContext context, String current) async {
  final r = await chooseOther(context, current: current, room: kMaxViews - 1);
  if (r == null || r.length < 2 || !context.mounted) return;
  final others = r.sublist(1);
  if (r.first == 'compare') return _compare(context, current, others.first);
  return _together(context, [current, ...others]);
}

// ---------------------------------------------------------------- pantalla

class MultiviewPage extends StatefulWidget {
  const MultiviewPage({super.key, required this.paths});
  final List<String> paths;
  @override
  State<MultiviewPage> createState() => _MultiviewPageState();
}

class _MultiviewPageState extends State<MultiviewPage> {
  late final List<String> _paths = [...widget.paths];
  final Map<String, OrbitCamera> _cams = {};
  int _active = 0;
  bool _linked = false, _syncing = false, _full = false;

  OrbitCamera _cam(String p) => _cams.putIfAbsent(p, () {
        final c = OrbitCamera();
        c.addListener(() => _sync(c));
        return c;
      });


  /// Con las cámaras enlazadas, la que se mueve arrastra a las demás.
  /// Giro igual y zoom en proporción al tamaño de cada pieza; el desplazamiento es de cada vista
  /// (si no, las piezas se salen de su panel).
  final Map<OrbitCamera, (double, double)> _lastT = {};
  void _sync(OrbitCamera from) {
    final prev = _lastT[from];
    _lastT[from] = (from.target.x, from.target.y);
    if (!_linked || _syncing) return;
    _syncing = true;
    final k = from.sceneRadius > 0 ? 1 / from.sceneRadius : 1.0;
    // En planos 2D el desplazamiento también se enlaza: misma fracción de la vista en cada panel.
    final dx = prev == null || from.orbitEnabled ? 0.0 : from.target.x - prev.$1;
    final dy = prev == null || from.orbitEnabled ? 0.0 : from.target.y - prev.$2;
    for (final c in _cams.values) {
      // Un plano (2D) y una pieza (3D) no se enlazan: solo se mueven entre sí las del mismo tipo.
      if (identical(c, from) || c.orbitEnabled != from.orbitEnabled) continue;
      if (from.orbitEnabled) {
        c.yaw = from.yaw;
        c.pitch = from.pitch;
      }
      c.distance = from.distance * k * c.sceneRadius;
      if (!from.orbitEnabled && from.distance > 0 && (dx != 0 || dy != 0)) {
        final r = c.distance / from.distance;
        c.target.x += dx * r;
        c.target.y += dy * r;
        _lastT[c] = (c.target.x, c.target.y);
      }
      c.touch();
    }
    _syncing = false;
  }

  @override
  void dispose() {
    for (final c in _cams.values) {
      c.dispose();
    }
    sidePanel.value = null;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _setActive(int i) {
    if (_active == i || i >= _paths.length) return;
    sidePanel.value = null;
    setState(() => _active = i);
    _showActive();
  }

  final _tabKey = GlobalKey();
  Size? _lastSize;
  void _showActive() => WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _tabKey.currentContext;
        if (c != null) Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 200), alignment: 0.5);
      });

  void _remove(int i) {
    if (!mounted || i < 0 || i >= _paths.length) return;
    sidePanel.value = null;
    final p = _paths.removeAt(i);
    final rc = _cams.remove(p);
    if (rc != null) _lastT.remove(rc);
    rc?.dispose();
    if (_paths.isEmpty) return Navigator.of(context).pop();
    setState(() {
      _active = _active.clamp(0, _paths.length - 1);
      // Con una sola vista no hay nada que enlazar; con dos, se vuelve a igualar el zoom.
      if (_paths.length < 2) _linked = false;
    });
    if (_linked && _cams[_paths[_active]] != null) _sync(_cams[_paths[_active]]!);
    _showActive();
  }

  Future<void> _share() async {
    final f = originalFiles(_paths[_active]);
    if (File(f.first).existsSync()) return shareFiles(f);
    _note(context, originalGone());
  }

  void _toggleFull() {
    setState(() => _full = !_full);
    SystemChrome.setEnabledSystemUIMode(_full ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
    if (!_full) {
      _showActive();
      Future.delayed(const Duration(milliseconds: 350), () {
        if (mounted) _showActive();
      });
    }
  }

  Future<void> _add() async {
    final r = await chooseOther(context, current: _paths[_active], room: kMaxViews - _paths.length, canCompare: false, exclude: _paths);
    if (r == null || r.length < 2 || !mounted) return;
    final max = await _room([..._paths, ...r.sublist(1)]);
    if (!mounted) return;
    final add = r.sublist(1).where((p) => !_paths.contains(p)).take(max - _paths.length < 0 ? 0 : max - _paths.length).toList();
    if (r.length - 1 > add.length && _paths.length + add.length >= max) {
      _note(context, tr('Máximo {n} vistas a la vez', {'n': max}));
    }
    if (r.sublist(1).any(_paths.contains)) _note(context, tr('Ese archivo ya está abierto'));
    RecentsStore.pinned.addAll(add);
    if (add.isNotEmpty) setState(() => _paths.addAll(add));
  }

  @override
  Widget build(BuildContext context) {
    final land = MediaQuery.orientationOf(context) == Orientation.landscape;
    final sz = MediaQuery.sizeOf(context);
    if (sz != _lastSize) {
      _lastSize = sz;
      _showActive();
    }
    final n = _paths.length;
    final panes = [for (var i = 0; i < n; i++) _pane(i, n, land)];
    return PopScope(
      canPop: _full ? false : true,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _full) _toggleFull();
      },
      child: Scaffold(
        floatingActionButton: _full
            ? Transform.translate(offset: const Offset(0, -10), child: FloatingActionButton.small(tooltip: tr('Salir de pantalla completa'), onPressed: _toggleFull, backgroundColor: DT.orange, foregroundColor: DT.ink, child: const Icon(Icons.fullscreen_exit_rounded)))
            : null,
        floatingActionButtonLocation: FloatingActionButtonLocation.centerTop,
        body: Column(
          children: [
            if (!_full) SafeArea(bottom: false, child: _bar(n)),
            if (_full) const SizedBox(height: 44),
            Expanded(child: Flex(direction: land ? Axis.horizontal : Axis.vertical, children: panes)),
          ],
        ),
      ),
    );
  }

  Widget _pane(int i, int n, bool land) {
    final p = _paths[i];
    final on = i == _active && n > 1;
    return Expanded(
      key: ValueKey(p),
      flex: on && !land ? 3 : 2,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _setActive(i),
        child: Container(
          margin: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: on ? DT.orange : DT.border, width: on ? 2 : 1),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Stack(fit: StackFit.expand, children: [
              MediaQuery.removePadding(
              context: context,
              removeTop: true,
              removeBottom: !land && i < n - 1,
              child: ViewerPage(
                key: ValueKey('v$p'),
                embedded: true,
                initialPath: p,
                active: i == _active,
                camera: _cam(p),
                onClose: () => _remove(_paths.indexOf(p)),
              ),
            ),
              if (n > 1)
                Positioned(
                  right: 64,
                  bottom: 6 + (land || i == n - 1 ? MediaQuery.viewPaddingOf(context).bottom : 0),
                  child: IgnorePointer(
                    child: Container(
                      constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * (land ? 0.2 : 0.4)),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(color: const Color(0xAA0E0B08), borderRadius: BorderRadius.circular(10)),
                      child: Text(_name(p), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: DT.muted)),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _bar(int n) {
    // En vertical y con poco ancho los botones se comen la barra: las pestañas van en una segunda fila.
    final narrow = MediaQuery.sizeOf(context).width < 520;
    final tabs = LayoutBuilder(builder: (context, box) {
              // Reparte el ancho entre las pestañas (cada una lleva icono, ✕ y margen).
              final w = (box.maxWidth - (n - 1) * (n == 2 ? 170 : 112) - 70 * MediaQuery.textScalerOf(context).scale(1)).clamp(72.0, 180.0);
              return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < n; i++)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Tooltip(key: i == _active ? _tabKey : null, message: _name(_paths[i]), child: InputChip(
                        selected: i == _active,
                        showCheckmark: false,
                        selectedColor: DT.orange.withValues(alpha: 0.2),
                        side: BorderSide(color: i == _active ? DT.orange : DT.border),
                        avatar: Icon(iconForExt(_paths[i].split('.').last.toLowerCase()), size: 16, color: DT.orangeSoft),
                        // Solo la pestaña activa lleva el nombre; las demás, el icono (el nombre sale en su panel).
                        label: i == _active ? ConstrainedBox(constraints: BoxConstraints(maxWidth: w), child: Text(_name(_paths[i]), maxLines: 1, overflow: TextOverflow.ellipsis)) : ConstrainedBox(constraints: BoxConstraints(maxWidth: n == 2 ? 96 : 54), child: Text(_tabName(_paths[i], n == 2 ? 16 : 9), maxLines: 1, overflow: TextOverflow.clip, style: const TextStyle(fontSize: 12))),
                        onPressed: () => _setActive(i),
                        onDeleted: i == _active ? () => _remove(i) : null,
                        deleteIcon: const Icon(Icons.close_rounded, size: 18, color: DT.orangeSoft),
                        deleteButtonTooltipMessage: tr('Cerrar'),
                      )),
                    ),
                ],
              ),
            );
            });
    final row = Row(
        children: [
          ToolButton(icon: Icons.arrow_back_ios_new_rounded, tooltip: tr('Atrás'), onTap: () => Navigator.of(context).maybePop()),
          if (!narrow) Expanded(child: tabs),
          if (narrow) const Spacer(),
          if (n < kMaxViews) ToolButton(icon: Icons.add_rounded, tooltip: tr('Añadir vista'), onTap: _add),
          PopupMenuButton<String>(
            tooltip: tr('Más'),
            icon: const Icon(Icons.more_vert_rounded),
            color: DT.surface2,
            onSelected: (v) => v == 'share' ? _share() : _toggleFull(),
            itemBuilder: (_) => [
              PopupMenuItem(value: 'share', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.ios_share_rounded), title: Text(tr('Compartir')))),
              PopupMenuItem(value: 'full', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.fullscreen_rounded), title: Text(tr('Pantalla completa')))),
            ],
          ),
          if (n > 1)
            ToolButton(
              icon: _linked ? Icons.link_rounded : Icons.link_off_rounded,
              tooltip: tr('Enlazar cámaras'),
              active: _linked,
              onTap: () {
                setState(() => _linked = !_linked);
                if (_linked && _cams[_paths[_active]] != null) _sync(_cams[_paths[_active]]!);
              },
            ),
          if (n == 2)
            ToolButton(
              icon: Icons.compare_rounded,
              tooltip: tr('Comparar estos dos'),
              onTap: () => _compare(context, _paths[0], _paths[1]),
            ),
        ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
      child: narrow ? Column(mainAxisSize: MainAxisSize.min, children: [row, SizedBox(height: 44, child: tabs)]) : row,
    );
  }
}
