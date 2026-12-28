import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../model/unit_system.dart';
import 'multiview.dart';
import 'glass.dart';
import 'logo.dart';
import 'recents.dart';
import 'samples.dart';
import 'settings_sheet.dart';
import 'theme.dart';
import '../l10n/l10n.dart';

const _drawingExts = {'dxf', 'dwg', 'svg', 'plt', 'hpgl', 'hgl', 'hpg'};
const _cloudExts = {'xyz', 'pts', 'pcd'};
const _pathExts = {'gcode', 'bgcode', 'nc', 'ngc', 'tap', 'gco', 'gc', 'cnc'};

IconData iconForExt(String ext) => _drawingExts.contains(ext)
    ? Icons.architecture
    : _cloudExts.contains(ext)
    ? Icons.grain
    : _pathExts.contains(ext)
    ? Icons.route_outlined
    : Icons.view_in_ar_outlined;

String kindForExt(String ext) => _drawingExts.contains(ext)
    ? tr('Dibujo 2D')
    : _cloudExts.contains(ext)
    ? tr('Nube de puntos')
    : _pathExts.contains(ext)
    ? 'G-code'
    : const {'step', 'stp', 'stpz', 'iges', 'igs', 'brep'}.contains(ext)
    ? tr('CAD · B-rep')
    : tr('Malla 3D');

/// Formatos compatibles, agrupados para la hoja informativa.
List<(String, IconData, String)> get _formatGroups => [
  (
    tr('Piezas y ensamblajes'),
    Icons.view_in_ar_outlined,
    'STEP · STP · STPZ · IGES · BREP · STL · 3MF · OBJ · PLY · glTF · GLB · VRML · X3D',
  ),
  (tr('Planos y dibujos'), Icons.architecture, 'DWG · DXF · SVG · HPGL · PLT'),
  (
    tr('Fabricación'),
    Icons.route_outlined,
    tr('G-code · BGCODE · NC · NGC · TAP · 3MF de impresora'),
  ),
  (tr('Nubes de puntos'), Icons.grain, 'XYZ · PTS · PCD · PLY · LAS · LAZ · E57'),
];

/// Pantalla de inicio: logo animado, abrir archivo y recientes.
class HomeView extends StatefulWidget {
  const HomeView({
    super.key,
    required this.onPick,
    required this.onOpenPath,
    required this.playIntro,
  });
  final VoidCallback onPick;
  final void Function(String path) onOpenPath;
  final bool playIntro;

  @override
  State<HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<HomeView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: widget.playIntro ? 2200 : 500),
  )..forward();
  List<RecentFile> _recents = [];
  final List<String> _sel = []; // recientes marcados para verlos juntos o compararlos

  void _toggle(String path) {
    setState(() {
      if (!_sel.remove(path) && _sel.length < kMaxViews) _sel.add(path);
    });
  }

  Widget _selectionBar() {
    final two = _sel.length == 2;
    return Column(
      children: [
        Row(children: [
          Expanded(
            child: Text(
              _sel.length < 2
                  ? tr('1 seleccionado · toca otro para añadirlo (máx. {n})', {'n': kMaxViews})
                  : (_sel.length >= kMaxViews ? '${_sel.length} / $kMaxViews · ${tr('Comparar es entre dos archivos')}' : tr('{k} seleccionados · toca otro para añadirlo (máx. {n})', {'k': _sel.length, 'n': kMaxViews})),
              style: const TextStyle(color: DT.muted, fontSize: 13),
            ),
          ),
          TextButton(onPressed: () => setState(_sel.clear), child: Text(tr('Cancelar'), style: const TextStyle(color: DT.muted))),
        ]),
        Row(
          children: [
            Expanded(
              flex: 13,
              child: SizedBox(
                height: 54 * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.3),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: DT.orange, foregroundColor: DT.ink, shape: const StadiumBorder()),
                  onPressed: _sel.length < 2 ? null : () => _go(viewTogether),
                  icon: const Icon(Icons.view_agenda_outlined),
                  label: FittedBox(fit: BoxFit.scaleDown, child: Text(tr('Ver juntos'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 10,
              child: SizedBox(
                height: 54 * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.3),
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(shape: const StadiumBorder(), foregroundColor: DT.text),
                  onPressed: two ? () => _go(compareTwo) : null,
                  child: FittedBox(fit: BoxFit.scaleDown, child: Text(tr('Comparar'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  void _go(Future<void> Function(BuildContext, List<String>) f) {
    final paths = [..._sel];
    setState(_sel.clear);
    f(context, paths).whenComplete(_reload);
  }

  /// «Probar con un ejemplo»: solo hasta que se abre el primer archivo propio.
  bool _offerSample = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    RecentsStore.load().then((r) {
      // Quien ya venía usando la app no ve nada nuevo, y borrar los recientes no lo trae de vuelta.
      if (r.isNotEmpty) Units.markSeen('own_file');
      if (mounted) {
        setState(() {
          _recents = r;
          _offerSample = !Units.seen.contains('own_file');
        });
      }
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Animation<double> _slot(
    double a,
    double b, [
    Curve curve = Curves.easeOutCubic,
  ]) => CurvedAnimation(
    parent: _c,
    curve: Interval(a, b, curve: curve),
  );

  void _showFormats() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Glass(
            radius: 26,
            color: const Color(0xFF101B1F),
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('Formatos compatibles'),
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 14),
                for (final (title, icon, formats) in _formatGroups)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: DT.orange.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(11),
                          ),
                          child: Icon(icon, color: DT.orangeSoft, size: 21),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14.5,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                formats,
                                style: const TextStyle(
                                  color: DT.muted,
                                  fontSize: 12.5,
                                  height: 1.35,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return tr('ahora');
    if (d.inMinutes < 60) return tr('hace {n} min', {'n': d.inMinutes});
    if (d.inHours < 24) return tr('hace {n} h', {'n': d.inHours});
    return tr('hace {n} d', {'n': d.inDays});
  }

  @override
  Widget build(BuildContext context) {
    final logoT = _slot(0.0, 0.62, Curves.easeInOutCubic);
    final wordT = _slot(0.40, 0.72);
    final bodyT = _slot(0.62, 1.0);
    return PopScope(
      canPop: _sel.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(_sel.clear);
      },
      child: Stack(
      fit: StackFit.expand,
      children: [
        // Fondo: cuadrícula de puntos de plano técnico con luz cálida tras el logo.
        FadeTransition(
          opacity: bodyT,
          child: const CustomPaint(painter: _DotGridPainter()),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(0, -0.45),
              radius: 0.8,
              colors: [Color(0x2EFB923C), Color(0x0A5EEAD4), Color(0x00000000)],
              stops: [0.0, 0.5, 1.0],
            ),
          ),
        ),
        SafeArea(
          child: LayoutBuilder(
            builder: (context, c) {
              final recents = _recents.take(_sel.isEmpty ? 3 : 5).toList();
              final recentsH = recents.isEmpty ? 0.0 : 64.0 * recents.length + 14;
              // Apaisado en un móvil: logo a un lado y botones al otro, para que «Abrir archivo» se vea.
              final side = c.maxWidth > c.maxHeight && c.maxHeight < 600 && c.maxWidth >= 560;
              // En una ventana muy baja (pantalla dividida) sobra el dibujo, no el botón.
              final noMark = !side && c.maxHeight < 249 + recentsH;
              // El logo se dibuja un 27 % más alto que su caja: se le reserva ese hueco y,
              // si los recientes dejan poco sitio, encoge en vez de salirse por arriba.
              final ts = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6);
              final rest = (252 + recentsH + (_offerSample ? 48 : 0)) * ts;
              final base = c.maxHeight < 420 ? 96.0 : (c.maxHeight < 640 ? 150.0 : 210.0);
              final logo = side
                  ? ((c.maxHeight - 90) / 1.28).clamp(64.0, 210.0)
                  : ((c.maxHeight - rest) / 1.28).clamp(96.0, base);
              final mark = AnimatedBuilder(
                    animation: _c,
                    builder: (_, __) => Transform.translate(
                      offset: Offset(0, (1 - logoT.value) * 14),
                      child: Opacity(
                        opacity: Curves.easeOut.transform(
                          (logoT.value * 2).clamp(0.0, 1.0),
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(vertical: logo * 0.14),
                          child: DovexaLogo(size: logo, explode: logoT.value),
                        ),
                      ),
                    ),
                  );
              final word = FadeTransition(
                    opacity: wordT,
                    child: SlideTransition(
                      position: Tween(
                        begin: const Offset(0, 0.25),
                        end: Offset.zero,
                      ).animate(wordT),
                      child: const Text(
                        'Dovexa',
                        style: TextStyle(
                          fontSize: 40,
                          fontWeight: FontWeight.w300,
                          letterSpacing: 9,
                        ),
                      ),
                    ),
                  );
              final body = FadeTransition(
                    opacity: bodyT,
                    child: SlideTransition(
                      position: Tween(
                        begin: const Offset(0, 0.08),
                        end: Offset.zero,
                      ).animate(bodyT),
                      child: Center(
                        child: ConstrainedBox(
                          // En tabletas y pantallas anchas el contenido no se estira de lado a lado.
                          constraints: const BoxConstraints(maxWidth: 560),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: Column(
                              children: [
                                if (recents.isNotEmpty) ...[
                                  for (final r in recents)
                                    _RecentRow(
                                      r,
                                      ago: _ago(r.openedAt),
                                      order: _sel.indexOf(r.path) + 1,
                                      onLong: () => _toggle(r.path),
                                      onTap: () => _sel.isEmpty ? widget.onOpenPath(r.path) : _toggle(r.path),
                                    ),
                                  const SizedBox(height: 14),
                                ],
                                ConstrainedBox(
                                  constraints: BoxConstraints(minHeight: recents.isEmpty || _sel.isNotEmpty ? 0 : 100),
                                  child: _sel.isNotEmpty
                                  ? _selectionBar()
                                  : Align(
                                alignment: Alignment.topCenter,
                                child: Column(mainAxisSize: MainAxisSize.min, children: [SizedBox(
                                  width: double.infinity,
                                  height: 58,
                                  child: FilledButton.icon(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: DT.orange,
                                      foregroundColor: DT.ink,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(20),
                                      ),
                                      textStyle: const TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    onPressed: () => showOpenSheet(context, onOne: widget.onPick).whenComplete(_reload),
                                    icon: const Icon(Icons.folder_open_rounded),
                                    label: Text(tr('Abrir archivo')),
                                  ),
                                ),
                                if (recents.length > 1)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 8, bottom: 8),
                                    child: Text(tr('Mantén pulsado un reciente para verlo junto a otros o compararlo'), textAlign: TextAlign.center, style: const TextStyle(color: DT.muted, fontSize: 12)),
                                  ),
                                ]),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                if (_offerSample)
                                  TextButton(
                                    onPressed: () => showSamplesSheet(context),
                                    style: TextButton.styleFrom(foregroundColor: DT.orangeSoft),
                                    child: Text(tr('Probar con un ejemplo'), style: const TextStyle(fontSize: 14)),
                                  ),
                                TextButton(
                                  onPressed: _showFormats,
                                  style: TextButton.styleFrom(
                                    foregroundColor: DT.text.withValues(
                                      alpha: 0.55,
                                    ),
                                  ),
                                  child: Text(
                                    tr('Ver formatos compatibles'),
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                ),
                                TextButton.icon(
                                  onPressed: () => showSettingsSheet(context),
                                  style: TextButton.styleFrom(
                                    foregroundColor: DT.text.withValues(alpha: 0.55),
                                  ),
                                  icon: const Icon(Icons.settings_outlined, size: 16),
                                  label: Text(
                                    tr('Ajustes'),
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
              if (side) {
                return Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [mark, const SizedBox(height: 12), word],
                      ),
                    ),
                    SizedBox(
                      width: math.min(480, c.maxWidth * 0.55),
                      child: Center(child: SingleChildScrollView(child: body)),
                    ),
                  ],
                );
              }
              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: c.maxHeight),
                  child: IntrinsicHeight(
                    child: Column(
                      children: [
                        const Spacer(flex: 3),
                        if (!noMark) ...[mark, const SizedBox(height: 12)],
                        word,
                        const Spacer(flex: 3),
                        body,
                        const SizedBox(height: 8),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    ));
  }
}

class _RecentRow extends StatelessWidget {
  const _RecentRow(this.r, {required this.ago, required this.onTap, this.onLong, this.order = 0});
  final VoidCallback? onLong;
  final int order; // posición en la selección (0 = sin marcar)
  bool get selected => order > 0;
  final RecentFile r;
  final String ago;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Stack(clipBehavior: Clip.none, children: [
      Semantics(selected: selected, child: Material(
      color: const Color(0x0FFFFFFF),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: selected ? DT.orange : DT.border, width: selected ? 1.6 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        onLongPress: onLong,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: DT.orange.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(iconForExt(r.ext), color: DT.orangeSoft, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _MiddleEllipsis(r.name),
              ),
              const SizedBox(width: 8),
              Text(ago, style: const TextStyle(color: DT.muted, fontSize: 12)),
            ],
          ),
        ),
      ),
      )),
      if (selected)
        Positioned(
          left: 6,
          top: -6,
          child: CircleAvatar(
            radius: 11,
            backgroundColor: DT.orange,
            child: Text('$order', style: const TextStyle(color: DT.ink, fontWeight: FontWeight.w700, fontSize: 13)),
          ),
        ),
    ]),
  );
}

/// Un nombre largo se corta por el medio: el final distingue la versión y la extensión.
class _MiddleEllipsis extends StatelessWidget {
  const _MiddleEllipsis(this.name);
  final String name;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      const style = TextStyle(fontWeight: FontWeight.w600, fontSize: 14);
      final measured = DefaultTextStyle.of(context).style.merge(style);
      final scaler = MediaQuery.textScalerOf(context);
      bool fits(String s) {
        final p = TextPainter(
          text: TextSpan(text: s, style: measured),
          textScaler: scaler,
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout();
        final ok = p.width <= c.maxWidth;
        p.dispose();
        return ok;
      }

      final all = name.characters;
      String cut(int n) => '${all.take(n - n ~/ 2)}…${all.takeLast(n ~/ 2)}';
      var shown = name;
      if (!fits(name)) {
        var n = all.length - 1;
        while (n > 2 && !fits(cut(n))) {
          n--;
        }
        shown = cut(n);
      }
      return Text(shown, semanticsLabel: name, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    },
  );
}

/// Cuadrícula de puntos que se desvanece hacia los bordes.
class _DotGridPainter extends CustomPainter {
  const _DotGridPainter();
  @override
  void paint(Canvas canvas, Size size) {
    const gap = 26.0;
    final c = Offset(size.width / 2, size.height * 0.34);
    final maxD = math.sqrt(
      size.width * size.width / 4 + size.height * size.height * 0.2,
    );
    final paint = Paint();
    for (var y = gap / 2; y < size.height; y += gap) {
      for (var x = gap / 2; x < size.width; x += gap) {
        final d = (Offset(x, y) - c).distance / maxD;
        final a = (1 - d).clamp(0.0, 1.0);
        if (a <= 0.02) continue;
        paint.color = Color.fromRGBO(234, 243, 244, 0.13 * a * a);
        canvas.drawCircle(Offset(x, y), 1.1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DotGridPainter old) => false;
}
