/// «PDF a escala»: papel, orientación, escala y marco de la hoja. La app propone lo que cabe;
/// el detalle se abre solo al tocar el lápiz.
library;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/l10n.dart';
import '../model/sheet_setup.dart';
import '../model/unit_system.dart' show Units;
import 'glass.dart';
import 'stl_tools.dart' show dovexaSheet, sheetTitle;
import 'theme.dart';

const _channel = MethodChannel('dovexa/intent');
const _mm = 72 / 25.4;

/// [drawing]: lo que devuelve `buildExport` para papel. [pxPerUnit]: puntos de pantalla por unidad
/// del dibujo. [mmPerUnit]: lo que mide de verdad una unidad; null si el plano no dice su unidad.
class PlanSheetPage extends StatefulWidget {
  const PlanSheetPage(
    this.drawing,
    this.pxPerUnit,
    this.mmPerUnit,
    this.fileName, {
    this.layout = false,
    this.blank = false,
    this.someHidden = false,
    super.key,
  });

  /// Presentación del plano: ya trae su propio marco y cajetín, así que no se añade otro.
  final bool layout;

  /// Todas las capas ocultas: no hay nada que sacar.
  final bool blank;

  /// Alguna capa oculta: no saldrá en el PDF.
  final bool someHidden;
  final Map<String, Object> drawing;
  final double pxPerUnit;
  final double? mmPerUnit;
  final String fileName;

  @override
  State<PlanSheetPage> createState() => _PlanSheetPageState();
}

class _PlanSheetPageState extends State<PlanSheetPage> {
  late final _setup = SheetSetup(
    frame: !widget.layout,
    us: const {
      'US',
      'CA',
      'MX',
    }.contains(WidgetsBinding.instance.platformDispatcher.locale.countryCode),
    arch: Units.isImperial,
  );

  /// Unidad que elige el usuario cuando el plano no la dice (mm por unidad).
  double? _unitMm;
  late SheetPlan _plan;
  Uint8List? _png;
  Uint8List? _pdf;
  bool _busy = false, _failed = false;
  int _stamp = 0;

  double get _w => (widget.drawing['width'] as num).toDouble();
  double get _h => (widget.drawing['height'] as num).toDouble();
  bool get _empty => widget.blank || (_w > _h ? _w : _h) - 32 < 1;
  bool get _known => (widget.mmPerUnit ?? _unitMm) != null;
  double get _mmPerUnit => widget.mmPerUnit ?? _unitMm ?? 1;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  static String _grp(int n) => n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => '\u202f');

  String _scaleLabel(SheetPlan p) {
    if (!_known) return tr('Ajustar');
    final n = p.scale;
    if (n != null) return scaleName(n);
    return '≈ ${p.ratio >= 1 ? '${p.ratio.toStringAsFixed(1).replaceAll('.0', '').ldec}:1' : '1:${(1 / p.ratio) < 10 ? (1 / p.ratio).toStringAsFixed(1).ldec : _grp((1 / p.ratio).round())}'}';
  }

  /// Pie de la hoja: nombre, fecha y escala.
  String _caption(SheetPlan p) {
    final d = DateTime.now();
    final n = widget.fileName.length > 36
        ? '${widget.fileName.substring(0, 35)}…'
        : widget.fileName;
    final date =
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return '$n · $date · ${_known ? _scaleLabel(p) : tr('Sin escala')}';
  }

  Future<void> _refresh() async {
    // buildExport deja 16 puntos en blanco por lado; no son dibujo y no deben contar para la escala.
    final wMm = (_w - 32) / widget.pxPerUnit * _mmPerUnit,
        hMm = (_h - 32) / widget.pxPerUnit * _mmPerUnit;
    _plan = planSheet(_setup, wMm, hMm, known: _known);
    final p = _plan, stamp = ++_stamp;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final k = p.ratio * _mmPerUnit / widget.pxPerUnit * _mm;
      final (al, at, ar, ab) = p.area;
      final cw = _w * k, ch = _h * k;
      final ox = (al + ar) * _mm / 2 - cw / 2,
          oy = (at + ab) * _mm / 2 - ch / 2;
      final sheet = <String, Object>{
        'pw': p.pw * _mm,
        'ph': p.ph * _mm,
        'k': k,
        'ox': ox,
        'oy': oy,
        if (_setup.frame)
          'frame': [20 * _mm, 10 * _mm, (p.pw - 10) * _mm, (p.ph - 10) * _mm],
        if (_setup.frame) ...{
          'tag': _caption(p),
          'tagX': (p.pw - 12) * _mm,
          'tagY': (p.ph - 12) * _mm,
        },
      };
      final pdf = (await _channel.invokeMethod<Uint8List>('render', {
        ...widget.drawing,
        'sheet': sheet,
      }))!;
      final png = await _channel.invokeMethod<Uint8List>('preview', pdf);
      if (!mounted || stamp != _stamp) return;
      setState(() {
        _pdf = pdf;
        _png = png;
        _failed = false;
      });
    } catch (e) {
      if (kDebugMode) debugPrint('Hoja: $e');
      if (mounted && stamp == _stamp) {
        _failed = true;
        _pdf = null;
        _png = null;
      }
    }
    if (mounted && stamp == _stamp) setState(() => _busy = false);
  }

  Future<void> _out(bool save) async {
    final pdf = _pdf;
    if (pdf == null) return;
    final args = {
      'name': '${widget.fileName}.pdf',
      'mime': 'application/pdf',
      'bytes': pdf,
    };
    try {
      if (save) {
        final uri = await _channel.invokeMethod<String>('save', {
          ...args,
          'path': null,
        });
        if (uri != null && mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('${tr('Guardado')}: ${widget.fileName}.pdf')));
        }
      } else {
        await _channel.invokeMethod<void>('share', args);
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Hoja: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('No se pudo guardar el PDF'))),
        );
      }
    }
  }

  void _set(void Function() f) {
    f();
    _refresh();
  }

  String _pn(PaperSize p) => p.name == 'Carta' ? tr('Carta') : p.name;

  /// El papel más pequeño en el que cabe con la escala actual (primero los de la misma familia: Carta → Tabloid).
  List<PaperSize> get _bySize {
    final us = const {'Carta', 'Tabloid', 'Legal', 'ANSI D', 'ANSI C'};
    final l = papers.toList();
    final sameFam = us.contains(_plan.paper.name);
    l.sort((a, b) {
      final fa = us.contains(a.name) == sameFam ? 0 : 1,
          fb = us.contains(b.name) == sameFam ? 0 : 1;
      return fa != fb ? fa - fb : (a.w * a.h).compareTo(b.w * b.h);
    });
    return l;
  }

  PaperSize? get _biggerPaper {
    for (final p in _bySize) {
      if (p.w * p.h <= _plan.paper.w * _plan.paper.h) continue;
      final t = planSheet(
        SheetSetup(
          paper: p,
          landscape: _setup.landscape,
          scale: _plan.scale,
          frame: _setup.frame,
          us: _setup.us,
          arch: _setup.arch,
        ),
        (_w - 32) / widget.pxPerUnit * _mmPerUnit,
        (_h - 32) / widget.pxPerUnit * _mmPerUnit,
        known: _known,
      );
      if (t.fits) return p;
    }
    return null;
  }

  /// Si girando la hoja (vertical ↔ apaisado) el dibujo cabe con la escala actual.
  bool? get _flipFits {
    if (_setup.landscape != null && _setup.paper == null) return null;
    final t = planSheet(
      SheetSetup(
        paper: _plan.paper,
        landscape: !_plan.landscape,
        scale: _plan.scale,
        frame: _setup.frame,
        us: _setup.us,
        arch: _setup.arch,
      ),
      (_w - 32) / widget.pxPerUnit * _mmPerUnit,
      (_h - 32) / widget.pxPerUnit * _mmPerUnit,
      known: _known,
    );
    return t.fits ? !_plan.landscape : null;
  }

  int? get _smallerScale {
    if (!_known) return null;
    for (final n in scalesFor(_setup.arch)) {
      final r = n < 0 ? -n.toDouble() : 1 / n;
      if (r <= _plan.fitRatio) return n;
    }
    return null;
  }

  Widget _chip(
    String label,
    bool on,
    VoidCallback tap, {
    bool enabled = true,
  }) => ChoiceChip(
    label: Text(label),
    selected: on,
    onSelected: enabled ? (_) => tap() : null,
  );

  void _edit() {
    dovexaSheet(
      context,
      DefaultTabController(
        length: 3,
        child: StatefulBuilder(
          builder: (context, refresh) {
            void change(void Function() f) {
              _set(f);
              refresh(() {});
            }

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                sheetTitle(tr('Hoja')),
                TabBar(
                  tabs: [
                    Tab(child: FittedBox(fit: BoxFit.scaleDown, child: Text(tr('Papel')))),
                    Tab(child: FittedBox(fit: BoxFit.scaleDown, child: Text(tr('Escala')))),
                    Tab(child: FittedBox(fit: BoxFit.scaleDown, child: Text(tr('Marco')))),
                  ],
                ),
                const SizedBox(height: 14),
                SizedBox(
                  height: (MediaQuery.orientationOf(context) == Orientation.landscape ? 170 : 250) * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.4),
                  child: TabBarView(
                    children: [
                      _ScrollTab(
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            SizedBox(
                              width: double.infinity,
                              child: Text(
                                tr('Tamaño del papel'),
                                style: const TextStyle(
                                  color: DT.muted,
                                  fontSize: 12.5,
                                ),
                              ),
                            ),
                            _chip(
                              tr('Automático'),
                              _setup.paper == null,
                              () => change(() => _setup.paper = null),
                            ),
                            for (final p in _bySize)
                              _chip(
                                _pn(p),
                                _setup.paper == p,
() => change(() => _setup.paper = p),
                              ),
                            SizedBox(
                              width: double.infinity,
                              child: Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(
                                  tr('Orientación'),
                                  style: const TextStyle(
                                    color: DT.muted,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ),
                            ),
                            _chip(
                              tr('Automático'),
                              _setup.landscape == null,
                              () => change(() => _setup.landscape = null),
                            ),
                            _chip(
                              tr('Vertical'),
                              _setup.landscape == false,
                              () => change(() => _setup.landscape = false),
                            ),
                            _chip(
                              tr('Apaisado'),
                              _setup.landscape == true,
                              () => change(() => _setup.landscape = true),
                            ),
                          ],
                        ),
                      ),
                      _ScrollTab(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (widget.mmPerUnit == null) ...[
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: 0,
                                  bottom: 6,
                                ),
                                child: Text(
                                  tr(
                                    'Este plano no dice su unidad. Si sabes cuál es, elígela y podrás usar una escala.',
                                  ),
                                  style: const TextStyle(
                                    color: DT.muted,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ),
                              Wrap(
                                spacing: 8,
                                children: [
                                  for (final u in const [
                                    ('mm', 1.0),
                                    ('cm', 10.0),
                                    ('m', 1000.0),
                                    ('in', 25.4),
                                    ('ft', 304.8),
                                  ])
                                    _chip(
                                      u.$1,
                                      _unitMm == u.$2,
                                      () => change(
                                        () => _unitMm = _unitMm == u.$2
                                            ? null
                                            : u.$2,
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 12),
                            ],
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                _chip(
                                  tr('Ajustar'),
                                  _setup.scale == null,
                                  () => change(() => _setup.scale = null),
                                ),
                                for (final n in scalesFor(_setup.arch))
                                  _chip(
                                    scaleName(n),
                                    _setup.scale == n,
                                    () => change(() => _setup.scale = n),
                                    enabled: _known,
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      Align(
                        alignment: Alignment.topLeft,
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(tr('Marco')),
                          subtitle: Text(
                            '${tr('Márgenes ISO: 20 mm a la izquierda y 10 mm en los demás lados')}${_setup.arch ? ' (0.8 in / 0.4 in)'.ldec : ''}',
                            style: const TextStyle(
                              color: DT.muted,
                              fontSize: 12.5,
                            ),
                          ),
                          value: _setup.frame,
                          onChanged: (v) => change(() => _setup.frame = v),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(tr('Listo')),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = _plan;
    final summary =
        '${_pn(p.paper)} ${p.landscape ? tr('apaisado') : tr('vertical')} · ${_setup.scale == null && _known ? '${tr('Ajustar')} ' : ''}${_scaleLabel(p)}${_setup.frame ? ' · ${tr('con marco')}' : ''}';
    final flip = p.fits ? null : _flipFits,
        bigger = p.fits ? null : _biggerPaper,
        smaller = p.fits ? null : _smallerScale;
    final land = MediaQuery.orientationOf(context) == Orientation.landscape;
    final panel = SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Glass(
          radius: 26,
          color: const Color(0xFF101B1F),
          padding: const EdgeInsets.fromLTRB(20, 14, 12, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.fits
                              ? summary
                              : tr('No cabe en {p}', {'p': _pn(p.paper)}),
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                            color: p.fits ? null : DT.orangeSoft,
                          ),
                        ),
                        Text(
                          _empty
                              ? ''
                              : p.fits
                              ? (_setup.paper == null && _setup.scale == null
                                    ? tr(
                                        'Elegido por la app: cabe sin recortar',
                                      )
                                    : tr('Cabe sin recortar'))
                              : tr('Con {s} el dibujo sale de la hoja', {
                                  's': _scaleLabel(p),
                                }),
                          style: const TextStyle(
                            color: DT.muted,
                            fontSize: 12.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: _edit,
                    tooltip: tr('Cambiar la hoja'),
                    icon: const Icon(Icons.edit_outlined),
                  ),
                ],
              ),
              if (widget.someHidden && !widget.blank)
                Padding(
                  padding: const EdgeInsets.only(top: 6, right: 8),
                  child: Text(tr('Capas ocultas: no saldrán en el PDF.'), style: const TextStyle(color: DT.orangeSoft, fontSize: 12.5)),
                ),
              if (_empty)
                Padding(
                  padding: const EdgeInsets.only(top: 6, right: 8),
                  child: Text(
                    widget.blank
                        ? tr('Todas las capas están ocultas: muestra alguna para imprimir.')
                        : tr('No hay nada que dibujar en este plano.'),
                    style: const TextStyle(color: DT.orangeSoft, fontSize: 12.5),
                  ),
                )
              else if (p.paper.w * p.paper.h > 297 * 420 * 1.01)
                Padding(
                  padding: const EdgeInsets.only(top: 6, right: 8),
                  child: Text(
                    tr('Una impresora normal no admite este papel: al imprimir se reducirá y se perderá la escala. Para imprimirlo a escala hace falta un plotter o una imprenta.'),
                    style: const TextStyle(color: DT.muted, fontSize: 12.5),
                  ),
                ),
              if (!_empty && p.fits && _known && p.paper.w * p.paper.h <= 297 * 420 * 1.01)
                Padding(
                  padding: const EdgeInsets.only(top: 6, right: 8),
                  child: Text(
                    tr('Al imprimir, elige tamaño real (100 %): si la impresora reduce la página, la escala no será exacta.'),
                    style: const TextStyle(color: DT.muted, fontSize: 12.5),
                  ),
                ),
              if (!_known)
                Padding(
                  padding: const EdgeInsets.only(top: 6, right: 8),
                  child: Text(
                    tr(
                      'El plano no dice su unidad: se ajusta a la hoja. Elige la unidad en Escala para ponerlo a escala.',
                    ),
                    style: const TextStyle(
                      color: DT.orangeSoft,
                      fontSize: 12.5,
                    ),
                  ),
                ),
              if (!p.fits)
                Padding(
                  padding: const EdgeInsets.only(top: 8, right: 8),
                  child: Wrap(
                    spacing: 8,
                    children: [
                      if (flip != null)
                        ActionChip(
                          label: Text(
                            tr('Usar {p}', {
                              'p': tr(flip ? 'Apaisado' : 'Vertical'),
                            }),
                          ),
                          onPressed: () => _set(() => _setup.landscape = flip),
                        ),
                      if (bigger != null)
                        ActionChip(
                          label: Text(tr('Usar {p}', {'p': _pn(bigger)})),
                          onPressed: () => _set(() => _setup.paper = bigger),
                        ),
                      if (smaller != null)
                        ActionChip(
                          label: Text(
                            tr('Usar {s}', {'s': scaleName(smaller)}),
                          ),
                          onPressed: () => _set(() => _setup.scale = smaller),
                        ),
                      ActionChip(
                        label: Text(tr('Ajustar')),
                        onPressed: () => _set(() => _setup.scale = null),
                      ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 10, right: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.download_rounded),
                        label: FittedBox(fit: BoxFit.scaleDown, child: Text(tr('Guardar'))),
                        onPressed: _busy || _pdf == null || !p.fits || _empty
                            ? null
                            : () => _out(true),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        icon: const Icon(Icons.ios_share_rounded),
                        label: FittedBox(fit: BoxFit.scaleDown, child: Text(tr('Compartir'))),
                        onPressed: _busy || _pdf == null || !p.fits || _empty
                            ? null
                            : () => _out(false),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final preview = Center(
      child: _png == null
          ? (_failed
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      tr('No se pudo preparar la vista previa'),
                      textAlign: TextAlign.center,
                    ),
                  )
                : const CircularProgressIndicator())
          : InteractiveViewer(
              maxScale: 8,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Image.memory(_png!),
              ),
            ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(tr('PDF a escala'))),
      body: land
          ? Row(
              children: [
                Expanded(child: preview),
                SizedBox(
                  width: 380,
                  child: SingleChildScrollView(child: panel),
                ),
              ],
            )
          : preview,
      bottomNavigationBar: land ? null : panel,
    );
  }
}

/// Pestaña con barra de desplazamiento siempre visible: indica que hay más opciones debajo.
class _ScrollTab extends StatefulWidget {
  const _ScrollTab({required this.child});
  final Widget child;

  @override
  State<_ScrollTab> createState() => _ScrollTabState();
}

class _ScrollTabState extends State<_ScrollTab> {
  final _c = ScrollController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scrollbar(
    controller: _c,
    thumbVisibility: true,
    child: SingleChildScrollView(controller: _c, padding: const EdgeInsets.only(right: 10), child: widget.child),
  );
}
