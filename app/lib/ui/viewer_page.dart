import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'dart:io';
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:vector_math/vector_math.dart' as vm;

import '../io/cad_loader.dart' show cadCacheHit;
import '../io/gltf_loader.dart' show MissingDataFile;
import '../io/loader.dart';
import '../model/lines.dart';
import '../model/document.dart';
import '../model/mesh.dart' show Bounds;
import '../model/pointcloud.dart';
import '../model/pmi.dart';
import '../model/scene.dart';
import '../model/units.dart';
import '../model/toolpath.dart';
import '../render/camera.dart';
import '../render/edl.dart';
import '../render/fills.dart';
import '../render/gpu_mesh.dart';
import '../render/picking.dart';
import 'cad_tools.dart';
import 'cloud_tools.dart';
import 'drawing_tools.dart';
import 'vector_tools.dart';
import 'stl_tools.dart';
import 'threemf_tools.dart';
import 'mesh_tools.dart';
import '../model/plan_export.dart' show ExportMark;
import 'multiview.dart';
import 'plan_share.dart';
import 'plan_tools.dart';
import 'rig_player.dart';
import '../model/mesh_info.dart';
import '../model/threemf.dart';
import '../io/stl_loader.dart' show stlMetaOf;
import '../model/mesh_check.dart';
import 'gcode_ui.dart';
import '../model/print_summary.dart';
import '../model/stock_sim.dart';
import '../model/drawing_stats.dart';
import 'glass.dart';
import 'home_view.dart';
import 'layers_panel.dart';
import 'recents.dart';
import 'samples.dart';
import 'scene_panel.dart';
import '../model/shapes.dart';
import 'theme.dart';
import 'review_prompt.dart';
import 'tutorial.dart';
import '../l10n/l10n.dart';
import '../model/unit_system.dart';

const _kAutoOpen = String.fromEnvironment('DOVEXA_OPEN');
// Solo para pruebas automáticas.
const _kShot = String.fromEnvironment('DOVEXA_SHOT');
const _kAutoSelect = String.fromEnvironment('DOVEXA_SELECT');
const _kAutoCad = String.fromEnvironment('DOVEXA_CAD');
const _kAutoPanel = bool.fromEnvironment('DOVEXA_PANEL');
const _kAutoSlider = String.fromEnvironment('DOVEXA_SLIDER');
const _kAutoColor = String.fromEnvironment('DOVEXA_COLOR');
const _kAutoStock = bool.fromEnvironment('DOVEXA_STOCK');
const _kAutoHide = String.fromEnvironment(
  'DOVEXA_HIDE',
); // "5,7": categorías de G-code a ocultar
const _kAutoMeasure = String.fromEnvironment(
  'DOVEXA_MEASURE',
); // "fx1,fy1,fx2,fy2" (fracciones de pantalla)
const _kHomeShot = bool.fromEnvironment('DOVEXA_HOME_SHOT');

class ViewerPage extends StatefulWidget {
  const ViewerPage({super.key, this.embedded = false, this.initialPath, this.active = true, this.camera, this.onClose});

  /// Dentro de Multivista: sin inicio, bienvenida ni pistas; la cierra quien la aloja.
  final bool embedded;
  final String? initialPath;
  final bool active;
  final OrbitCamera? camera;
  final VoidCallback? onClose;
  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> with WidgetsBindingObserver {
  final _headerKey = GlobalKey(), _cardKey = GlobalKey();
  late final OrbitCamera cam = widget.camera ?? OrbitCamera();
  final GlobalKey _boundary = GlobalKey();
  final GlobalKey<ScaffoldState> _scaffold = GlobalKey<ScaffoldState>();
  DovexaRenderer? _renderer;
  Document? _doc;
  final Set<SceneNode> _selected = {};
  String? _error;
  int? _errorPlate;
  String? _errorPath; // archivo que falló (se reintenta al cambiar de idioma para traducir el aviso)
  String? _errorAddFor; // modelo al que faltan archivos externos (ofrece añadirlos)
  List<Widget> _chips = const [];
  final Set<int> _hidden = {};
  bool _loading = false;
  int _loadSeq = 0; // la carga más reciente manda; una anterior que acaba tarde se descarta
  String _loadingName = '';
  String? _loadingNote;
  bool _introPlayed = false;

  /// Bienvenida: null mientras no se sabe si la app llega con un archivo.
  bool? _welcome = Units.seen.contains('welcome') || _kAutoOpen.isNotEmpty ? false : null;

  // Pistas de la primera vez que se abre cada tipo de archivo.
  TipFamily? _tipFamily;
  int _tipStep = 0;
  List<Tip> _tips = const [];

  void _showWelcome() {
    Units.resetSeen();
    setState(() => _welcome = true);
  }

  void _endWelcome() {
    Units.markSeen('welcome');
    setState(() => _welcome = false);
  }

  void _openSample() {
    final p = sampleRequest.value;
    if (p == null || !mounted) return;
    sampleRequest.value = null;
    _introPlayed = true;
    _open(p);
  }

  void _closeTips() => setState(() {
        _tipFamily = null;
        _tips = const [];
      });

  void _nextTip() {
    if (_tipStep + 1 < _tips.length) {
      setState(() => _tipStep++);
    } else {
      _closeTips();
    }
  }

  /// Con la barra ya hecha: elige las pistas (la primera vez de esa familia) y señala el botón.
  void _tipToolbar(Document doc, List<Widget> items) {
    if (_kAutoOpen.isNotEmpty || widget.embedded) return;
    final family = switch (doc) {
      ModelDocument() => _cad != null ? TipFamily.cad : TipFamily.mesh,
      DrawingDocument d => d.isPlan ? TipFamily.plan : TipFamily.vector,
      ToolpathDocument d => d.toolpath.isFdm ? TipFamily.print : TipFamily.cnc,
      PointCloudDocument() => TipFamily.cloud,
    };
    if (_tipFamily != family) {
      _tips = const [];
      if (Units.seen.contains('tip_${family.name}')) return;
      Units.markSeen('tip_${family.name}');
      _tipFamily = family;
      _tipStep = 0;
    }
    final bar = {for (final b in items.whereType<ToolButton>()) b.tooltip};
    _tips = [for (final t in tipsFor(family)) if (t.tool == null || bar.contains(t.tool)) t];
    // Con un panel abierto no hay pista a la vista: tampoco marco.
    if (_tipStep >= _tips.length || _panel != null) return;
    final target = _tips[_tipStep].tool;
    final i = items.indexWhere((w) => w is ToolButton && w.tooltip == target);
    if (i < 0) return;
    final b = items[i] as ToolButton;
    items[i] = ToolButton(
      icon: b.icon,
      tooltip: b.tooltip,
      active: b.active,
      hint: true,
      onTap: () {
        b.onTap();
        _nextTip();
      },
    );
  }
  ViewMode _mode = ViewMode.shaded;
  Size _viewport = Size.zero;

  // Trayectorias
  int _layerLo = 0, _layerHi = 1 << 30;
  double _layerFrac = 1.0;
  bool _playing = false;
  Timer? _playTimer;
  bool _showTravels = false;
  double _cncProg = 1.0;
  bool _showStock = false;
  bool _drawerOpen = false;
  StockSim? _sim;
  Scene? _stockScene;
  DovexaRenderer? _renderer2;
  int _lastStockBuild = 0;
  bool _stockBusy = false;
  bool _stockRewind = false;
  Timer? _stockTimer;

  /// Fija el avance del programa CNC y, si se ve el material, talla la pieza hasta ahí.
  void _setCncProg(double v) {
    _cncProg = v;
    if (_showStock) _refreshStock();
  }

  void _refreshStock() {
    final d = _doc;
    if (d is! ToolpathDocument) return;
    final t = d.toolpath;
    final sim = _sim ??= StockSim(t);
    // Se talla a ratos cortos para que la pantalla siga respondiendo.
    final seg = (_cncProg * t.paths.segmentCount).round();
    final rewind = _stockScene != null && (_stockRewind || seg < sim.applied);
    final done = sim.advanceTo(seg, budget: const Duration(milliseconds: 12));
    _stockRewind = rewind && !done;
    _stockBusy = !done;
    if (!done) {
      _stockTimer ??= Timer(const Duration(milliseconds: 4), () {
        _stockTimer = null;
        if (!mounted || !_showStock) return;
        final shown = _stockScene;
        _refreshStock();
        // Redibujar en cada rato costaba más que tallar: solo con malla nueva o al terminar.
        if (!identical(shown, _stockScene) || !_stockBusy) setState(() {});
      });
    }
    // Durante la reproducción la malla se rehace como mucho unas 15 veces por segundo;
    // mientras faltan movimientos por tallar, unas 2.
    // Al retroceder se retalla desde el bruto: se deja la malla anterior hasta terminar.
    if (_stockRewind) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final wait = !done ? 500 : (_playing ? 66 : 0);
    if (_stockScene != null && now - _lastStockBuild < wait) return;
    _lastStockBuild = now;
    _stockScene = sim.buildScene();
  }

  void _toggleStock() {
    final d = _doc;
    if (d is! ToolpathDocument) return;
    setState(() {
      _showStock = !_showStock;
      if (_showStock) {
        _renderer2 ??= _renderer?.clone();
        _refreshStock();
      } else {
        _stockScene = null;
        _stockBusy = false;
      }
    });
  }

  /// Fracción de segmentos visibles hasta la capa superior (y su avance parcial).
  double get _progress {
    final d = _doc;
    if (d is! ToolpathDocument) return 1.0;
    final t = d.toolpath;
    if (!t.isFdm) return _cncProg;
    final total = t.paths.segmentCount;
    if (total == 0 || t.layerCount == 0) return 1.0;
    final hi = _layerHi.clamp(0, t.layerCount - 1);
    final a = t.layerFirstSeg[hi], b = t.layerFirstSeg[hi + 1];
    return (a + (b - a) * _layerFrac) / total;
  }

  void _setRange(int lo, int hi) {
    final d = _doc;
    if (d is! ToolpathDocument) return;
    _stopPlay();
    final n = d.toolpath.layerCount;
    setState(() {
      _layerLo = lo.clamp(0, n - 1);
      _layerHi = hi.clamp(_layerLo, n - 1);
      _layerFrac = 1;
    });
  }

  void _stopPlay() {
    _playTimer?.cancel();
    _playTimer = null;
    _interactingNow = false;
    if (!_playing) return;
    setState(() {
      _playing = false;
      // La reproducción rehace la malla a ratos: al parar se pone al día.
      if (_showStock) _refreshStock();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Units.notifier.removeListener(_onUnitsChanged);
    L.choice.removeListener(_onUnitsChanged);
    L.systemTick.removeListener(_onSystemLocale);
    sidePanel.removeListener(_onSidePanel);
    if (!widget.embedded) {
      tutorialReplay.removeListener(_showWelcome);
      sampleRequest.removeListener(_openSample);
    }
    _playTimer?.cancel();
    _disposeCad();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _playing) _stopPlay();
  }

  void _togglePlay() {
    final d = _doc;
    if (d is! ToolpathDocument) return;
    if (_playing) return _stopPlay();
    final t = d.toolpath;
    if (!t.isFdm) {
      if (_cncProg >= 1) _setCncProg(0);
      _playTimer = Timer.periodic(const Duration(milliseconds: 33), (_) {
        final nx = _cncProg + 0.033 / 30;
        if (nx >= 1) {
          setState(() => _setCncProg(1));
          _stopPlay();
        } else {
          setState(() => _setCncProg(nx));
        }
      });
      _interactingNow = true;
      setState(() => _playing = true);
      return;
    }
    final n = t.layerCount;
    if (n == 0) return;
    if (_layerHi.clamp(0, n - 1) >= n - 1 && _layerFrac >= 1) {
      _layerHi = _layerLo;
      _layerFrac = 0;
    }
    // La impresión completa se reproduce en unos 30 s.
    final perTick = math.max(t.paths.segmentCount / 30 * 0.033, 40.0);
    _playTimer = Timer.periodic(const Duration(milliseconds: 33), (_) {
      final hi = _layerHi.clamp(0, n - 1);
      var seg =
          t.layerFirstSeg[hi] +
          (t.layerFirstSeg[hi + 1] - t.layerFirstSeg[hi]) * _layerFrac +
          perTick;
      final total = t.paths.segmentCount;
      if (seg >= total) {
        setState(() {
          _layerHi = n - 1;
          _layerFrac = 1;
        });
        _stopPlay();
        return;
      }
      final l = t.layerOfSegment(seg.floor());
      final span = t.layerFirstSeg[l + 1] - t.layerFirstSeg[l];
      setState(() {
        _layerHi = l;
        _layerFrac = span == 0 ? 1 : (seg - t.layerFirstSeg[l]) / span;
      });
    });
    _interactingNow = true;
    setState(() => _playing = true);
  }

  // Medición 2D
  bool _measuring = false;
  bool _needsFit = false;

  /// Pantalla completa: sin cabecera ni barra, para dejarle todo el sitio al archivo.
  bool _fullScreen = false;

  /// La vista se ha movido a mano desde el último ajuste: al cambiar de pantalla no se toca.
  bool _viewMoved = false;
  CadController? _cad;
  DrawingController? _draw;
  PlanController? _plan;
  bool _planMeasuring = false, _planSearching = false;
  CloudController? _cloud;
  StlController? _stl;
  ThreeMfController? _tmf;
  MeshFileController? _mesh;
  final List<vm.Vector2> _measure = [];
  List<Shape>? _shapes;
  Shape? _shape;
  static const _intents = MethodChannel('dovexa/intent');
  int _repaint = 0;
  final ValueNotifier<int> _overlayTick = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    if (widget.embedded) _welcome = false;
    WidgetsBinding.instance.addObserver(this);
    cam.addListener(() => _overlayTick.value++);
    Units.notifier.addListener(_onUnitsChanged);
    L.choice.addListener(_onUnitsChanged);
    L.systemTick.addListener(_onSystemLocale);
    sidePanel.addListener(_onSidePanel);
    if (!widget.embedded) {
      tutorialReplay.addListener(_showWelcome);
      sampleRequest.addListener(_openSample);
    }
    // Archivos recibidos desde "Abrir con" o "Compartir" (Android).
    if (Platform.isAndroid && !widget.embedded) {
      _intents.setMethodCallHandler((c) async {
        if (c.method == 'open' && mounted) _openIncoming(c.arguments as String);
      });
    }
    DovexaRenderer.instance()
        .then((r) async {
          if (!mounted) return;
          setState(() => _renderer = widget.embedded ? r.clone() : r);
          if (widget.embedded) {
            if (widget.initialPath != null) _open(widget.initialPath!);
            return;
          }
          await _skipWelcomeForOldUsers();
          if (!mounted) return;
          if (Platform.isAndroid) {
            final shared = await _intents.invokeMethod<String>('initial');
            if (shared != null && mounted) _openIncoming(shared);
          }
          if (_kAutoOpen.isNotEmpty) _open(_kAutoOpen);
          if (_kHomeShot) _maybeShot(delay: 3600);
          if (mounted && _welcome == null) setState(() => _welcome = true);
        })
        .catchError((Object e) {
          if (mounted) {
            setState(() {
              _error = '$e';
              _welcome = false;
            });
          }
        });
  }

  /// Android entrega una ruta, o varias separadas por salto de línea.
  void _openIncoming(String arg) {
    final all = arg.split('\n').where((p) => p.isNotEmpty).toList();
    final paths = all.where((p) => !p.startsWith('#')).toList();
    final total = all.length > paths.length ? int.tryParse(all.last.substring(1)) ?? 0 : 0;
    if (paths.length > 1) {
      openMany(context, paths, total);
    } else if (paths.isNotEmpty) {
      _open(paths.first);
    }
  }

  /// Quien ya usaba la app no ve la bienvenida: ni al actualizar (sin nada anotado y con
  /// recientes, tampoco pistas) ni si su primer arranque fue abriendo un archivo de fuera.
  Future<void> _skipWelcomeForOldUsers() async {
    if (_welcome != null) return;
    final old = Units.seen.isEmpty && (await RecentsStore.load()).isNotEmpty;
    if (!old && !Units.seen.contains('own_file')) return;
    if (old) {
      for (final f in TipFamily.values) {
        await Units.markSeen('tip_${f.name}');
      }
      await Units.markSeen('own_file');
    }
    await Units.markSeen('welcome');
    if (mounted) setState(() => _welcome = false);
  }

  String? _openedPath;
  int? _openedPlate;

  /// Android guarda cuál es, por si cierra la app en segundo plano.
  void _rememberOpen(String? path) {
    if (Platform.isAndroid && !widget.embedded) _intents.invokeMethod<void>('current', path);
  }

  /// Al cambiar de sistema de unidades se vuelve a abrir el archivo para rehacer los resúmenes (chips).
  void _onSystemLocale() => _onUnitsChanged(system: true);

  void _onUnitsChanged({bool system = false}) {
    if (!mounted) return;
    final p = _openedPath;
    if (_doc != null && p != null && !_loading) {
      _open(p, gcodePlate: _openedPlate, sheet: _plan?.doc.sheet, keepSheets: !system, keepView: true);
    } else if (_error != null && _errorPath != null && !_loading) {
      _open(_errorPath!, gcodePlate: _errorPlate, keepSheets: !system);
    } else {
      setState(() {});
    }
  }

  bool _picking = false;

  Future<void> _pick() async {
    if (_picking) return;
    _picking = true;
    final String? path;
    try {
      final files = await FilePicker.pickFiles();
      path = files.isEmpty ? null : files.first.path;
    } finally {
      _picking = false;
    }
    if (path != null) await _open(path);
  }

  void _onDrawChanged() {
    if (mounted) {
      setState(() => _repaint++);
      _overlayTick.value++;
    }
  }

  /// El plano se repinta solo; aquí cambian los botones y los gestos al medir o buscar.
  void _onPlanChanged() {
    final p = _plan;
    if (mounted && p != null && (p.measuring != _planMeasuring || p.searching != _planSearching)) {
      setState(() {
        _planMeasuring = p.measuring;
        _planSearching = p.searching;
      });
    }
  }

  void _onPlanLayers() {
    setState(() {
      _repaint++;
      _shape = null; // podía ser de una capa que se acaba de apagar
    });
    _overlayTick.value++;
  }

  /// Margen del dedo en unidades del dibujo.
  double get _fingerRadius => 18 * 2 * cam.distance * math.tan(cam.fovY / 2) / _viewport.height;

  void _planTouched() {
    final p = _plan!;
    if (p.needsRealLength) askRealLength(context, p);
  }

  /// Decimales del tamaño de un plano: pulgadas y pies con la precisión del oficio (1/32 in, 3 mm).
  static int _sizeDigits(LengthUnit? u, double minSide) {
    if (u == null) return 2;
    if (identical(u, LengthUnit.inch) || identical(u, LengthUnit.usInch)) return Units.inDigits(minSide);
    if (identical(u, LengthUnit.foot) || identical(u, LengthUnit.usFoot)) return minSide >= 100 ? 2 : 3;
    return minSide < 10 ? 2 : 1;
  }

  /// Cabecera de un plano: cuánto mide y, solo si falta algo, qué no se ve.
  List<Widget> _planChips(DrawingController dc) {
    final d = dc.doc;
    final s = d.lines.bounds.size;
    // Una presentación se mide en la unidad de su papel; si no la dice, no se inventa.
    final paper = d.sheet >= 0;
    final u = paper ? _plan!.paperUnit : dc.unit;
    final shown = u == null ? null : (paper ? Units.forFile(u) : dc.displayUnit);
    final k = shown == null ? 1.0 : u!.mmPerUnit / shown.mmPerUnit;
    final nd = _sizeDigits(shown, math.min(s[0], s[1]) * k);
    var size = '${LengthUnit.numText(s[0] * k, nd)} × ${LengthUnit.numText(s[1] * k, nd)}';
    if (shown != null && (paper || dc.unitDeclared)) size = '$size ${shown.symbol}';
    final objects = d.info?.counts.values.fold<int>(0, (a, n) => a + n) ?? 0;
    final files = d.info?.missingFiles.length ?? 0;
    return [
      // Sin unidad declarada no se inventa: las medidas van sin ella hasta que se elija.
      InfoChip(Icons.straighten, size),
      if (!dc.unitFromFile)
        InfoChip(
          Icons.help_outline_rounded,
          // En una presentación el tamaño va en la unidad del papel: esta es la del modelo.
          [if (paper) '${tr('Modelo')}:', dc.unitDeclared ? dc.unit.name : tr('unidad sin indicar')].join(' '),
          color: dc.unitDeclared ? null : DT.orangeSoft,
          onTap: () => showUnitSheet(context, dc),
        ),
      // En una presentación se dice cuál, aunque no haya otra a la que cambiar.
      if (hasSheetChoice(d))
        InfoChip(Icons.article_outlined, '${sheetName(d, d.sheet)} ▾', onTap: () => _pickSheet(d))
      else if (paper)
        InfoChip(Icons.article_outlined, sheetName(d, d.sheet)),
      if (objects > 0 || files > 0)
        InfoChip(
          Icons.warning_amber_rounded,
          tr('No se ve: {l}', {
            'l': [
              if (objects == 1) tr('1 objeto') else if (objects > 1) tr('{n} objetos', {'n': objects}),
              if (files == 1) tr('1 archivo') else if (files > 1) tr('{n} archivos', {'n': files}),
            ].join(' · '),
          }),
          color: DT.orangeSoft,
          onTap: () => showMissingSheet(context, _plan!, _onPlanLayers),
        ),
    ];
  }

  /// Tamaño y unidad de un dibujo de corte: se componen al pintar, la unidad puede cambiar.
  List<Widget> _sizeChips(DrawingController dc) {
    final s = dc.doc.lines.bounds.size;
    // Los decimales salen del valor que se enseña, no del que trae el archivo, e iguales en las dos cotas.
    var d = _sizeDigits(dc.displayUnit, math.min(s[0], s[1]) * dc.unit.mmPerUnit / dc.displayUnit.mmPerUnit);
    // `len` ya añade 2 decimales en pulgadas.
    if (identical(dc.displayUnit, LengthUnit.inch) || identical(dc.displayUnit, LengthUnit.usInch)) d = math.max(0, d - 2);
    return [
      InfoChip(
        Icons.straighten,
        '${dc.len(s[0], digits: d).replaceAll(' ${dc.displayUnit.symbol}', '')} × ${dc.len(s[1], digits: d)}',
      ),
      if (!dc.unitFromFile)
        InfoChip(
          Icons.help_outline_rounded,
          dc.unitDeclared ? dc.unit.name : tr('unidad sin indicar'),
          color: dc.unitDeclared ? null : DT.orangeSoft,
          onTap: () => showUnitSheet(context, dc),
        ),
    ];
  }

  /// Otra presentación es otra lectura del mismo archivo.
  void _pickSheet(DrawingDocument d) => showSheetsSheet(context, d, (i) {
    final p = _openedPath;
    if (p != null && !_loading && i != d.sheet) _open(p, sheet: i, keepView: true);
  });

  Widget _drawingMeasureButton() => ToolButton(
    icon: Icons.straighten_rounded,
    tooltip: tr('Medir'),
    active: _measuring,
    onTap: () {
      setState(() {
        _measuring = !_measuring;
        _measure.clear();
        _shape = null;
      });
      _overlayTick.value++;
    },
  );

  void _onCloudChanged() {
    if (mounted) {
      setState(() => _repaint++);
      _overlayTick.value++;
      cam.touch();
    }
  }

  void _disposeCad() {
    _cloud?.removeListener(_onCloudChanged);
    _cloud?.dispose();
    _cloud = null;
    _mesh?.removeListener(_onTmfChanged);
    _mesh?.dispose();
    _mesh = null;
    _tmf?.removeListener(_onTmfChanged);
    _tmf?.dispose();
    _tmf = null;
    _stl?.removeListener(_onStlChanged);
    _stl?.dispose();
    _stl = null;
    _draw?.removeListener(_onDrawChanged);
    _playTimer?.cancel();
    _draw?.dispose();
    _draw = null;
    _plan?.removeListener(_onPlanChanged);
    _plan?.dispose();
    _plan = null;
    _planMeasuring = _planSearching = false;
    _cad?.removeListener(_onCadChanged);
    _cad?.dispose();
    _stockTimer?.cancel();
    _stockTimer = null;
    final d = _doc;
    if (d is ModelDocument) d.scene.dispose();
    _cad = null;
  }

  (bool, int)? _bedSeen; // cama a la vista e impresora, para reencuadrar al cambiarlas

  void _onStlChanged() {
    _stl?.refreshOverlays();
    final c = _stl;
    if (c != null) {
      final now = (c.showBed, c.bed);
      final was = _bedSeen;
      _bedSeen = now;
      if (was != null && was != now && (c.showBed || was.$1)) _focusSelection();
    }
    if (mounted) setState(() => _repaint++);
    cam.touch();
  }

  void _onTmfChanged() {
    if (mounted) setState(() => _repaint++);
    cam.touch();
  }

  double _explodeSeen = 0;

  void _onSidePanel() {
    if (mounted) setState(() => _repaint++);
    _overlayTick.value++;
    cam.touch();
  }

  void _onCadChanged() {
    final explode = _cad?.options.explode ?? 0;
    if (explode != _explodeSeen) {
      _explodeSeen = explode;
      _focusSelection(); // las piezas separadas no se salen de la pantalla
    }
    if (mounted) setState(() => _repaint++);
  }

  void _showNotes(String title, List<String> items) {
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final t in items)
                Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('• $t')),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Cerrar')))],
      ),
    );
  }

  void _closeDoc({bool keepPane = false}) {
    sidePanel.value = null;
    if (widget.embedded && !keepPane) return widget.onClose?.call();
    _rememberOpen(null);
    _disposeCad();
    setState(() {
      _doc = null;
      _error = null;
      _selected.clear();
      _measure.clear();
      _shapes = null;
      _shape = null;
      _measuring = false;
      _hidden.clear();
      _chips = const [];
      _openedPath = null;
      _fullScreen = false;
      _tipFamily = null;
    });
  }

  Future<void> _open(String path, {int? gcodePlate, int? sheet, bool keepSheets = false, bool keepView = false}) async {
    final switching = sheet != null && _plan != null && sheet != _plan!.doc.sheet;
    // Al retraducir se conservan la vista de cámara y la medida en curso.
    final t0 = keepView ? _tmf : null, s0 = keepView ? _stl : null;
    final tmfSnap = t0 == null
        ? null
        : (t0.plate, t0.showAux, t0.showBed, {...t0.hiddenSlots}, {...t0.hiddenObjects}, t0.isolated, t0.measuring,
            List<vm.Vector3>.of(t0.points), t0.sectionAxis, t0.sectionT, t0.sectionFlip);
    final stlSnap = s0 == null
        ? null
        : (s0.measuring, List<vm.Vector3>.of(s0.points), s0.sectionAxis, s0.sectionT, s0.sectionFlip);
    final snap = keepView
        ? (cam.target.clone(), cam.distance, cam.yaw, cam.pitch, cam.ortho, List<vm.Vector2>.of(_measure), _measuring)
        : null;
    // Una hoja o panel abierto sería del archivo anterior: se cierran al llegar otro
    // (salvo al retraducir por un cambio de unidades/idioma: esa hoja se cierra sola).
    if (mounted && !keepSheets) {
      _scaffold.currentState?.closeEndDrawer();
      if (!widget.embedded) Navigator.of(context).popUntil((r) => r.isFirst);
    }
    sidePanel.value = null; // usa el controlador del archivo que se va a sustituir
    final seq = ++_loadSeq;
    String? note;
    try {
      final mb = File(path).lengthSync() / 1e6;
      // Medido: STEP de 15 MB tarda 5 s en un Mac y 31 s en una tableta Android de gama media.
      final perMb = Platform.isAndroid ? 2.1 : 0.35;
      final isCad = RegExp(
        r'\.(step|stp|iges|igs|stpz)$',
        caseSensitive: false,
      ).hasMatch(path);
      final cached = isCad && cadCacheHit(path);
      final secs = (mb * (isCad ? perMb * (cached ? 0.27 : 1) : perMb * 0.05))
          .round();
      if (secs >= 8) {
        note =
            tr('Archivo grande ({mb} MB)\nPuede tardar unos {s} segundos{extra}', {
              'mb': mb.toStringAsFixed(0),
              's': secs,
              'extra': cached
                  ? tr('\n(ya se abrió antes: más rápido)')
                  : isCad
                      ? tr('\nLa próxima vez abrirá mucho antes')
                      : '',
            });
      }
    } catch (_) {}
    setState(() {
      _welcome = false; // un archivo recibido de fuera no espera a la bienvenida
      if (!keepView) {
        _fullScreen = _viewMoved = false;
        _tipFamily = null;
        _tips = const [];
      }
      _loading = true;
      _loadingName = path.split('/').last;
      _loadingNote = note;
      _error = null;
      _errorAddFor = null;
      _errorPath = null;
      _errorPlate = null;
    });
    try {
      final loadWatch = Stopwatch()..start();
      final doc = await loadDocument(path, gcodePlate: gcodePlate, sheet: sheet);
      if (seq != _loadSeq) {
        if (doc is ModelDocument) doc.scene.dispose();
        return;
      }
      // El mismo plano, vuelto a leer: sigue con las capas que el usuario había dejado.
      final before = keepView ? _plan : null;
      if (before != null && doc is DrawingDocument && doc.isPlan) {
        final on = {for (final l in before.doc.layers) l.name: l.on};
        for (final l in doc.layers) {
          l.on = on[l.name] ?? l.on;
        }
        doc.applyLayers();
      }
      _openedPath = path;
      _openedPlate = gcodePlate;
      if (_kAutoCad.isNotEmpty) {
        // ignore: avoid_print
        print('LOAD ${loadWatch.elapsedMilliseconds} ms');
      }
      // La primera vez aún no hay vista dibujada: se usa el tamaño de la pantalla.
      final screen = MediaQuery.of(context).size;
      cam.aspect = _viewport.height > 0
          ? _viewport.width / _viewport.height
          : (screen.height > 0 ? screen.width / screen.height : 0.5);
      // Si la ventana aún no tiene tamaño (Android al arrancar), se reencuadra al conocerlo.
      _needsFit = _viewport.height <= 0 && screen.height <= 0;
      _selected.clear();
      _measure.clear();
      _shapes = null;
      _shape = null;
      _measuring = false;
      _hidden.clear();
      final chips = <Widget>[];
      cam.zoomRange = doc is DrawingDocument && doc.isPlan ? (1e-4, 1e4) : (0.02, 60);
      DrawingController? pendingDraw;
      CloudController? pendingCloud;
      switch (doc) {
        case ModelDocument d:
          cam
            ..ortho = false
            ..orbitEnabled = true;
          cam.setView(-0.785, 0.615);
          cam.fit(d.scene.bounds());
          final s = d.scene.bounds().size;
          if (_isAssembly(d)) {
            chips
              ..add(
                InfoChip(
                  Icons.view_in_ar_outlined,
                  tr('{n} piezas', {'n': d.scene.parts.length}),
                ),
              )
              ..add(
                InfoChip(
                  Icons.layers_outlined,
                  tr('{n} instancias', {'n': d.scene.instances(onlyVisible: false).length}),
                ),
              );
          }
          if (d.scene.cad != null) {
            final u = Units.forFile(LengthUnit.fromFile(d.scene.cad!.unit));
            final nPmi = d.scene.cad!.pmi
                .where((p) => p.kind != PmiKind.datum)
                .length;
            if (nPmi > 0) {
              chips.add(
                InfoChip(Icons.rule_rounded, tr('{n} cotas y tolerancias', {'n': nPmi})),
              );
            }
            chips.add(InfoChip(Icons.straighten, u.dims(s)));
          } else {
            chips
              ..add(
                InfoChip(
                  Icons.change_history,
                  _fmtCount(d.scene.triangleCount, trianglesWord),
                ),
              )
              ..add(
                InfoChip(
                  Icons.straighten,
                  '${_fmtSize(s[0])} × ${_fmtSize(s[1])} × ${_fmtSize(s[2])} ${RegExp(r'\.(glb|gltf)$', caseSensitive: false).hasMatch(_openedPath ?? '') ? Units.sym('m') : 'u'}',
                ),
              );
          }
        case DrawingDocument d:
          cam
            ..ortho = true
            ..orbitEnabled = false;
          cam.setView(-math.pi / 2, math.pi / 2 - 0.0005);
          d.isPlan ? cam.fitPlane(d.lines.bounds) : cam.fit(d.lines.bounds);
          pendingDraw = DrawingController(d);
          // La unidad que eligió el usuario tampoco se olvida.
          final unit = before?.units;
          if (unit != null && unit.unitDeclared && !unit.unitFromFile) pendingDraw.setUnit(unit.unit);
          if (d.isPlan) {
            _needsFit = true; // se reajusta cuando ya está la cabecera, para dejar el plano debajo
            break; // la cabecera del plano se compone al pintar: [_planChips]
          }
          final dc = pendingDraw;
          final isPlot = d.info?.format.startsWith('HPGL') ?? false;
          if (isPlot) {
            chips.add(
              InfoChip(
                Icons.timeline,
                tr('dibujo {l}', {'l': Units.len(d.info!.drawMm)}),
              ),
            );
          }
          if (!isPlot && d.lines.segmentCount < 400000) {
            try {
              chips.add(
                ListenableBuilder(
                  listenable: dc,
                  builder: (_, _) => Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      InfoChip(Icons.content_cut_rounded, dc.summary),
                      InfoChip(
                        dc.readyToCut ? Icons.check_circle_outline_rounded : Icons.warning_amber_rounded,
                        dc.readyToCut
                            ? tr('Listo para cortar')
                            : (dc.problems.length == 1 ? tr('1 aviso') : tr('{n} avisos', {'n': dc.problems.length})),
                        color: dc.readyToCut ? DT.mint : DT.orangeSoft,
                        onTap: dc.readyToCut
                            ? null
                            : () => _showNotes(tr('Avisos'), [for (final p in dc.problems) dc.problemText(p)]),
                      ),
                    ],
                  ),
                ),
              );
            } catch (_) {}
          }
          final vi = d.info;
          if (vi != null) {
            chips.add(InfoChip(Icons.description_outlined, vectorBadge(vi)));
            if (vi.format.startsWith('HPGL') && vi.pens.isNotEmpty) {
              chips.add(
                InfoChip(
                  Icons.edit_outlined,
                  vi.pens.length == 1
                      ? tr('1 pluma')
                      : tr('{n} plumas', {'n': vi.pens.length}),
                ),
              );
            }
            if (vi.warnings.isNotEmpty) {
              chips.add(
                InfoChip(
                  Icons.info_outline_rounded,
                  vi.warnings.length == 1
                      ? tr('1 nota')
                      : tr('{n} notas', {'n': vi.warnings.length}),
                  color: DT.orangeSoft,
                  onTap: () => _showNotes(tr('Notas'), vi.warnings),
                ),
              );
            }
          }
        case ToolpathDocument d:
          cam
            ..ortho = false
            ..orbitEnabled = true;
          cam.setView(-0.785, 0.615);
          _fitPath(d);
          _stopPlay();
          _layerLo = 0;
          _layerHi = 1 << 30;
          _layerFrac = 1.0;
          _cncProg = 1.0;
          _showStock = false;
          _stockBusy = false;
          _sim = null;
          _stockScene = null;
          _showTravels = false;
          final t = d.toolpath;
          final sum = t.summary;
          final cnc = t.stats.cnc;
          if (cnc != null) {
            // Tamaño de lo que se corta (en Z, hasta la cara superior): ni rápidos ni plano de seguridad.
            final cb = t.paths.bounds;
            final e = t.paths.segmentCount > 0
                ? [
                    cb.max[0] - cb.min[0],
                    cb.max[1] - cb.min[1],
                    cutTop(t) - cb.min[2],
                  ]
                : [for (var q = 0; q < 3; q++) cnc.envMax[q] - cnc.envMin[q]];
            chips.add(
              InfoChip(
                Icons.straighten,
                Units.dimsPlain(e, d: 0),
              ),
            );
            if (sum.seconds != null) {
              chips.add(
                InfoChip(Icons.schedule, '≈ ${formatDuration(sum.seconds!)}'),
              );
            }
            final nt = {for (final c in cnc.tools) c.number}.length;
            if (nt > 0) {
              chips.add(
                InfoChip(
                  Icons.build_outlined,
                  nt == 1 ? tr('1 herramienta') : tr('{n} herramientas', {'n': nt}),
                ),
              );
            }
            if (cnc.rapidPlunges > 0 || cnc.noSpindle || cnc.usesFlow) {
              chips.add(
                InfoChip(
                  Icons.warning_amber_rounded,
                  tr('Avisos'),
                  color: DT.orangeSoft,
                  onTap: () => _scaffold.currentState?.openEndDrawer(),
                ),
              );
            }
          } else {
            chips.add(InfoChip(Icons.layers_outlined, (t.layerCount == 1 ? tr('{n} capa', {'n': 1}) : tr('{n} capas', {'n': Units.fmt(t.layerCount.toDouble(), d: 0)}))));
            if (sum.seconds != null) {
              chips.add(
                InfoChip(
                  Icons.schedule,
                  (sum.secondsFromSlicer ? '' : '≈ ') +
                      formatDuration(sum.seconds!),
                ),
              );
            }
            if (sum.filaments.isNotEmpty) {
              chips.add(
                InfoChip(
                  Icons.scale_outlined,
                  Units.grams(sum.totalGrams, d: sum.totalGrams < 10 ? 1 : 0),
                ),
              );
            }
          }
        case PointCloudDocument d:
          cam
            ..ortho = false
            ..orbitEnabled = true;
          cam.setView(-0.785, 0.615);
          cam.fit(d.cloud.bounds);
          pendingCloud = CloudController(d.cloud);
          final ci = d.cloud.info;
          final cu = Units.cloudLabel(ci);
          final ck = Units.cloudFactor(ci);
          final ce = ci.minAbs != null && ci.maxAbs != null
              ? [for (var k = 0; k < 3; k++) ci.maxAbs![k] - ci.minAbs![k]]
              : d.cloud.bounds.size;
          chips
            ..add(
              InfoChip(
                Icons.grain,
                ci.sampled
                    ? tr('{a} de {b}', {
                        'a': _fmtCount(d.cloud.totalLoaded, pointsWord),
                        'b': _fmtCount(ci.totalPoints, pointsWord),
                      })
                    : _fmtCount(d.cloud.count, pointsWord),
              ),
            )
            ..add(
              InfoChip(
                Icons.straighten,
                '${_fmtSize(ce[0] * ck)} × ${_fmtSize(ce[1] * ck)} × ${_fmtSize(ce[2] * ck)}$cu',
              ),
            )
            ..add(InfoChip(Icons.description_outlined, ci.format));
          if (ci.crs != null) {
            chips.add(InfoChip(Icons.public, ci.crs!.length > 28 ? '${ci.crs!.substring(0, 27)}…' : ci.crs!));
          }
          if (ci.warnings.isNotEmpty) {
            chips.add(
              InfoChip(
                Icons.info_outline_rounded,
                ci.warnings.length == 1
                    ? tr('1 nota')
                    : tr('{n} notas', {'n': ci.warnings.length}),
                color: DT.orangeSoft,
                onTap: () => _showNotes(tr('Notas'), ci.warnings),
              ),
            );
          }
      }
      final plan = doc is DrawingDocument && doc.isPlan ? PlanController(doc, pendingDraw!) : null;
      if (keepView && _plan != null) plan?.adopt(_plan!);
      _disposeCad();
      _draw = pendingDraw?..addListener(_onDrawChanged);
      _plan = plan
        ?..frame = cam.fit
        ..addListener(_onPlanChanged);
      _planMeasuring = plan?.measuring ?? false;
      _planSearching = plan?.searching ?? false;
      _cloud = pendingCloud?..addListener(_onCloudChanged);
      if (doc is ModelDocument && doc.scene.cad != null) {
        _cad = CadController(doc.scene)..addListener(_onCadChanged);
      } else if (doc is ModelDocument &&
          doc.scene.parts.length == 1 &&
          (path.toLowerCase().endsWith('.stl') || stlMetaOf[doc.scene.parts.first.mesh] != null)) {
        final mesh = doc.scene.parts.first.mesh;
        _bedSeen = null;
        final c = _stl = StlController(mesh, stlMetaOf[mesh], doc.name)
          ..addListener(_onStlChanged)
          ..run();
        final s = stlSnap;
        if (s != null) {
          c.measuring = s.$1;
          c.points.addAll(s.$2);
          if (s.$3 >= 0) c.setSection(s.$3, t: s.$4, flip: s.$5);
        }
      }
      if (doc is ModelDocument && _stl == null && _cad == null) {
        final pr = threeMfOf[doc.scene];
        if (pr != null) {
          final c = _tmf = ThreeMfController(doc.scene, pr, path)..addListener(_onTmfChanged);
          cam.fit(c.viewBounds());
          final t = tmfSnap;
          if (t != null) {
            // Al retraducir se conserva lo que el usuario tenía hecho.
            if (t.$1 < pr.plates.length) c.plate = t.$1;
            c.showAux = t.$2;
            c.showBed = t.$3;
            c.hiddenSlots.addAll(t.$4);
            c.hiddenObjects.addAll(t.$5);
            c.isolated = t.$6;
            c.measuring = t.$7;
            c.points.addAll(t.$8);
            c.apply(notify: false);
            if (t.$9 >= 0) c.setSection(t.$9, t: t.$10, flip: t.$11);
          }
        }
      }
      if (doc is ModelDocument && _stl == null && _cad == null && _tmf == null) {
        final mi = meshInfoOf[doc.scene];
        if (mi != null) {
          _mesh = MeshFileController(doc.scene, mi, path)
            ..addListener(_onTmfChanged);
          cam.fit(doc.scene.bounds());
        }
      }
      if (snap != null && !switching && _doc.runtimeType == doc.runtimeType) {
        cam
          ..target = snap.$1
          ..distance = snap.$2
          ..yaw = snap.$3
          ..pitch = snap.$4
          ..ortho = snap.$5;
        _measure
          ..clear()
          ..addAll(snap.$6);
        _measuring = snap.$7;
      }
      setState(() {
        _doc = doc;
        _chips = chips;
      });
      if (isSample(path)) {
        _rememberOpen(null);
      } else {
        Units.markSeen('own_file');
        RecentsStore.add(path);
        _rememberOpen(path);
        ReviewPrompt.opened(context, () => mounted && _doc == doc && _error == null);
      }
      if (_kAutoSelect.isNotEmpty && doc is ModelDocument)
        _autoSelect(doc.scene);
      if (_kAutoSlider.isNotEmpty && doc is ToolpathDocument) {
        // «alto» o «bajo,alto» como fracción de capas
        final v = _kAutoSlider.split(',').map(double.parse).toList();
        final n = doc.toolpath.layerCount;
        setState(() {
          if (v.length == 2) _layerLo = (v[0] * (n - 1)).round();
          _layerHi = (v.last * (n - 1)).round();
        });
      }
      if (doc is ToolpathDocument && !doc.toolpath.isFdm) {
        final sim = _sim ??= StockSim(doc.toolpath);
        // El material se ve por defecto si el programa realmente talla (no es grabado plano).
        if (_kAutoStock ||
            sim.depth > 0.2 && doc.toolpath.paths.segmentCount < 150000) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!_showStock) _toggleStock();
          });
        }
      }
      if (_kAutoColor.isNotEmpty && doc is ToolpathDocument) {
        _setColorMode(
          ToolpathColorMode.values.firstWhere((m) => m.name == _kAutoColor),
        );
      }
      if (_kAutoHide.isNotEmpty && doc is ToolpathDocument) {
        _setHidden({for (final s in _kAutoHide.split(',')) int.parse(s)});
      }
      if (_kAutoMeasure.isNotEmpty && doc is DrawingDocument) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final f = _kAutoMeasure.split(',').map(double.parse).toList();
          setState(() => _measuring = true);
          _tapMeasure(
            Offset(f[0] * _viewport.width, f[1] * _viewport.height),
            doc,
          );
          _tapMeasure(
            Offset(f[2] * _viewport.width, f[3] * _viewport.height),
            doc,
          );
        });
      }
      if (_kAutoCad.isNotEmpty && _cloud != null) {
        // Pruebas de nubes: v (vista) · i (archivo) · mode:n · size:n · cls:n (oculta clase) · clip:a,b · m:x,y,x,y (medir)
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          final c = _cloud!;
          for (final cmd in _kAutoCad.split(';')) {
            await Future<void>.delayed(const Duration(milliseconds: 600));
            if (!mounted) return;
            if (cmd == 'v') {
              showCloudViewSheet(context, c);
            } else if (cmd == 'i') {
              showCloudInfoSheet(context, c.cloud);
            } else if (cmd == 'perf' || cmd == 'perfstill') {
              final times = <ui.FrameTiming>[];
              void cb(List<ui.FrameTiming> t) => times.addAll(t);
              WidgetsBinding.instance.addTimingsCallback(cb);
              _interactingNow = cmd == 'perf';
              for (var k = 0; k < 120; k++) {
                cam.orbit(4, 0);
                await WidgetsBinding.instance.endOfFrame;
              }
              _interactingNow = false;
              WidgetsBinding.instance.removeTimingsCallback(cb);
              if (times.isNotEmpty) {
                double avg(Duration Function(ui.FrameTiming) f) =>
                    times.map((t) => f(t).inMicroseconds).reduce((a, b) => a + b) / times.length / 1000;
                // ignore: avoid_print
                print(
                  'PERF fotogramas=${times.length} construcción=${avg((t) => t.buildDuration).toStringAsFixed(1)} ms '
                  'raster=${avg((t) => t.rasterDuration).toStringAsFixed(1)} ms total=${avg((t) => t.totalSpan).toStringAsFixed(1)} ms',
                );
              }
            } else if (cmd.startsWith('mode:')) {
              final modes = c.cloud.availableModes;
              c.cloud.recolor(modes[int.parse(cmd.substring(5)) % modes.length]);
              c.changed();
            } else if (cmd.startsWith('size:')) {
              c.cloud.pointSize = double.parse(cmd.substring(5));
              c.changed();
            } else if (cmd.startsWith('cls:')) {
              c.cloud.toggleClass(int.parse(cmd.substring(4)));
              c.changed();
            } else if (cmd.startsWith('clip:')) {
              final f = cmd.substring(5).split(',').map(double.parse).toList();
              final b = c.cloud.bounds;
              final span = b.max[2] - b.min[2];
              c.cloud.setClip(b.min[2] + span * f[0], b.min[2] + span * f[1]);
              c.changed();
            } else if (cmd.startsWith('m:')) {
              final f = cmd.substring(2).split(',').map(double.parse).toList();
              c.toggleMeasure();
              c.tap(cam, Offset(f[0] * _viewport.width, f[1] * _viewport.height), _viewport);
              c.tap(cam, Offset(f[2] * _viewport.width, f[3] * _viewport.height), _viewport);
            }
          }
        });
      }
      if (_kAutoCad.isNotEmpty && _draw != null) {
        // Pruebas de dibujo: c (datos de corte) · r (revisión) · f (relleno) · p:n (ver aviso n)
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          final d = _draw!;
          for (final cmd in _kAutoCad.split(';')) {
            await Future<void>.delayed(const Duration(milliseconds: 500));
            if (!mounted) return;
            if (cmd == 'c') {
              showCutSheet(context, d);
            } else if (cmd == 'r') {
              showReviewSheet(context, d, onShow: d.show);
            } else if (cmd == 'v') {
              _plan != null ? showMissingSheet(context, _plan!, _onPlanLayers) : showVectorSheet(context, d.doc);
            } else if (cmd == 'f') {
              d.toggleFill();
            } else if (cmd.startsWith('p:')) {
              d.show(d.problems[int.parse(cmd.substring(2))]);
            } else if (cmd == 'twist') {
              // Simula dos dedos que giran 30° y se separan: comprueba la tubería real de gestos.
              final view =
                  WidgetsBinding.instance.platformDispatcher.implicitView!;
              final id = view.viewId;
              final c = Offset(_viewport.width / 2, _viewport.height / 2);
              final yaw0 = cam.yaw, dist0 = cam.distance;
              Offset at(double ang, double r, int k) =>
                  c +
                  Offset(
                        math.cos(ang + k * math.pi),
                        math.sin(ang + k * math.pi),
                      ) *
                      r;
              final b = GestureBinding.instance;
              b.handlePointerEvent(
                PointerDownEvent(
                  viewId: id,
                  pointer: 11,
                  position: at(0, 80, 0),
                ),
              );
              b.handlePointerEvent(
                PointerDownEvent(
                  viewId: id,
                  pointer: 12,
                  position: at(0, 80, 1),
                ),
              );
              for (var k = 1; k <= 20; k++) {
                final ang = k / 20 * (math.pi / 6), r = 80 + k * 6.0;
                final a = at(ang, r, 0), z = at(ang, r, 1);
                b.handlePointerEvent(
                  PointerMoveEvent(
                    viewId: id,
                    pointer: 11,
                    position: a,
                    delta: const Offset(1, 1),
                  ),
                );
                b.handlePointerEvent(
                  PointerMoveEvent(
                    viewId: id,
                    pointer: 12,
                    position: z,
                    delta: const Offset(-1, -1),
                  ),
                );
                await WidgetsBinding.instance.endOfFrame;
              }
              b.handlePointerEvent(
                PointerUpEvent(
                  viewId: id,
                  pointer: 11,
                  position: at(math.pi / 6, 200, 0),
                ),
              );
              b.handlePointerEvent(
                PointerUpEvent(
                  viewId: id,
                  pointer: 12,
                  position: at(math.pi / 6, 200, 1),
                ),
              );
              await WidgetsBinding.instance.endOfFrame;
              // ignore: avoid_print
              print(
                'TWIST giro ${((cam.yaw - yaw0) * 180 / math.pi).toStringAsFixed(1)}° · zoom ×${(dist0 / cam.distance).toStringAsFixed(2)}',
              );
            } else if (cmd == 'perf') {
              final times = <ui.FrameTiming>[];
              void cb(List<ui.FrameTiming> t) => times.addAll(t);
              WidgetsBinding.instance.addTimingsCallback(cb);
              _interactingNow = true;
              for (var k = 0; k < 120; k++) {
                cam.pan(k.isEven ? 6 : -6, 0, _viewport.height);
                await WidgetsBinding.instance.endOfFrame;
              }
              _interactingNow = false;
              WidgetsBinding.instance.removeTimingsCallback(cb);
              if (times.isNotEmpty) {
                double avg(Duration Function(ui.FrameTiming) f) =>
                    times
                        .map((t) => f(t).inMicroseconds)
                        .reduce((a, b) => a + b) /
                    times.length /
                    1000;
                // ignore: avoid_print
                print(
                  'PERF fotogramas=${times.length} construcción=${avg((t) => t.buildDuration).toStringAsFixed(1)} ms raster=${avg((t) => t.rasterDuration).toStringAsFixed(1)} ms',
                );
              }
            }
          }
        });
      }
      if (_kAutoCad.isNotEmpty && _stl != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          final c = _stl!;
          for (final cmd in _kAutoCad.split(';')) {
            await Future<void>.delayed(const Duration(milliseconds: 500));
            if (cmd == 'review') {
              while (c.report == null && c.checking) {
                await Future<void>.delayed(const Duration(milliseconds: 200));
              }
              if (mounted) showMeshReviewSheet(context, c, onHole: _focusHole);
            } else if (cmd == 'print') {
              while (c.report == null && c.checking) {
                await Future<void>.delayed(const Duration(milliseconds: 200));
              }
              if (mounted) showPrintSheet(context, c);
            } else if (cmd == 'thick') {
              await c.toggleThickness();
            } else if (cmd == 'overhang') {
              c.toggleOverhang();
            } else if (cmd == 'bed') {
              c.showBed = true;
              c.refresh();
            } else if (cmd == 'defects') {
              while (c.report == null && c.checking) {
                await Future<void>.delayed(const Duration(milliseconds: 200));
              }
              c.showDefects = true;
              c.showNonManifold = true;
              c.showInconsistent = true;
              c.refresh();
            } else if (cmd == 'perf') {
              while (c.report == null && c.checking) {
                await Future<void>.delayed(const Duration(milliseconds: 200));
              }
              // ignore: avoid_print
              print(
                'REVIEW ${c.report?.milliseconds} ms · ${c.report?.triangles} triángulos',
              );
              final times = <ui.FrameTiming>[];
              void cb(List<ui.FrameTiming> t) => times.addAll(t);
              WidgetsBinding.instance.addTimingsCallback(cb);
              _interactingNow = true;
              for (var k = 0; k < 120; k++) {
                cam.orbit(4, 0);
                await WidgetsBinding.instance.endOfFrame;
              }
              _interactingNow = false;
              WidgetsBinding.instance.removeTimingsCallback(cb);
              if (times.isNotEmpty) {
                double avg(Duration Function(ui.FrameTiming) f) =>
                    times
                        .map((t) => f(t).inMicroseconds)
                        .reduce((a, b) => a + b) /
                    times.length /
                    1000;
                // ignore: avoid_print
                print(
                  'PERF fotogramas=${times.length} construcción=${avg((t) => t.buildDuration).toStringAsFixed(1)} ms '
                  'raster=${avg((t) => t.rasterDuration).toStringAsFixed(1)} ms total=${avg((t) => t.totalSpan).toStringAsFixed(1)} ms',
                );
              }
            } else if (cmd.startsWith('v:')) {
              final f = cmd.substring(2).split(',').map(double.parse).toList();
              cam.setView(f[0], f[1]);
            } else if (cmd.startsWith('s:')) {
              final f = cmd.substring(2).split(',').map(double.parse).toList();
              c.setSection(f[0].round(), t: f[1]);
            } else if (cmd.startsWith('m:')) {
              final f = cmd.substring(2).split(',').map(double.parse).toList();
              c.measuring = true;
              final m = (_doc as ModelDocument).scene;
              for (var k = 0; k + 1 < f.length; k += 2) {
                final hit = pickHit(
                  m,
                  cam,
                  f[k] * _viewport.width,
                  f[k + 1] * _viewport.height,
                  _viewport.width,
                  _viewport.height,
                );
                if (hit != null) c.addPoint(hit.world);
              }
            }
          }
        });
      }
      if (_kAutoCad.isNotEmpty && _mesh != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          final c = _mesh!;
          for (final cmd in _kAutoCad.split(';')) {
            await Future<void>.delayed(const Duration(milliseconds: 700));
            if (!mounted) return;
            if (cmd == 'info') {
              showMeshInfoSheet(context, c, onAddFiles: () async {});
            } else if (cmd == 'parts') {
              showMeshPartsSheet(context, c, onFocus: (b) => cam.fit(b));
            } else if (cmd == 'review') {
              await c.review();
            } else if (cmd.startsWith('s:')) {
              final f = cmd.substring(2).split(',').map(double.parse).toList();
              c.setSection(f[0].round(), t: f[1]);
            } else if (cmd.startsWith('view:')) {
              applyFileView(cam, c, c.info.views[int.parse(cmd.substring(5)) % c.info.views.length]);
            } else if (cmd == 'views') {
              showMeshViewsSheet(context, c, cam);
            } else if (cmd.startsWith('variant:')) {
              c.selectVariant(int.parse(cmd.substring(8)));
            } else if (cmd == 'fit') {
              cam.fit(c.scene.bounds());
            } else if (cmd == 'plain') {
              c.toggleTextures();
            } else if (cmd.startsWith('anim:')) {
              final f = cmd.substring(5).split(',');
              final p = c.player;
              if (p != null) {
                p.select(int.parse(f[0]));
                p.seek(double.parse(f[1]));
              }
            } else if (cmd == 'play') {
              c.player?.play();
            } else if (cmd.startsWith('up:')) {
              c.setUp(cmd.substring(3));
              cam.fit(c.scene.bounds());
            } else if (cmd.startsWith('v:')) {
              final f = cmd.substring(2).split(',').map(double.parse).toList();
              cam.setView(f[0], f[1]);
            } else if (cmd.startsWith('m:')) {
              final f = cmd.substring(2).split(',').map(double.parse).toList();
              c.measuring = true;
              final m = (_doc as ModelDocument).scene;
              for (var k = 0; k + 1 < f.length; k += 2) {
                final hit = pickHit(m, cam, f[k] * _viewport.width, f[k + 1] * _viewport.height, _viewport.width, _viewport.height);
                if (hit != null) c.addPoint(hit.world);
              }
            } else if (cmd == 'perf') {
              if (c.scene.triangleCount > 400000) {
                for (var w = 0; w < 150 && c.lodScene == null; w++) {
                  await Future<void>.delayed(const Duration(milliseconds: 200));
                }
              }
              // ignore: avoid_print
              print('LOD ${c.lodScene != null ? 'listo' : 'no'}');
              final times = <ui.FrameTiming>[];
              void cb(List<ui.FrameTiming> t) => times.addAll(t);
              WidgetsBinding.instance.addTimingsCallback(cb);
              _interactingNow = true;
              for (var k = 0; k < 120; k++) {
                cam.orbit(4, 0);
                await WidgetsBinding.instance.endOfFrame;
              }
              _interactingNow = false;
              WidgetsBinding.instance.removeTimingsCallback(cb);
              if (times.isNotEmpty) {
                final tot =
                    times.map((t) => t.totalSpan.inMicroseconds).reduce((a, b) => a + b) /
                    times.length /
                    1000;
                // ignore: avoid_print
                print('PERF fotogramas=${times.length} total=${tot.toStringAsFixed(1)} ms');
              }
            }
          }
        });
      }
      if (_kAutoCad.isNotEmpty && _tmf != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          final c = _tmf!;
          for (final cmd in _kAutoCad.split(';')) {
            await Future<void>.delayed(const Duration(milliseconds: 700));
            if (!mounted) return;
            if (cmd.startsWith('plate:')) {
              c.selectPlate(int.parse(cmd.substring(6)));
              cam.fit(c.viewBounds());
            } else if (cmd == 'parts') {
              showTmfPartsSheet(context, c, onFocus: (b) => cam.fit(b));
            } else if (cmd == 'filaments') {
              showTmfFilamentsSheet(
                context,
                c,
                onToolpath: (n) => _open(c.path, gcodePlate: n),
              );
            } else if (cmd.startsWith('s:')) {
              final f = cmd.substring(2).split(',').map(double.parse).toList();
              c.setSection(f[0].round(), t: f[1]);
            } else if (cmd == 'project') {
              showTmfProjectSheet(context, c);
            } else if (cmd.startsWith('m:')) {
              final f = cmd.substring(2).split(',').map(double.parse).toList();
              c.measuring = true;
              final m = (_doc as ModelDocument).scene;
              for (var k = 0; k + 1 < f.length; k += 2) {
                final hit = pickHit(m, cam, f[k] * _viewport.width, f[k + 1] * _viewport.height, _viewport.width, _viewport.height);
                if (hit != null) c.addPoint(hit.world);
              }
            } else if (cmd == 'aux') {
              c.toggleAux();
            } else if (cmd.startsWith('toolpath:')) {
              _open(c.path, gcodePlate: int.parse(cmd.substring(9)));
              return;
            } else if (cmd.startsWith('tap:')) {
              final f = cmd.substring(4).split(',').map(double.parse).toList();
              final hit = pickHit(
                (_doc as ModelDocument).scene,
                cam,
                f[0] * _viewport.width,
                f[1] * _viewport.height,
                _viewport.width,
                _viewport.height,
              );
              if (hit != null) setState(() => _selected..clear()..add(hit.instance.node));
            } else if (cmd.startsWith('hide:')) {
              c.toggleSlot(int.parse(cmd.substring(5)));
            } else if (cmd.startsWith('iso:')) {
              c.isolate(int.parse(cmd.substring(4)));
              cam.fit(c.viewBounds());
            } else if (cmd.startsWith('v:')) {
              final f = cmd.substring(2).split(',').map(double.parse).toList();
              cam.setView(f[0], f[1]);
            } else if (cmd == 'perf') {
              for (var w = 0; w < 100 && c.lodScene == null; w++) {
                await Future<void>.delayed(const Duration(milliseconds: 200));
              }
              // ignore: avoid_print
              print('LOD ${c.lodScene != null ? 'listo' : 'no'}');
              final times = <ui.FrameTiming>[];
              void cb(List<ui.FrameTiming> t) => times.addAll(t);
              WidgetsBinding.instance.addTimingsCallback(cb);
              _interactingNow = true;
              for (var k = 0; k < 120; k++) {
                cam.orbit(4, 0);
                await WidgetsBinding.instance.endOfFrame;
              }
              _interactingNow = false;
              WidgetsBinding.instance.removeTimingsCallback(cb);
              if (times.isNotEmpty) {
                final tot =
                    times
                        .map((t) => t.totalSpan.inMicroseconds)
                        .reduce((a, b) => a + b) /
                    times.length /
                    1000;
                // ignore: avoid_print
                print('PERF fotogramas=${times.length} total=${tot.toStringAsFixed(1)} ms');
              }
            }
          }
        });
      }
      if (_kAutoCad == 'stockplay' && doc is ToolpathDocument) {
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 2500));
          final times = <ui.FrameTiming>[];
          void cb(List<ui.FrameTiming> t) => times.addAll(t);
          WidgetsBinding.instance.addTimingsCallback(cb);
          final sw = Stopwatch()..start();
          var worst = 0;
          for (var k = 1; k <= 90; k++) {
            final one = Stopwatch()..start();
            setState(() => _setCncProg(k / 90));
            worst = math.max(worst, one.elapsedMilliseconds);
            await WidgetsBinding.instance.endOfFrame;
          }
          WidgetsBinding.instance.removeTimingsCallback(cb);
          // ignore: avoid_print
          print(
            'STOCKPLAY 90 pasos en ${sw.elapsedMilliseconds} ms · simulación+malla máx ${worst} ms · '
            'fotogramas ${times.length} · raster ${(times.map((t) => t.rasterDuration.inMicroseconds).reduce((a, b) => a + b) / times.length / 1000).toStringAsFixed(1)} ms',
          );
        });
      }
      if (_kAutoCad == 'perf' && doc is ToolpathDocument) {
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 1500));
          final times = <ui.FrameTiming>[];
          void cb(List<ui.FrameTiming> t) => times.addAll(t);
          WidgetsBinding.instance.addTimingsCallback(cb);
          _interactingNow = true;
          for (var k = 0; k < 120; k++) {
            cam.orbit(4, 0);
            await WidgetsBinding.instance.endOfFrame;
          }
          _interactingNow = false;
          WidgetsBinding.instance.removeTimingsCallback(cb);
          if (times.isNotEmpty) {
            double avg(Duration Function(ui.FrameTiming) f) =>
                times.map((t) => f(t).inMicroseconds).reduce((a, b) => a + b) /
                times.length /
                1000;
            // ignore: avoid_print
            print(
              'PERF fotogramas=${times.length} construcción=${avg((t) => t.buildDuration).toStringAsFixed(1)} ms '
              'raster=${avg((t) => t.rasterDuration).toStringAsFixed(1)} ms '
              'total=${avg((t) => t.totalSpan).toStringAsFixed(1)} ms',
            );
          }
        });
      }
      if (_kAutoCad.isNotEmpty && _cad != null) {
        // Pruebas: m:x,y (medir) · s:eje,t[,1] (sección) · e:valor (explosión) · o (ortográfica) · a (atenuar)
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          final c = _cad!;
          for (final cmd in _kAutoCad.split(';')) {
            await Future<void>.delayed(const Duration(milliseconds: 400));
            if (cmd.startsWith('m:')) {
              final f = cmd.substring(2).split(',').map(double.parse).toList();
              c.measuring = true;
              c.tapMeasure(
                cam,
                Offset(f[0] * _viewport.width, f[1] * _viewport.height),
                _viewport,
              );
            } else if (cmd.startsWith('s:')) {
              final f = cmd.substring(2).split(',').map(double.parse).toList();
              c.setSection(
                f[0].round(),
                t: f[1],
                flip: f.length > 2 && f[2] > 0,
              );
            } else if (cmd.startsWith('e:')) {
              c.setExplode(double.parse(cmd.substring(2)));
            } else if (cmd == 'o') {
              cam.ortho = !cam.ortho;
              _focusSelection();
            } else if (cmd == 'a') {
              c.toggleGhost();
            } else if (cmd == 'p') {
              // Rendimiento: gira la cámara durante 120 fotogramas y mide.
              c.options.interacting = true;
              _interactingNow = true;
              final times = <ui.FrameTiming>[];
              void cb(List<ui.FrameTiming> t) => times.addAll(t);
              WidgetsBinding.instance.addTimingsCallback(cb);
              for (var k = 0; k < 120; k++) {
                cam.orbit(4, 0);
                await WidgetsBinding.instance.endOfFrame;
              }
              WidgetsBinding.instance.removeTimingsCallback(cb);
              c.options.interacting = false;
              _interactingNow = false;
              if (times.isNotEmpty) {
                double avg(Duration Function(ui.FrameTiming) f) =>
                    times
                        .map((t) => f(t).inMicroseconds)
                        .reduce((a, b) => a + b) /
                    times.length /
                    1000;
                // ignore: avoid_print
                print(
                  'PERF fotogramas=${times.length} construcción=${avg((t) => t.buildDuration).toStringAsFixed(1)} ms '
                  'raster=${avg((t) => t.rasterDuration).toStringAsFixed(1)} ms '
                  'total=${avg((t) => t.totalSpan).toStringAsFixed(1)} ms',
                );
              }
            } else if (cmd.startsWith('x:')) {
              // Pruebas: x:n elige la anotación n; x:all las dibuja todas.
              if (cmd == 'x:all') {
                c.toggleAllPmi();
              } else {
                c.selectPmi(c.pmi[int.parse(cmd.substring(2))]);
              }
            } else if (cmd == 'i') {
              if (mounted) showInfoSheet(context, c, _selected);
            } else if (cmd == 'h') {
              if (mounted) {
                showHolesSheet(
                  context,
                  c,
                  onPick: c.pickOnly,
                );
              }
            } else if (cmd.startsWith('v:')) {
              final f = cmd.substring(2).split(',').map(double.parse).toList();
              _standardView(f[0], f[1]);
            }
          }
        });
      }
      if (_kAutoPanel) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _scaffold.currentState?.openEndDrawer(),
        );
      }
      if (_kShot.isNotEmpty && !_kHomeShot) _maybeShot();
    } catch (e) {
      if (seq != _loadSeq) return;
      final raw = '$e';
      final missing = e is PathNotFoundException ||
          !File(path).existsSync() || // lo que no se pudo copiar llega sin extensión y sin archivo
          raw.contains('No such file or directory') ||
          raw.contains('errno = 2');
      final msg = missing
          ? tr('No se encuentra el archivo. Puede que se haya movido o borrado.')
          : e is Error // fallo interno (no una excepción de formato): aviso traducido en vez del texto técnico
              ? tr('El archivo está dañado o no es del formato que indica su extensión.')
              : raw.replaceFirst(RegExp(r'^\w*Exception: '), '');
      // Si falla otra presentación, el plano que se estaba viendo sigue ahí.
      if (switching) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
        return;
      }
      // El documento anterior se cierra: así el aviso no queda sobre el título y las medidas de otro archivo.
      _closeDoc(keepPane: true);
      if (!mounted) return;
      setState(() {
        _error = '${path.split('/').last}\n$msg';
        _errorAddFor = e is MissingDataFile ? path : null;
        _errorPath = path;
        _errorPlate = gcodePlate;
      });
    } finally {
      if (mounted && seq == _loadSeq) setState(() => _loading = false);
    }
  }

  static String _fmtCount(int n, String Function(int) word) {
    final u = word(n);
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(2).ldec} ${tr('M')} $u';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1).ldec} ${tr('k')} $u';
    return '$n $u';
  }

  /// Medida para los chips: 3 cifras significativas y miles separados, igual en todos los formatos.
  static String _fmtSize(double v) {
    final a = v.abs();
    return Units.fmt(v, d: a >= 100 ? 0 : (a >= 10 ? 1 : (a >= 1 ? 2 : 3)));
  }

  void _autoSelect(Scene scene) {
    final q = _kAutoSelect.toLowerCase();
    void walk(SceneNode n) {
      if (n.name.toLowerCase().contains(q)) _selected.add(n);
      n.children.forEach(walk);
    }

    walk(scene.root);
    setState(() {});
  }

  Future<void> _maybeShot({int delay = 2500}) async {
    await Future<void>.delayed(Duration(milliseconds: delay));
    final b =
        _boundary.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (b == null) return;
    final img = await b.toImage(pixelRatio: 1);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    if (data != null) File(_kShot).writeAsBytesSync(data.buffer.asUint8List());
    exit(0);
  }

  void _setColorMode(ToolpathColorMode m) {
    final d = _doc;
    if (d is! ToolpathDocument) return;
    d.toolpath.recolor(m);
    setState(() => _repaint++);
    cam.touch();
  }

  void _setHidden(Set<int> hidden) {
    final d = _doc;
    if (d is! ToolpathDocument) return;
    setState(() {
      _hidden
        ..clear()
        ..addAll(hidden);
      d.toolpath.applyFilter(_hidden);
      _repaint++;
    });
    _fitPath(d);
  }

  // En vertical el bruto del CNC es más ancho que el recorrido y la barra quita sitio.
  void _fitPath(ToolpathDocument d) =>
      cam.fit(d.toolpath.fitBounds, pad: !d.toolpath.isFdm && cam.aspect < 1 ? 1.22 : 1);

  // ---- Gestos: 1 dedo gira (o desplaza en 2D), 2 dedos desplazan y hacen zoom.
  Offset _lastFocal = Offset.zero;
  double _lastScale = 1;
  void _onScaleEnd(ScaleEndDetails d) {
    if (_doc is DrawingDocument) {
      // Si queda casi recto (a menos de 6°), se endereza al múltiplo de 90° más cercano.
      const q = math.pi / 2;
      final k = (cam.yaw / q).round();
      if ((cam.yaw - k * q).abs() < 0.105) _aroundFingers(() => cam.setView(k * q, cam.pitch));
    }
    if (_interactingNow) {
      _interactingNow = false;
      cam.touch();
    }
    final c = _cad;
    if (c != null && c.options.interacting) {
      c.options.interacting = false;
      cam.touch();
    }
  }

  void _onScaleStart(ScaleStartDetails d) {
    _interactingNow = true;
    _viewMoved = true;
    _cad?.options.interacting = true;
    _lastRot = 0;
    _lastFocal = d.focalPoint;
    _lastScale = 1;
  }

  double _lastRot = 0;
  Offset _fingers = Offset.zero; // entre los dedos, en coordenadas de la vista

  /// En un plano, el zoom y el giro dejan quieto lo que hay entre los dedos.
  void _aroundFingers(VoidCallback change) {
    final d = _doc;
    if (d is DrawingDocument && d.isPlan) {
      cam.keepingStill(_fingers.dx, _fingers.dy, _viewport.width, _viewport.height, change);
    } else {
      change();
    }
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    final delta = d.focalPoint - _lastFocal;
    _lastFocal = d.focalPoint;
    if (d.pointerCount >= 2 || !cam.orbitEnabled) {
      cam.pan(delta.dx, delta.dy, _viewport.height);
      final f = d.scale / _lastScale;
      _lastScale = d.scale;
      if (d.pointerCount >= 2) {
        _fingers = d.localFocalPoint;
        // Giro con dos dedos: el dibujo gira como el papel bajo los dedos.
        final dr = _doc is DrawingDocument ? d.rotation - _lastRot : 0.0;
        _lastRot = d.rotation;
        _aroundFingers(() {
          if (dr != 0) cam.setView(cam.yaw + dr, cam.pitch);
          if (f != 1) cam.zoom(f);
        });
      }
    } else {
      cam.orbit(delta.dx, delta.dy);
    }
  }

  DateTime _activatedAt = DateTime(2000);

  @override
  void didUpdateWidget(ViewerPage old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _activatedAt = DateTime.now();
  }

  void _onTap(TapUpDetails d) {
    final doc = _doc;
    if (doc == null || _viewport.isEmpty) return;
    // En Multivista, el toque que activa el panel no debe además seleccionar una pieza.
    if (widget.embedded && DateTime.now().difference(_activatedAt).inMilliseconds < 700) return;
    switch (doc) {
      case ModelDocument m:
        if (_stl?.measuring == true) {
          final hit = pickHit(
            m.scene,
            cam,
            d.localPosition.dx,
            d.localPosition.dy,
            _viewport.width,
            _viewport.height,
          );
          if (hit != null) _stl!.addPoint(hit.world);
          return;
        }
        if (_mesh?.measuring == true) {
          final hit = pickHit(
            m.scene,
            cam,
            d.localPosition.dx,
            d.localPosition.dy,
            _viewport.width,
            _viewport.height,
          );
          if (hit != null) _mesh!.addPoint(hit.world);
          return;
        }
        if (_tmf?.measuring == true) {
          final hit = pickHit(
            m.scene,
            cam,
            d.localPosition.dx,
            d.localPosition.dy,
            _viewport.width,
            _viewport.height,
          );
          if (hit != null) _tmf!.addPoint(hit.world);
          return;
        }
        if (_cad?.measuring == true) {
          _cad!.tapMeasure(cam, d.localPosition, _viewport);
          return;
        }
        final hit = pickNode(
          m.scene,
          cam,
          d.localPosition.dx,
          d.localPosition.dy,
          _viewport.width,
          _viewport.height,
          explode: _cad?.options.explode ?? 0,
        );
        setState(() {
          _selected.clear();
          if (hit != null) _selected.add(hit);
        });
      case DrawingDocument m:
        if (_plan != null) {
          final q = _unproject(d.localPosition);
          _plan!.tap((q.x, q.y), _fingerRadius);
          _planTouched();
          _keepAboveCard(d.localPosition);
        } else if (_measuring) {
          _tapMeasure(d.localPosition, m);
        }
      case ToolpathDocument m:
        if (!m.toolpath.isFdm) _pickSegment(m.toolpath, d.localPosition);
      case PointCloudDocument():
        if (_cloud?.measuring == true) _cloud!.tap(cam, d.localPosition, _viewport);
    }
  }

  /// CNC: tocar el recorrido lleva la simulación a ese punto y muestra su línea de código.
  void _pickSegment(Toolpath t, Offset p) {
    final v = t.paths.vertices;
    final n = t.paths.segmentCount;
    if (n == 0) return;
    final w = _viewport.width, h = _viewport.height;
    final m = cam.projection(w / h) * cam.viewMatrix();
    final step = math.max(1, n ~/ 120000);
    var best = -1;
    var bestD = 28.0; // px
    Offset? proj(int o) {
      final c = m * vm.Vector4(v[o], v[o + 1], v[o + 2], 1);
      if (c.w <= 1e-6) return null;
      return Offset(
        (c.x / c.w * 0.5 + 0.5) * w,
        (1 - (c.y / c.w * 0.5 + 0.5)) * h,
      );
    }

    for (var i = 0; i < n; i += step) {
      final a = proj(i * 12), b = proj(i * 12 + 6);
      if (a == null || b == null) continue;
      final ab = b - a;
      final l2 = ab.dx * ab.dx + ab.dy * ab.dy;
      final u = l2 == 0
          ? 0.0
          : (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / l2).clamp(0.0, 1.0);
      final d = (p - (a + ab * u)).distance;
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    if (best < 0) return;
    _stopPlay();
    setState(() => _setCncProg((best + 1) / n));
  }

  /// Punto del plano Z=0 bajo un píxel.
  vm.Vector2 _unproject(Offset p) {
    final inv =
        (cam.projection(_viewport.width / _viewport.height) * cam.viewMatrix())
          ..invert();
    final nx = 2 * p.dx / _viewport.width - 1,
        ny = 1 - 2 * p.dy / _viewport.height;
    final a = vm.Vector4(nx, ny, 0, 1)..applyMatrix4(inv);
    final b = vm.Vector4(nx, ny, 1, 1)..applyMatrix4(inv);
    final o = vm.Vector3(a.x / a.w, a.y / a.w, a.z / a.w);
    final e = vm.Vector3(b.x / b.w, b.y / b.w, b.z / b.w);
    final dz = e.z - o.z;
    final t = dz.abs() < 1e-12 ? 0.0 : -o.z / dz;
    return vm.Vector2(o.x + (e.x - o.x) * t, o.y + (e.y - o.y) * t);
  }

  void _aim(Offset screen) {
    final q = _unproject(screen);
    _plan?.preview((q.x, q.y), _fingerRadius, screen);
  }

  void _tapMeasure(Offset screen, DrawingDocument doc) {
    final p = _unproject(screen);
    final shapes = _draw?.shapes ?? (_shapes ??= buildShapes(doc.lines));
    final pxToWorld =
        2 * cam.distance * math.tan(cam.fovY / 2) / _viewport.height;
    bool shown(Shape sh) =>
        doc.lines.groups.isEmpty ? true : doc.lines.groups[sh.group].visible;

    // 1) Punto notable cercano: extremos, esquinas, puntos medios, centros.
    final rs = 9 * pxToWorld;
    double best = rs * rs;
    vm.Vector2? snap;
    for (final sh in shapes) {
      if (!shown(sh) ||
          p.x < sh.minX - rs ||
          p.x > sh.maxX + rs ||
          p.y < sh.minY - rs ||
          p.y > sh.maxY + rs) {
        continue;
      }
      for (final (x, y) in sh.snapPoints()) {
        final d2 = (x - p.x) * (x - p.x) + (y - p.y) * (y - p.y);
        if (d2 < best) {
          best = d2;
          snap = vm.Vector2(x, y);
        }
      }
    }
    if (snap != null) {
      setState(() {
        _shape = null;
        if (_measure.length >= 2) _measure.clear();
        _measure.add(snap!);
      });
      _overlayTick.value++;
      return;
    }

    // 2) Figura bajo el dedo: por su contorno o, si no, la más pequeña que lo contiene.
    final rt = 18 * pxToWorld;
    Shape? hit;
    var hitD = rt;
    for (final sh in shapes) {
      if (!shown(sh) ||
          p.x < sh.minX - rt ||
          p.x > sh.maxX + rt ||
          p.y < sh.minY - rt ||
          p.y > sh.maxY + rt) {
        continue;
      }
      final d = sh.distanceTo(p.x, p.y);
      if (d < hitD) {
        hitD = d;
        hit = sh;
      }
    }
    if (hit == null) {
      var bestArea = double.infinity;
      for (final sh in shapes) {
        if (!shown(sh) || !sh.contains(p.x, p.y)) continue;
        final a = sh.area;
        if (a < bestArea) {
          bestArea = a;
          hit = sh;
        }
      }
    }
    setState(() {
      _measure.clear();
      _shape = hit;
    });
    _overlayTick.value++;
  }

  void _toggleFullScreen() {
    setState(() {
      _fullScreen = !_fullScreen;
      _repaint++;
    });
    _overlayTick.value++;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Solo en un plano cambia el encaje; el 3D se centra solo y conserva su vista.
      if (mounted && !_viewMoved && _plan != null) _focusSelection();
    });
  }

  void _focusSelection({bool all = false}) {
    _viewMoved = false;
    final doc = _doc;
    if (doc is ModelDocument) {
      final scene = doc.scene;
      final list = _selected.isEmpty || all
          ? scene.instances(onlyVisible: false, explode: _cad?.options.explode ?? 0)
          : scene.instancesOf(_selected);
      if (list.isEmpty) return;
      final stl = _stl;
      cam.fit(stl != null && stl.showBed ? stl.bedViewBounds : Scene.boundsOfInstances(list));
    } else if (doc is DrawingDocument) {
      doc.isPlan
          ? cam.fitPlane(doc.viewBounds, top: _coveredTop, margin: _fullScreen ? 1.15 : 1.4)
          : cam.fit(doc.viewBounds);
    } else if (doc is ToolpathDocument) {
      _fitPath(doc);
    } else if (doc is PointCloudDocument) {
      cam.fit(doc.cloud.bounds);
    }
  }

  /// Parte del alto del visor que queda bajo la cabecera.
  double get _coveredTop {
    final box = _headerKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || _viewport.height <= 0) return 0;
    return box.localToGlobal(Offset(0, box.size.height)).dy / _viewport.height;
  }

  /// Si la tarjeta de abajo tapa lo que se acaba de tocar, sube el plano hasta dejarlo a la vista.
  void _keepAboveCard(Offset at) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final box = _cardKey.currentContext?.findRenderObject() as RenderBox?;
      if (!mounted || box == null || !box.hasSize || box.size.height == 0) return;
      final top = box.localToGlobal(Offset.zero).dy;
      // La tarjeta va centrada y mide como mucho 620 de ancho.
      final off = (at.dx - box.localToGlobal(box.size.center(Offset.zero)).dx).abs();
      if (at.dy > top - 24 && off < math.min(box.size.width, 620) / 2 + 24) {
        cam.pan(0, top - 48 - at.dy, _viewport.height);
      }
    });
  }

  /// Atrás sale primero de la herramienta activa (medir) y solo después cierra el documento.
  /// Hay algo que Atrás deshace antes de salir (panel, medición, pantalla completa).
  bool get _busyForBack =>
      _panel != null ||
      _fullScreen ||
      _measuring ||
      _stl?.measuring == true ||
      _mesh?.measuring == true ||
      _tmf?.measuring == true ||
      _cad?.measuring == true ||
      _cloud?.measuring == true;

  bool _leaveTool() {
    if (_plan?.back() == true) return true;
    if (_measuring) {
      setState(() {
        _measuring = false;
        _measure.clear();
        _shape = null;
      });
      _overlayTick.value++;
      return true;
    }
    if (_stl?.measuring == true) {
      _stl!.toggleMeasure();
    } else if (_mesh?.measuring == true) {
      _mesh!.toggleMeasure();
    } else if (_tmf?.measuring == true) {
      _tmf!.toggleMeasure();
    } else if (_cad?.measuring == true) {
      _cad!.toggleMeasure();
    } else if (_cloud?.measuring == true) {
      _cloud!.toggleMeasure();
    } else {
      return false;
    }
    return true;
  }

  void _standardView(double yaw, double pitch) {
    cam.setView(yaw, pitch);
    _focusSelection();
  }

  // ------------------------------------------------------------------ interfaz

  /// Tamaño del espacio propio: en Multivista, el de la vista y no el de la pantalla.
  Size get _area => widget.embedded && _viewport.height > 0 ? _viewport : MediaQuery.sizeOf(context);

  /// En Multivista solo la vista activa enseña el panel de herramienta.
  Widget? get _panel => widget.active ? sidePanel.value : null;

  Orientation? _lastOrientation;

  @override
  Widget build(BuildContext context) {
    final doc = _doc;
    final welcome = doc == null && !_loading && _welcome != false;
    final showHome = doc == null && !_kHomeShotSkip && !welcome && !widget.embedded;
    if (doc == null) _tips = const [];
    // La barra se construye antes: de ella salen las pistas que se enseñan.
    final toolbar = doc != null && !_fullScreen && (!widget.embedded || widget.active) ? _toolbar(doc) : null;
    final tip = toolbar != null && _tipStep < _tips.length &&
            !_loading && _error == null && !_planSearching && _panel == null
        ? _tips[_tipStep]
        : null;
    final ori = MediaQuery.orientationOf(context);
    if (_lastOrientation != null && _lastOrientation != ori && doc != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Un plano se reencaja siempre; el resto, si la vista no se ha movido a mano.
        if (mounted && _doc == doc && (doc is DrawingDocument || widget.embedded || !_viewMoved)) _focusSelection(all: widget.embedded);
        // En un panel de Multivista el tamaño nuevo llega unos fotogramas después de girar.
        if (widget.embedded) {
          Future.delayed(const Duration(milliseconds: 450), () {
            if (mounted && _doc == doc && !_viewMoved) _focusSelection(all: true);
          });
        }
      });
    }
    _lastOrientation = ori;
    return PopScope(
      canPop: widget.embedded ? !(widget.active && _busyForBack) : (!_drawerOpen && doc == null && !_loading && !welcome),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || (widget.embedded && !widget.active)) return;
        if (welcome) {
          _endWelcome();
        } else if (_drawerOpen) {
          _scaffold.currentState?.closeEndDrawer();
        } else if (_panel != null) {
          sidePanel.value = null;
        } else if (_loading) {
          setState(() {
            _loadSeq++; // descarta el resultado de la carga en curso
            _loading = false;
          });
        } else if (_fullScreen) {
          _toggleFullScreen();
        } else if (!_leaveTool() && !widget.embedded) {
          _closeDoc();
        }
      },
      child: Scaffold(
      key: _scaffold,
      // El teclado de la búsqueda se pone encima: el plano no cambia de tamaño.
      resizeToAvoidBottomInset: !_planSearching,
      onEndDrawerChanged: (open) => setState(() => _drawerOpen = open),
      endDrawer: switch (doc) {
        ModelDocument d when _isAssembly(d) => Drawer(
          width: 370,
          child: ScenePanel(
            scene: d.scene,
            selected: _selected,
            onChanged: () => setState(() {}),
            onFocus: _focusSelection,
            unit: _cad?.unit ?? Units.defaultUnit,
            onCopyBom: _cad == null ? null : () => copyBom(context, _cad!),
          ),
        ),
        DrawingDocument d => Drawer(
          width: 330,
          child: d.isPlan
              ? PlanLayersPanel(
                  doc: d,
                  onChanged: () {
                    _plan?.layersChanged();
                    _onPlanLayers();
                  },
                )
              : LayersPanel(
                  lines: d.lines,
                  fills: d.fills,
                  onChanged: () => setState(() => _repaint++),
                ),
        ),
        ToolpathDocument d => Drawer(
          width: 370,
          child: d.toolpath.stats.cnc != null
              ? CncInfoPanel(
                  toolpath: d.toolpath,
                  sim: _sim ??= StockSim(d.toolpath),
                  onDiameter: (tool, dia) => setState(() {
                    _sim!.setDiameter(tool, dia);
                    _stockRewind = _stockScene != null; // se ve la anterior hasta acabar
                    if (_showStock) _refreshStock();
                  }),
                )
              : GcodeInfoPanel(
                  toolpath: d.toolpath,
                  hidden: _hidden,
                  onHidden: _setHidden,
                  onLayer: (l) {
                    _setRange(l, l);
                    Navigator.of(context).maybePop();
                  },
                ),
        ),
        ModelDocument() || PointCloudDocument() || null => null,
      },
      body: RepaintBoundary(
        key: _boundary,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (doc != null) _viewport3d(doc),
            if (welcome && _welcome == true)
              Welcome(
                onDone: _endWelcome,
                onOpen: () {
                  _endWelcome();
                  _pick();
                },
                onSample: () {
                  _endWelcome();
                  showSamplesSheet(context);
                },
              ),
            if (showHome)
              HomeView(
                key: const ValueKey('home'),
                playIntro: !_introPlayed && _kAutoOpen.isEmpty,
                onPick: _pick,
                onOpenPath: (p) {
                  _introPlayed = true;
                  _open(p);
                },
              ),
            // En pantalla completa la cabecera solo vuelve si es donde se lee la medida.
            if (doc != null && !_planSearching && (!_fullScreen || _headerNeeded))
              // La pista va debajo de la cabecera, tenga una o dos filas de datos.
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _header(doc),
                  if (tip != null)
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        // En horizontal el panel de G-code ocupa la izquierda.
                        doc is ToolpathDocument && ori == Orientation.landscape
                            ? _sidePanelWidth(_area.width) + 24
                            : 12,
                        8,
                        84,
                        0,
                      ),
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 380),
                          child: TipCard(tip: tip, step: _tipStep, total: _tips.length, onNext: _nextTip, onClose: _closeTips),
                        ),
                      ),
                    ),
                ],
              ),
            if (_planSearching && _plan != null)
              Positioned(
                left: 12,
                right: 84,
                top: MediaQuery.paddingOf(context).top + 8,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 620),
                    child: PlanSearchBar(key: ObjectKey(_plan), c: _plan!, onLayers: _onPlanLayers),
                  ),
                ),
              ),
            if (doc != null && _fullScreen)
              Positioned(
                right: 0,
                top: 0,
                child: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Glass(
                      radius: 18,
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: ToolButton(
                        icon: Icons.fullscreen_exit_rounded,
                        tooltip: tr('Salir de pantalla completa'),
                        onTap: _toggleFullScreen,
                      ),
                    ),
                  ),
                ),
              ),
            if (toolbar != null)
              Positioned(
                right: 12,
                // Con un panel abajo queda menos alto: la barra empieza bajo la cabecera.
                top: MediaQuery.paddingOf(context).top +
                    (_panel != null && ori == Orientation.portrait ? 108 : 8),
                bottom:
                    8 +
                    (_panel != null && ori == Orientation.portrait
                        ? _area.height * 0.4
                        : _animated && ori == Orientation.portrait
                        ? MediaQuery.paddingOf(context).bottom + 130
                        : doc is ToolpathDocument && ori == Orientation.portrait
                        ? math.min(250.0, _area.height * 0.3)
                        : (_tmf != null ? (_tmf!.multiPlate ? 140 : 70) : 0)),
                child: Center(child: _HintScroll(child: toolbar)),
              ),
            if (_draw != null)
              ListenableBuilder(
                listenable: _draw!,
                builder: (_, _) => _problemBar(_draw!),
              ),
            if (_plan != null)
              Positioned(
                left: 12,
                right: ori == Orientation.landscape ? (widget.embedded ? 100 : 84) : 12,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: PlanCard(key: _cardKey, c: _plan!, onLayers: _onPlanLayers),
                  ),
                ),
              ),
            if (_cloud != null)
              ListenableBuilder(
                listenable: _cloud!,
                builder: (_, _) => _cloudBar(_cloud!),
              ),
            if (_animated)
              Positioned(
                left: 12,
                right: ori == Orientation.landscape ? (widget.embedded ? 100 : 84) : 12,
                bottom: 0,
                child: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: AnimationBar(_mesh!.player!),
                  ),
                ),
              ),
            if (_tmf != null && _tmf!.multiPlate)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: ListenableBuilder(
                      listenable: _tmf!,
                      builder: (_, _) => TmfPlateStrip(
                        _tmf!,
                        onSelected: (_) => cam.fit(_tmf!.viewBounds()),
                      ),
                    ),
                  ),
                ),
              ),
            // En horizontal el panel va a un lado, para no tapar el recorrido.
            if (doc is ToolpathDocument && !_fullScreen && _panel == null && (!widget.embedded || widget.active))
              Positioned(
                left: 12,
                right: ori == Orientation.landscape && !widget.embedded ? null : (widget.embedded ? 64 : 12),
                width: ori == Orientation.landscape && !widget.embedded ? _sidePanelWidth(_area.width) : null,
                top: ori == Orientation.landscape && !widget.embedded ? MediaQuery.paddingOf(context).top + 108 : null,
                bottom: 0,
                child: SafeArea(
                  right: ori != Orientation.landscape,
                  child: Padding(
                    // En Multivista el nombre del archivo va debajo del reproductor.
                    padding: EdgeInsets.only(bottom: widget.embedded ? 30 : 8),
                    child: _sideScroll(ori == Orientation.landscape, !doc.toolpath.isFdm
                        ? CncCard(
                            toolpath: doc.toolpath,
                            progress: _cncProg,
                            playing: _playing,
                            onProgress: (v) {
                              _stopPlay();
                              setState(() => _setCncProg(v));
                            },
                            onPlay: _togglePlay,
                            onMode: _setColorMode,
                            stock: _showStock,
                            compact: widget.embedded,
                            busy: _stockBusy,
                            onStock: _toggleStock,
                          )
                        : GcodeCard(
                            toolpath: doc.toolpath,
                            lo: _layerLo.clamp(0, doc.toolpath.layerCount - 1),
                            hi: _layerHi.clamp(0, doc.toolpath.layerCount - 1),
                            frac: _layerFrac,
                            playing: _playing,
                            hidden: _hidden,
                            onRange: _setRange,
                            onPlay: _togglePlay,
                            onMode: _setColorMode,
                            onHidden: _setHidden,
                            compact: widget.embedded,
                          )),
                  ),
                ),
              ),
            if (_cad != null && _panel == null)
              Positioned(
                left: 16,
                bottom: (_cad!.measuring || _cad!.selectedPmi != null)
                    ? 190
                    : 28,
                child: SafeArea(
                  child: Transform.scale(
                    scale: widget.embedded ? 0.7 : 1,
                    alignment: Alignment.bottomLeft,
                    child: ViewCube(
                      cam: cam,
                      onView: (yaw, pitch) => _standardView(yaw, pitch),
                    ),
                  ),
                ),
              ),
            if (_cad?.selectedPmi != null && _cad?.measuring != true)
              Positioned(
                left: 12,
                right: MediaQuery.orientationOf(context) == Orientation.landscape ? (widget.embedded ? 100 : 84) : 12,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: CadPmiCard(_cad!),
                  ),
                ),
              ),
            if (_cad?.measuring == true)
              Positioned(
                left: 12,
                right: MediaQuery.orientationOf(context) == Orientation.landscape ? (widget.embedded ? 100 : 84) : 12,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: CadMeasureCard(_cad!),
                  ),
                ),
              ),
            if (_panel case final panel?) _sidePanelCard(panel, ori == Orientation.landscape),
            if (_error != null) _errorCard(),
            if (_loading)
              ColoredBox(
                color: const Color(0xCC050B0D),
                child: Center(
                  child: _LoadingCard(note: _loadingNote, name: _loadingName),
                ),
              ),
          ],
        ),
      ),
    ));
  }

  bool get _kHomeShotSkip => false;

  bool get _animated => _mesh?.player?.rig.animations.isNotEmpty ?? false;

  static double _sidePanelWidth(double screen) => math.min(340, screen * 0.45);

  /// Hoja que se usa mirando el modelo: abajo en vertical, a la izquierda en horizontal.
  Widget _sidePanelCard(Widget child, bool landscape) {
    final size = _area;
    return Positioned(
      left: 12,
      right: landscape ? null : 12,
      width: landscape ? _sidePanelWidth(size.width) : null,
      top: landscape ? MediaQuery.paddingOf(context).top + 8 : null,
      bottom: 0,
      child: SafeArea(
        right: !landscape,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Align(
            alignment: Alignment.bottomCenter,
            heightFactor: landscape ? null : 1,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 640, maxHeight: landscape ? double.infinity : size.height * 0.4),
              child: Glass(
                radius: 26,
                color: const Color(0xFF101B1F),
                padding: const EdgeInsets.fromLTRB(20, 6, 8, 12),
                child: Material(
                  type: MaterialType.transparency,
                  child: Stack(
                    children: [
                      SingleChildScrollView(
                        primary: false,
                        padding: const EdgeInsets.only(top: 8, right: 12),
                        child: SizedBox(width: double.infinity, child: child),
                      ),
                      Positioned(
                        top: 0,
                        right: 0,
                        child: IconButton(
                          icon: const Icon(Icons.close_rounded),
                          tooltip: tr('Cerrar'),
                          // Con fondo: al desplazar, el texto pasa por debajo.
                          style: IconButton.styleFrom(backgroundColor: const Color(0xFF101B1F)),
                          onPressed: () => sidePanel.value = null,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// En el panel lateral, si la tarjeta no cabe entera bajo la cabecera, se desplaza.
  Widget _sideScroll(bool side, Widget card) => side
      ? Align(alignment: Alignment.bottomLeft, child: SingleChildScrollView(child: card))
      : card;

  Widget _viewport3d(Document doc) {
    return LayoutBuilder(
      builder: (context, c) {
        _viewport = Size(c.maxWidth, c.maxHeight);
        // La barra de herramientas ocupa unos 72 px a la derecha: el modelo se centra en el resto.
        // Con el panel de reproducción a un lado, se centra en lo que queda a su derecha.
        final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
        final panel = _panel != null;
        final side = landscape && !widget.embedded && (panel || _doc is ToolpathDocument);
        cam.ndcShiftY = panel && !landscape ? 0.25 : 0;
        cam.ndcShiftX = _fullScreen || c.maxWidth <= 0
            ? 0
            : side
            ? (_sidePanelWidth(c.maxWidth) + 12 - 72) / c.maxWidth
            : _doc is ModelDocument || _doc is DrawingDocument || _doc is PointCloudDocument || _doc is ToolpathDocument
            ? -(36 / c.maxWidth) * 2
            : 0;
        cam.aspect = c.maxWidth / c.maxHeight;
        if (_needsFit && c.maxHeight > 0 && c.maxWidth > 0) {
          _needsFit = false;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _focusSelection();
          });
        }
        return Listener(
          onPointerSignal: (e) {
            if (e is PointerScrollEvent) {
              _viewMoved = true;
              cam.zoom(e.scrollDelta.dy > 0 ? 0.9 : 1.1);
            }
          },
          // Para TalkBack es una imagen con nombre, no un botón mudo a pantalla completa.
          child: Semantics(
            image: true,
            label: tr(doc is DrawingDocument ? 'Dibujo' : 'Modelo'),
            child: GestureDetector(
            excludeFromSemantics: true,
            onScaleStart: _onScaleStart,
            onScaleEnd: _onScaleEnd,
            onScaleUpdate: _onScaleUpdate,
            onTapUp: _onTap,
            // Midiendo un plano, dejar el dedo quieto saca la lupa para apuntar.
            onLongPressStart: _planMeasuring ? (d) => _aim(d.localPosition) : null,
            onLongPressMoveUpdate: _planMeasuring ? (d) => _aim(d.localPosition) : null,
            onLongPressEnd: _planMeasuring
                ? (_) {
                    _plan?.release(_fingerRadius);
                    if (_plan != null) _planTouched();
                  }
                : null,
            child: Stack(
              fit: StackFit.expand,
              children: [
                CustomPaint(
                  painter: _ViewPainter(
                    _renderer,
                    doc,
                    cam,
                    _mode,
                    _selected,
                    _progress,
                    _showTravels,
                    _repaint,
                    _cad?.options ?? _stl?.options ?? _tmf?.options ?? _mesh?.options,
                    _layerLo,
                    _stockScene,
                    _renderer2,
                    _stl?.thicknessView == true && _stl?.thicknessScene != null
                        ? _stl?.thicknessScene
                        : (_stl?.overhangView == true
                              ? _stl?.overhangScene
                              : (_stl?.fileColor == true ? _stl?.colorScene : null)),
                    _stl?.lodScene ?? _tmf?.lodScene ?? _mesh?.lodScene,
                  ),
                  size: Size.infinite,
                ),
                if (_cad != null)
                  CustomPaint(
                    painter: CadOverlayPainter(cam, _cad!, _overlayTick),
                    size: Size.infinite,
                  ),
                if (_cloud != null)
                  CustomPaint(
                    painter: CloudOverlayPainter(cam, _cloud!, _overlayTick),
                    size: Size.infinite,
                  ),
                if (doc is DrawingDocument)
                  CustomPaint(
                    painter: _DrawingOverlay(
                      cam,
                      doc,
                      _measure,
                      _shape,
                      _draw,
                      _overlayTick,
                    ),
                    size: Size.infinite,
                  ),
                if (_plan != null) ...[
                  CustomPaint(painter: PlanOverlay(cam, _plan!, _overlayTick), size: Size.infinite),
                  PlanLoupe(cam: cam, c: _plan!),
                ],
              ],
            ),
          ),
          ),
        );
      },
    );
  }

  /// En pantalla completa la cabecera vuelve mientras enseña algo: una medida o la pieza tocada.
  bool get _headerNeeded =>
      _selected.isNotEmpty || _measuring || _measure.isNotEmpty || _stl?.measuring == true || _mesh?.measuring == true || _tmf?.measuring == true;

  /// En un dibujo se elige qué compartir; en lo demás va el archivo tal cual.
  Future<void> _share() async {
    final doc = _doc;
    try {
      final files = originalFiles(_openedPath!);
      if (doc is! DrawingDocument) {
        if (File(files.first).existsSync()) return await shareFiles(files);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(originalGone())));
        return;
      }
      ExportMark? measure;
      if (_plan == null && _measure.length == 2) {
        final a = (_measure[0].x, _measure[0].y), b = (_measure[1].x, _measure[1].y);
        measure = ExportMark(
          paths: [
            [a, b],
          ],
          dots: [a, b],
          label: (((a.$1 + b.$1) / 2, (a.$2 + b.$2) / 2), _draw!.len((_measure[1] - _measure[0]).length), 26),
        );
      }
      await showDrawingShareSheet(
        context,
        doc,
        cam,
        _boundary.currentContext?.size ?? MediaQuery.sizeOf(context),
        files,
        plan: _plan,
        draw: _draw,
        measure: measure,
      );
    } catch (e) {
      if (kDebugMode) debugPrint('Compartir: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('No se ha podido preparar el archivo.'))));
      }
    }
  }

  Widget _header(Document doc) {
    return SafeArea(
      bottom: false,
      child: Padding(
        // En pantalla completa deja libre la esquina del botón de salir.
        padding: EdgeInsets.fromLTRB(12, 8, _fullScreen ? 76 : 12, 0),
        child: Align(
          alignment: Alignment.topLeft,
          child: Glass(
            key: _headerKey,
            radius: 24,
            padding: const EdgeInsets.fromLTRB(6, 6, 14, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!widget.embedded) Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ToolButton(
                      icon: Icons.arrow_back_ios_new_rounded,
                      tooltip: tr('Cerrar'),
                      onTap: _closeDoc,
                    ),
                    const SizedBox(width: 4),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.of(context).size.width - 240,
                      ),
                      child: Text(
                        _openedPath != null ? _openedPath!.split('/').last : doc.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (!_fullScreen) ...[
                      const SizedBox(width: 4),
                      if (Platform.isAndroid && _openedPath != null)
                        ToolButton(
                          icon: Icons.ios_share_rounded,
                          tooltip: tr('Compartir'),
                          onTap: _share,
                        ),
                      if (_openedPath != null)
                        if (!widget.embedded) ToolButton(
                          icon: Icons.view_agenda_outlined,
                          tooltip: tr('Con otro archivo'),
                          onTap: () => openWithOther(context, _openedPath!),
                        ),
                      ToolButton(
                        icon: Icons.fullscreen_rounded,
                        tooltip: tr('Pantalla completa'),
                        onTap: _toggleFullScreen,
                      ),
                    ],
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 8, right: 4),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: (widget.embedded ? _area.width - 20 : MediaQuery.of(context).size.width) - 70,
                    ),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: (_stl != null
                          ? _stlChips(_stl!)
                          : (_tmf != null
                                ? tmfChips(_tmf!)
                                : (_mesh != null
                                      ? meshChips(_mesh!, _mesh!.scene.bounds())
                                      : (_draw == null
                                            ? _chips
                                            : (_draw!.doc.isPlan
                                                  ? _planChips(_draw!)
                                                  : [..._sizeChips(_draw!), ..._chips]))))).take(widget.embedded ? 2 : 99).toList(),
                    ),
                  ),
                ),
                if (_selected.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(left: 8, top: 8, right: widget.embedded ? 64 : 8),
                    child: Text(
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      tr('Seleccionado: {x}', {
                        'x': _selected.length == 1 && _tmf?.describe(_selected.first) != null
                            ? _tmf!.describe(_selected.first)!
                            : _selected.map((n) => n.name).join(', '),
                      }),
                      style: const TextStyle(
                        color: DT.orangeSoft,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                if (_stl?.measureText != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, top: 8),
                    child: Text(
                      _stl!.measureText!,
                      style: const TextStyle(
                        color: DT.mint,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                if (_stl?.measuring == true && _stl!.points.length < 2)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, top: 8),
                    child: Text(
                      _stl!.points.isEmpty
                          ? tr('Toca un punto de la pieza')
                          : tr('Toca el segundo punto'),
                      style: const TextStyle(color: DT.mint, fontSize: 13),
                    ),
                  ),
                if (_mesh?.measureText != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, top: 8),
                    child: Text(
                      _mesh!.measureText!,
                      style: const TextStyle(
                        color: DT.mint,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                if (_mesh?.measuring == true && _mesh!.points.length < 2)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, top: 8),
                    child: Text(
                      _mesh!.points.isEmpty
                          ? tr('Toca un punto de la pieza')
                          : tr('Toca el segundo punto'),
                      style: const TextStyle(color: DT.mint, fontSize: 13),
                    ),
                  ),
                if (_tmf?.measureText != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, top: 8),
                    child: Text(
                      _tmf!.measureText!,
                      style: const TextStyle(
                        color: DT.mint,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                if (_measuring && _measure.length < 2)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, top: 8),
                    child: Text(
                      _measure.isEmpty ? tr('Toca un punto de la pieza') : tr('Toca el segundo punto'),
                      style: const TextStyle(color: DT.mint, fontSize: 13),
                    ),
                  ),
                if (_tmf?.measuring == true && _tmf!.points.length < 2)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, top: 8),
                    child: Text(
                      _tmf!.points.isEmpty
                          ? tr('Toca un punto de la pieza')
                          : tr('Toca el segundo punto'),
                      style: const TextStyle(color: DT.mint, fontSize: 13),
                    ),
                  ),
                if (_measure.length == 2)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, top: 8),
                    child: _measureLabel(),
                  ),
                if (_measure.length == 1)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, top: 8),
                    child: Text(
                      tr('Punto  ·  X {x}  ·  Y {y}  ·  toca otro para medir la distancia', {
                        'x': _coord(_measure[0].x + _drawOrigin.$1),
                        'y': _coord(_measure[0].y + _drawOrigin.$2),
                      }),
                      style: const TextStyle(
                        color: DT.mint,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                if (_shape != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, top: 8),
                    child: _shapeLabel(_shape!),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Encuadra un agujero de la malla y lo marca.
  void _focusHole(MeshHole h) {
    _stl?.showHole(h);
    final r = math.max(h.size / 2, 1e-6) * 1.8;
    cam.fit(
      Bounds(
        [h.center[0] - r, h.center[1] - r, h.center[2] - r],
        [h.center[0] + r, h.center[1] + r, h.center[2] + r],
      ),
    );
  }

  /// Cabecera del STL: estado de la malla, medidas con unidad y masa estimada.
  List<Widget> _stlChips(StlController c) {
    final r = c.report;
    final s = c.sizeMm;
    final chips = <Widget>[];
    if (r == null) {
      chips.add(
        InfoChip(
          Icons.hourglass_top_rounded,
          c.checking ? tr('Revisando la malla…') : tr('Sin revisar'),
        ),
      );
    } else {
      final bad = r.problemCount;
      chips.add(
        InfoChip(
          bad == 0
              ? Icons.check_circle_outline_rounded
              : Icons.warning_amber_rounded,
          bad == 0
              ? tr('Estanca')
              : (bad == 1 ? tr('1 problema') : tr('{n} problemas', {'n': bad})),
          color: bad == 0 ? DT.mint : DT.orangeSoft,
          onTap: bad == 0 ? null : () => showMeshReviewSheet(context, c, onHole: _focusHole),
        ),
      );
    }
    if ((c.meta?.truncated ?? 0) > 0) {
      chips.add(
        InfoChip(
          Icons.warning_amber_rounded,
          tr('Archivo incompleto: faltan {n} triángulos', {'n': Units.fmt(c.meta!.truncated.toDouble(), d: 0)}),
          color: DT.orangeSoft,
        ),
      );
    }
    chips.add(InfoChip(Icons.straighten, Units.dims(s)));
    if ((c.meta?.skipped ?? 0) > 0) {
      chips.add(
        InfoChip(
          Icons.filter_alt_off_outlined,
          tr('Archivo STL: {n} triángulos descartados (coordenadas fuera de rango)', {'n': Units.fmt(c.meta!.skipped.toDouble(), d: 0)}),
          color: DT.orangeSoft,
        ),
      );
    }
    if (c.unitHint != null) {
      chips.add(
        InfoChip(
          Icons.help_outline_rounded,
          tr('Unidad dudosa'),
          color: DT.orangeSoft,
          onTap: () => showPrintSheet(context, c),
        ),
      );
    }
    if (c.colorScene != null) {
      chips.add(InfoChip(Icons.palette_outlined, tr('con color')));
    }
    if (r != null) {
      final about = r.problemCount > 0 ? '≈ ' : '';
      chips.add(
        InfoChip(
          Icons.scale_outlined,
          tr('hasta {m} macizo · {v}', {
            'm': '$about${Units.mass(c.solidGrams)} ${kPrintMaterials[c.material].$1}',
            'v': '$about${Units.volume(c.volumeCm3 * 1000)}',
          }),
        ),
      );
    } else {
      chips.add(
        InfoChip(
          Icons.change_history,
          _fmtCount(c.mesh.triangleCount, trianglesWord),
        ),
      );
    }
    return chips;
  }

  /// Marca un aviso de la revisión y encuadra la vista sobre él.
  void _showProblem(DrawingController dc, DrawingProblem p) {
    dc.show(p);
    if (p.poly.isNotEmpty) {
      var mnx = double.infinity, mny = double.infinity;
      var mxx = -double.infinity, mxy = -double.infinity;
      for (var i = 0; i + 1 < p.poly.length; i += 2) {
        mnx = math.min(mnx, p.poly[i]);
        mxx = math.max(mxx, p.poly[i]);
        mny = math.min(mny, p.poly[i + 1]);
        mxy = math.max(mxy, p.poly[i + 1]);
      }
      cam.fit(Bounds([mnx, mny, 0], [mxx, mxy, 0]));
    }
  }

  /// Barra para recorrer los avisos de la revisión uno a uno.
  /// Barra inferior de la nube: ayuda al medir y resultado entre dos puntos.
  Widget _cloudBar(CloudController cc) {
    if (!cc.measuring) return const SizedBox.shrink();
    final r = cc.result;
    return Positioned(
      left: 12,
      right: 12,
      bottom: 0,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Glass(
                radius: 22,
                padding: const EdgeInsets.fromLTRB(16, 10, 6, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: r.isEmpty
                          ? Text(
                              cc.picks.isEmpty
                                  ? tr('Toca un punto de la nube')
                                  : tr('Toca el segundo punto'),
                              style: const TextStyle(color: DT.muted),
                            )
                          : Wrap(
                              spacing: 18,
                              runSpacing: 4,
                              children: [
                                for (final e in r)
                                  Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(e.$1, style: const TextStyle(color: DT.muted, fontSize: 11.5)),
                                      Text(e.$2, style: const TextStyle(fontWeight: FontWeight.w700)),
                                    ],
                                  ),
                              ],
                            ),
                    ),
                    if (cc.picks.isNotEmpty)
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 20),
                        tooltip: tr('Borrar medida'),
                        onPressed: cc.clearPicks,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _problemBar(DrawingController dc) {
    final cur = dc.highlight;
    // Los avisos de corte recorren todo el dibujo: solo se calculan si hay uno señalado.
    if (cur == null) return const SizedBox.shrink();
    final list = dc.problems;
    final idx = list.indexOf(cur);
    if (idx < 0) return const SizedBox.shrink();
    void go(int d) => _showProblem(dc, list[(idx + d) % list.length]);
    return Positioned(
      left: 12,
      right: 12,
      bottom: 0,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Glass(
                radius: 22,
                padding: const EdgeInsets.fromLTRB(16, 8, 6, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr('Aviso {i} de {n}', {'i': idx + 1, 'n': list.length}),
                            style: const TextStyle(
                              color: DT.orangeSoft,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            dc.problemText(cur),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13.5),
                          ),
                        ],
                      ),
                    ),
                    if (list.length > 1) ...[
                      IconButton(
                        tooltip: tr('Aviso anterior'),
                        icon: const Icon(Icons.chevron_left_rounded),
                        onPressed: () => go(-1 + list.length),
                      ),
                      IconButton(
                        tooltip: tr('Aviso siguiente'),
                        icon: const Icon(Icons.chevron_right_rounded),
                        onPressed: () => go(1),
                      ),
                    ],
                    IconButton(
                      tooltip: tr('Cerrar'),
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => dc.show(null),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Lo que hay que sumar a un punto del dibujo para dar la coordenada del archivo.
  (double, double) get _drawOrigin => switch (_doc) {
    DrawingDocument d => d.lines.origin,
    _ => (0, 0),
  };

  /// Coordenada del archivo en la unidad que se muestra.
  String _coord(double v) => _draw?.len(v) ?? v.toStringAsFixed(2).ldec;

  Widget _shapeLabel(Shape sh) {
    String f(double v) => _draw?.len(v) ?? v.toStringAsFixed(2);
    String ar(double v) => _draw?.area(v) ?? v.toStringAsFixed(1);
    final w = sh.maxX - sh.minX, h = sh.maxY - sh.minY;
    final text = switch (sh.kind) {
      ShapeKind.circle =>
        tr('Círculo  ·  Ø {d}  ·  R {r}  ·  centro X {x}  Y {y}', {
          'd': f(sh.radius * 2),
          'r': f(sh.radius),
          'x': _coord(sh.cx + _drawOrigin.$1),
          'y': _coord(sh.cy + _drawOrigin.$2),
        }),
      ShapeKind.arc =>
        tr('Arco  ·  R {r}  ·  {a}°  ·  longitud {l}', {
          'r': f(sh.radius),
          'a': (sh.sweep * 180 / math.pi).toStringAsFixed(1).ldec,
          'l': f(sh.length),
        }),
      ShapeKind.line =>
        tr('Línea  ·  longitud {l}  ·  ΔX {dx}  ·  ΔY {dy}  ·  {a}°', {
          'l': f(sh.length),
          'dx': f(w),
          'dy': f(h),
          'a': (math.atan2(sh.pts[3] - sh.pts[1], sh.pts[2] - sh.pts[0]) * 180 / math.pi).toStringAsFixed(1).ldec,
        }),
      ShapeKind.rectangle =>
        tr('Rectángulo  ·  {w} × {h}  ·  área {a}', {'w': f(w), 'h': f(h), 'a': ar(sh.area)}),
      ShapeKind.polygon =>
        tr('Contorno cerrado  ·  {w} × {h}  ·  perímetro {p}  ·  área {a}', {
          'w': f(w),
          'h': f(h),
          'p': f(sh.length),
          'a': ar(sh.area),
        }),
      ShapeKind.polyline =>
        sh.pointCount == 2
            ? tr('Polilínea  ·  longitud {l}  ·  1 tramo', {'l': f(sh.length)})
            : tr('Polilínea  ·  longitud {l}  ·  {n} tramos', {'l': f(sh.length), 'n': sh.pointCount - 1}),
    };
    return Text(
      text,
      style: const TextStyle(
        color: DT.orangeSoft,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  Widget _measureLabel() {
    String f(double v) => _draw?.len(v) ?? v.toStringAsFixed(2);
    final a = _measure[0], b = _measure[1];
    final dx = (b.x - a.x).abs(), dy = (b.y - a.y).abs();
    final dist = math.sqrt(dx * dx + dy * dy);
    final ang = math.atan2(b.y - a.y, b.x - a.x) * 180 / math.pi;
    return Text(
      tr('Distancia {d}  ·  ΔX {dx}  ·  ΔY {dy}  ·  {a}°', {
        'd': f(dist),
        'dx': f(dx),
        'dy': f(dy),
        'a': ang.toStringAsFixed(1).ldec,
      }),
      style: const TextStyle(
        color: DT.mint,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  Widget _errorCard() {
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Glass(
            radius: 22,
            color: const Color(0xE61A1410),
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Icon(
                    Icons.info_outline_rounded,
                    color: DT.orangeSoft,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    _error!,
                    style: const TextStyle(fontSize: 14, height: 1.35),
                  ),
                ),
                if (_errorAddFor != null)
                  TextButton(
                    onPressed: () async {
                      final p = _errorAddFor!;
                      if (await pickMissingFiles(p)) await _open(p);
                    },
                    child: Text(tr('Añadir los archivos que faltan')),
                  ),
                IconButton(
                  tooltip: tr('Cerrar'),
                  onPressed: () {
                    // En Multivista un panel sin archivo no sirve: se quita.
                    if (widget.embedded && _doc == null) {
                      widget.onClose?.call();
                    } else {
                      setState(() => _error = null);
                    }
                  },
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Solo los conjuntos (más de una pieza o instancia) tienen árbol y buscador.
  bool _isAssembly(ModelDocument d) =>
      d.scene.instances(onlyVisible: false).length > 1;

  Widget _toolbar(Document doc) {
    final items = <Widget>[];
    switch (doc) {
      case ModelDocument d when _cad != null:
        final c = _cad!;
        final asm = _isAssembly(d);
        items
          ..add(
            ToolButton(
              icon: Icons.center_focus_strong_outlined,
              tooltip: tr('Centrar'),
              onTap: _focusSelection,
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.view_in_ar_outlined,
              tooltip: tr('Vistas'),
              onTap: () => showViewsSheet(
                context,
                ortho: cam.ortho,
                onView: (yaw, pitch) => _standardView(yaw, pitch),
                onToggleOrtho: () {
                  cam.ortho = !cam.ortho;
                  _focusSelection();
                },
              ),
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.border_outer_rounded,
              tooltip: tr('Aristas'),
              active: c.options.edges,
              onTap: c.toggleEdges,
            ),
          )
          ..add(const _ToolDivider())
          ..add(
            ToolButton(
              icon: Icons.straighten_rounded,
              tooltip: tr('Medir'),
              active: c.measuring,
              onTap: c.toggleMeasure,
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.radio_button_unchecked_rounded,
              tooltip: tr('Agujeros'),
              onTap: () => showHolesSheet(
                context,
                c,
                onPick: c.pickOnly,
              ),
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.content_cut_rounded,
              tooltip: tr('Sección'),
              active: c.sectionAxis >= 0,
              onTap: () => showSectionSheet(context, c),
            ),
          );
        if (c.pmi.isNotEmpty) {
          items.add(
            ToolButton(
              icon: Icons.rule_rounded,
              tooltip: tr('Cotas y tolerancias'),
              active: c.showAllPmi || c.selectedPmi != null,
              onTap: () => showPmiSheet(context, c),
            ),
          );
        }
        if (asm) {
          items
            ..add(
              ToolButton(
                icon: Icons.open_in_full_rounded,
                tooltip: tr('Explosionar'),
                active: c.options.explode > 0,
                onTap: () => showExplodeSheet(context, c),
              ),
            )
            ..add(
              ToolButton(
                icon: Icons.blur_on_rounded,
                tooltip: tr('Atenuar el resto'),
                active: c.options.ghostOthers,
                onTap: c.toggleGhost,
              ),
            );
        }
        items
          ..add(const _ToolDivider())
          ..add(
            ToolButton(
              icon: Icons.info_outline_rounded,
              tooltip: tr('Información'),
              onTap: () => showInfoSheet(context, c, _selected),
            ),
          );
        if (asm) {
          items.add(
            ToolButton(
              icon: Icons.account_tree_outlined,
              tooltip: tr('Árbol de piezas'),
              onTap: () => _scaffold.currentState?.openEndDrawer(),
            ),
          );
        }
      case ModelDocument d:
        if (_isAssembly(d)) {
          items.add(
            ToolButton(
              icon: Icons.account_tree_outlined,
              tooltip: tr('Árbol de piezas'),
              onTap: () => _scaffold.currentState?.openEndDrawer(),
            ),
          );
        }
        final mf = _mesh;
        if (mf != null) {
          if (items.isNotEmpty) items.add(const _ToolDivider());
          items
            ..add(
              ToolButton(
                icon: Icons.info_outline_rounded,
                tooltip: tr('Qué trae el archivo'),
                active: mf.info.missing.isNotEmpty,
                onTap: () => showMeshInfoSheet(
                  context,
                  mf,
                  onAddFiles: () async {
                    if (await pickMissingFiles(mf.path)) await _open(mf.path);
                  },
                ),
              ),
            )
            ..add(
              ToolButton(
                icon: Icons.view_list_rounded,
                tooltip: tr('Piezas y eje vertical'),
                active: mf.hidden.isNotEmpty,
                onTap: () => showMeshPartsSheet(
                  context,
                  mf,
                  onFocus: (b) => cam.fit(b),
                ),
              ),
            );
          if (mf.info.variants.isNotEmpty) {
            items.add(
              ToolButton(
                icon: Icons.style_outlined,
                tooltip: tr('Variantes de material'),
                active: mf.variant >= 0,
                onTap: () => showMeshVariantsSheet(context, mf),
              ),
            );
          }
          if (mf.info.views.isNotEmpty) {
            items.add(
              ToolButton(
                icon: Icons.videocam_outlined,
                tooltip: tr('Vistas del archivo'),
                onTap: () => showMeshViewsSheet(context, mf, cam),
              ),
            );
          }
          if (mf.hasAppearance) {
            items.add(
              ToolButton(
                icon: mf.textures
                    ? Icons.image_outlined
                    : Icons.hide_image_outlined,
                tooltip: mf.textures
                    ? tr('Ver solo la forma')
                    : tr('Ver texturas y colores'),
                active: !mf.textures,
                onTap: mf.toggleTextures,
              ),
            );
          }
          items
            ..add(
              ToolButton(
                icon: Icons.straighten_rounded,
                tooltip: tr('Medir entre dos puntos'),
                active: mf.measuring,
                onTap: mf.toggleMeasure,
              ),
            )
            ..add(
              ToolButton(
                icon: Icons.content_cut_rounded,
                tooltip: tr('Sección'),
                active: mf.sectionAxis >= 0,
                onTap: () => showMeshFileSectionSheet(context, mf),
              ),
            )
            ..add(
              ToolButton(
                icon: Icons.swap_vert_rounded,
                tooltip: tr('Cambiar el eje vertical ({x})', {'x': mf.up.toUpperCase()}),
                onTap: () {
                  mf.cycleUp();
                  cam.fit(mf.scene.bounds());
                },
              ),
            );
        }
        final tmf = _tmf;
        if (tmf != null) {
          if (items.isNotEmpty) items.add(const _ToolDivider());
          items
            ..add(
              ToolButton(
                icon: Icons.view_in_ar_outlined,
                tooltip: tr('Piezas del proyecto'),
                active: tmf.isolated != null || tmf.hiddenObjects.isNotEmpty,
                onTap: () => showTmfPartsSheet(
                  context,
                  tmf,
                  onFocus: (b) => cam.fit(b),
                ),
              ),
            )
            ..add(
              ToolButton(
                icon: Icons.palette_outlined,
                tooltip: tr('Filamentos y laminado'),
                active: tmf.hiddenSlots.isNotEmpty,
                onTap: () => showTmfFilamentsSheet(
                  context,
                  tmf,
                  onToolpath: (n) => _open(tmf.path, gcodePlate: n),
                ),
              ),
            )
            ..add(
              ToolButton(
                icon: Icons.info_outline_rounded,
                tooltip: tr('Proyecto y ajustes'),
                onTap: () => showTmfProjectSheet(context, tmf),
              ),
            );
          items
            ..add(
              ToolButton(
                icon: Icons.straighten_rounded,
                tooltip: tr('Medir entre dos puntos'),
                active: tmf.measuring,
                onTap: tmf.toggleMeasure,
              ),
            )
            ..add(
              ToolButton(
                icon: Icons.content_cut_rounded,
                tooltip: tr('Sección'),
                active: tmf.sectionAxis >= 0,
                onTap: () => showTmfSectionSheet(context, tmf),
              ),
            );
          if (tmf.bedKnown && tmf.project.plates.isNotEmpty) {
            items.add(
              ToolButton(
                icon: Icons.crop_square_rounded,
                tooltip: tr('Cama y volumen de impresión'),
                active: tmf.showBed,
                onTap: tmf.toggleBed,
              ),
            );
          }
        }
        items
          ..add(
            ToolButton(
              icon: Icons.center_focus_strong_outlined,
              tooltip: tr('Centrar'),
              onTap: _focusSelection,
            ),
          )
          ..add(const _ToolDivider())
          ..add(
            ToolButton(
              icon: Icons.view_in_ar_outlined,
              tooltip: tr('Isométrica'),
              onTap: () => _standardView(-0.785, 0.615),
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.crop_square_rounded,
              tooltip: tr('Frontal'),
              onTap: () => _standardView(-1.5708, 0),
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.vertical_align_top_rounded,
              tooltip: tr('Planta'),
              onTap: () => _standardView(-1.5708, 1.5),
            ),
          )
          ..add(const _ToolDivider())
          ..add(
            ToolButton(
              icon: Icons.grid_4x4_rounded,
              tooltip: tr('Alambre'),
              active: _mode == ViewMode.wireframe,
              onTap: () => setState(
                () => _mode = _mode == ViewMode.shaded
                    ? ViewMode.wireframe
                    : ViewMode.shaded,
              ),
            ),
          );
        final stl = _stl;
        if (stl != null) {
          final r = stl.report;
          items
            ..add(const _ToolDivider())
            ..add(
              ToolButton(
                icon: r != null && r.problemCount > 0
                    ? Icons.report_problem_outlined
                    : Icons.fact_check_outlined,
                tooltip: tr('Revisión de la malla'),
                active: stl.showDefects,
                onTap: () =>
                    showMeshReviewSheet(context, stl, onHole: _focusHole),
              ),
            )
            ..add(
              ToolButton(
                icon: Icons.print_outlined,
                tooltip: tr('Impresión: peso, cama y voladizos'),
                active: stl.showBed || stl.overhangView,
                onTap: () => showPrintSheet(context, stl),
              ),
            )
            ..addAll([
              if (stl.colorScene != null)
                ToolButton(
                  icon: Icons.palette_outlined,
                  tooltip: tr('Color del archivo'),
                  active: stl.fileColor,
                  onTap: stl.toggleFileColor,
                ),
            ])
            ..add(
              ToolButton(
                icon: Icons.filter_hdr_rounded,
                tooltip: tr('Voladizos'),
                active: stl.overhangView,
                onTap: stl.toggleOverhang,
              ),
            )
            ..add(
              ToolButton(
                icon: Icons.content_cut_rounded,
                tooltip: tr('Sección'),
                active: stl.sectionAxis >= 0,
                onTap: () => showMeshSectionSheet(context, stl),
              ),
            )
            ..add(
              ToolButton(
                icon: Icons.straighten_rounded,
                tooltip: tr('Medir entre dos puntos'),
                active: stl.measuring,
                onTap: stl.toggleMeasure,
              ),
            );
        }
      case DrawingDocument d when d.isPlan:
        // Un plano se consulta: sin giro a 90°, datos de corte, revisión ni relleno.
        items
          ..add(
            ToolButton(
              icon: Icons.center_focus_strong_outlined,
              tooltip: tr('Ajustar'),
              onTap: _focusSelection,
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.layers_outlined,
              tooltip: tr('Capas'),
              onTap: () => _scaffold.currentState?.openEndDrawer(),
            ),
          )
          ..addAll([
            if (hasSheetChoice(_doc as DrawingDocument))
              ToolButton(
                icon: Icons.article_outlined,
                tooltip: tr('Presentaciones'),
                onTap: () => _pickSheet(_doc as DrawingDocument),
              ),
          ])
          ..add(const _ToolDivider())
          ..add(
            ToolButton(
              icon: Icons.straighten_rounded,
              tooltip: tr('Medir'),
              active: _planMeasuring,
              onTap: () => _plan?.toggle(),
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.search_rounded,
              tooltip: tr('Buscar texto'),
              active: _planSearching,
              onTap: () => _planSearching ? _plan?.closeSearch() : _plan?.openSearch(),
            ),
          )
          ..add(const _ToolDivider())
          ..add(
            ToolButton(
              icon: Icons.visibility_off_outlined,
              tooltip: tr('Qué no se ve'),
              onTap: () => showMissingSheet(context, _plan!, _onPlanLayers),
            ),
          );
      case DrawingDocument():
        final dc = _draw;
        items
          ..add(
            ToolButton(
              icon: Icons.layers_outlined,
              tooltip: tr('Capas'),
              onTap: () => _scaffold.currentState?.openEndDrawer(),
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.center_focus_strong_outlined,
              tooltip: tr('Ajustar'),
              onTap: _focusSelection,
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.rotate_90_degrees_ccw_rounded,
              tooltip: tr('Girar el plano'),
              onTap: () {
                cam.setView(cam.yaw + math.pi / 2, cam.pitch);
                _focusSelection();
              },
            ),
          );
        if (dc != null) {
          items
            ..add(const _ToolDivider())
            ..add(
              ToolButton(
                icon: Icons.content_cut_rounded,
                tooltip: tr('Datos de corte'),
                onTap: () => showCutSheet(context, dc),
              ),
            )
            ..add(
              (_doc as DrawingDocument).info != null
                  ? ToolButton(
                      icon: Icons.description_outlined,
                      tooltip: tr('Sobre el archivo'),
                      onTap: () =>
                          showVectorSheet(context, _doc as DrawingDocument),
                    )
                  : const SizedBox.shrink(),
            )
            ..add(
              ToolButton(
                icon: Icons.fact_check_outlined,
                tooltip: tr('Revisión del archivo'),
                active: dc.highlight != null,
                onTap: () => showReviewSheet(
                  context,
                  dc,
                  onShow: (p) => _showProblem(dc, p),
                ),
              ),
            )
            ..add(
              ToolButton(
                icon: Icons.format_color_fill_rounded,
                tooltip: tr('Rellenar contornos'),
                active: dc.fill,
                onTap: dc.toggleFill,
              ),
            );
        }
        items
          ..add(const _ToolDivider())
          ..add(_drawingMeasureButton());
      case ToolpathDocument():
        items
          ..add(
            ToolButton(
              icon: Icons.tune_rounded,
              tooltip: tr('Información y filtros'),
              onTap: () => _scaffold.currentState?.openEndDrawer(),
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.center_focus_strong_outlined,
              tooltip: tr('Centrar'),
              onTap: _focusSelection,
            ),
          )
          ..add(const _ToolDivider())
          ..add(
            ToolButton(
              icon: Icons.view_in_ar_outlined,
              tooltip: tr('Isométrica'),
              onTap: () => _standardView(-0.785, 0.615),
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.vertical_align_top_rounded,
              tooltip: tr('Planta'),
              onTap: () => _standardView(-1.5708, 1.5),
            ),
          )
          ..add(const _ToolDivider())
          ..add(
            ToolButton(
              icon: Icons.alt_route_rounded,
              tooltip: tr('Movimientos rápidos'),
              active: _showTravels,
              onTap: () => setState(() => _showTravels = !_showTravels),
            ),
          );
      case PointCloudDocument d:
        items
          ..add(
            ToolButton(
              icon: Icons.center_focus_strong_outlined,
              tooltip: tr('Centrar'),
              onTap: _focusSelection,
            ),
          )
          ..add(const _ToolDivider())
          ..add(
            ToolButton(
              icon: Icons.view_in_ar_outlined,
              tooltip: tr('Isométrica'),
              onTap: () => _standardView(-0.785, 0.615),
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.vertical_align_top_rounded,
              tooltip: tr('Planta'),
              onTap: () => _standardView(-1.5708, 1.5),
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.crop_square_rounded,
              tooltip: tr('Frontal'),
              onTap: () => _standardView(-1.5708, 0),
            ),
          )
          ..add(const _ToolDivider())
          ..add(
            ToolButton(
              icon: Icons.palette_outlined,
              tooltip: tr('Vista: color, tamaño y filtros'),
              active: d.cloud.mode != CloudColorMode.original || d.cloud.filtered,
              onTap: () => showCloudViewSheet(context, _cloud!),
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.straighten_rounded,
              tooltip: tr('Medir entre dos puntos'),
              active: _cloud?.measuring == true,
              onTap: () => _cloud?.toggleMeasure(),
            ),
          )
          ..add(
            ToolButton(
              icon: Icons.description_outlined,
              tooltip: tr('Sobre el archivo'),
              onTap: () => showCloudInfoSheet(context, d.cloud),
            ),
          );
    }
    _tipToolbar(doc, items);
    return Glass(
      radius: 24,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: items),
      ),
    );
  }
}

class _ToolDivider extends StatelessWidget {
  const _ToolDivider();
  @override
  Widget build(BuildContext context) => Container(
    width: 26,
    height: 1,
    margin: const EdgeInsets.symmetric(vertical: 4),
    color: DT.border,
  );
}

/// Mientras el usuario gira o hace zoom se dibuja con menos pasadas en trayectorias enormes.
bool _interactingNow = false;

class _ViewPainter extends CustomPainter {
  _ViewPainter(
    this.renderer,
    this.doc,
    this.cam,
    this.mode,
    this.selected,
    this.progress,
    this.travels,
    this.version,
    this.options,
    this.layerLo,
    this.stockScene,
    this.renderer2,
    this.altScene,
    this.lodScene,
  ) : super(repaint: cam);
  final Scene? altScene;
  final Scene? lodScene;
  final Scene? stockScene;
  final DovexaRenderer? renderer2;
  final RenderOptions? options;
  final int layerLo;
  final DovexaRenderer? renderer;
  final Document? doc;
  final OrbitCamera cam;
  final ViewMode mode;
  final Set<SceneNode> selected;
  final double progress;
  final bool travels;
  final int version;

  @override
  void paint(Canvas canvas, Size size) {
    final r = renderer;
    final d = doc;
    if (r == null || d == null) return;
    final dpr = ui.PlatformDispatcher.instance.views.first.devicePixelRatio;
    // Al girar o hacer zoom se dibuja a menor resolución: en tabletas de gama media el coste
    // del multimuestreo a resolución completa pasa de 80 ms a menos de 30 ms.
    final q = _interactingNow ? 0.6 : 1.0;
    final w = (size.width * dpr * q).round().clamp(1, 4096);
    final h = (size.height * dpr * q).round().clamp(1, 4096);
    final ui.Image img;
    ui.Image? under;
    ui.Image? edlDepth;
    var edlStrength = 1.0;
    // Los rellenos de un plano van entre el fondo y las líneas.
    final fills = d is DrawingDocument && d.fills.any((f) => f.visible) ? d.fills : null;
    // Con cientos de miles de líneas no se redibujan en cada fotograma: mientras se mueve un
    // plano así se recoloca su imagen, que se hace con un margen alrededor de la pantalla.
    final huge = d is DrawingDocument && d.isPlan && d.lines.segmentCount > _hugePlan ? d : null;
    if (huge != null && _interactingNow) {
      final m = cam.projection(w / h) * cam.viewMatrix() as vm.Matrix4;
      var last = huge.lineImage as ViewImage?;
      if (last == null || !last.covers(size, m)) {
        const k = 1.5;
        final image = r.renderLines(_lines(huge, dpr * q), cam, (w * k).round(), (h * k).round(), transparent: true, zoomOut: k);
        final area = Rect.fromCenter(center: size.center(Offset.zero), width: size.width * k, height: size.height * k);
        huge.lineImage = last = ViewImage(image, area, size, m);
      }
      canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF0A1214));
      if (fills != null) paintPlanFills(canvas, size, m, huge, dpr, true);
      last.draw(canvas, m);
      return;
    }
    huge?.lineImage = null;
    switch (d) {
      case ModelDocument m:
        img = r.render(
          altScene ??
              (_interactingNow && lodScene != null ? lodScene! : m.scene),
          cam,
          w,
          h,
          mode,
          selected,
          options: options,
        );
      case DrawingDocument m:
        img = r.renderLines(_lines(m, dpr * q), cam, w, h, transparent: fills != null);
      case ToolpathDocument m:
        final t = m.toolpath;
        final totalSeg = t.paths.segmentCount;
        final seg = (progress * totalSeg).round().clamp(0, totalSeg);
        final r2 = renderer2;
        if (!t.isFdm && stockScene != null && r2 != null) {
          under = r2.render(stockScene!, cam, w, h, ViewMode.shaded, const {});
        }
        final layer = seg == 0 || t.layerCount == 0
            ? 0
            : t.layerOfSegment(math.max(0, seg - 1));
        // En trayectorias enormes (más de 300 mil movimientos) dos pasadas bastan.
        final heavy = t.paths.segmentCount > 300000;
        final pass = heavy ? (_interactingNow ? 1 : 2) : 4;
        final lo = t.layerCount == 0 ? 0 : layerLo.clamp(0, t.layerCount - 1);
        if (heavy && _interactingNow && t.layerCount > 0) {
          final lod = t.lod;
          final lf = t.lodLayerFirst!;
          final hi = layer.clamp(lo, t.layerCount - 1);
          img = r.renderLines(
            [LineDraw(lod, lf[lo] * 2, (lf[hi + 1] - lf[lo]) * 2, passes: 1)],
            cam,
            w,
            h,
          );
          break;
        }
        final firstSeg = math.min(t.layerFirstSeg[lo], seg);
        final layerStart = t.layerFirstSeg[layer].clamp(firstSeg, seg);
        final firstTravel = t.layerFirstTravel[lo] * 2;
        final draws = <LineDraw>[
          if (!t.isFdm)
            LineDraw(t.guides, 0, t.guides.vertexCount, tint: 0.8, passes: 2),
          if (travels)
            LineDraw(
              t.travels,
              firstTravel,
              math.max(
                0,
                math.min(
                      t.travels.vertexCount,
                      t.layerFirstTravel[math.min(layer + 1, t.layerCount)] * 2,
                    ) -
                    firstTravel,
              ),
              tint: 0.3,
            ),
          LineDraw(
            t.paths,
            firstSeg * 2,
            (layerStart - firstSeg) * 2,
            tint: 0.7,
            passes: pass,
          ),
          LineDraw(
            t.paths,
            layerStart * 2,
            (seg - layerStart) * 2,
            passes: pass,
            tint: under != null ? 0.4 : 1.0,
          ),
        ];
        img = r.renderLines(draws, cam, w, h, transparent: under != null);
      case PointCloudDocument m:
        final big = _interactingNow && m.cloud.points.vertexCount > PointCloud.lodPoints;
        final useEdl = m.cloud.edl && !_interactingNow && EdlFx.program != null && !cam.ortho;
        // con el sombreado de borde se dibuja una muestra de 1,5 M de puntos: son dos pasadas
        final shown = useEdl && m.cloud.points.vertexCount > PointCloud.edlPoints * 1.1 ? m.cloud.edlSet : m.cloud.points;
        final sizeMul = identical(shown, m.cloud.points) ? 1.0 : 1.25;
        final draws = [
          big
              ? LineDraw(m.cloud.lod, 0, m.cloud.lod.vertexCount, points: true, pointSize: m.cloud.effectiveSize * 1.5)
              : LineDraw(shown, 0, shown.vertexCount, points: true, pointSize: m.cloud.effectiveSize * sizeMul),
        ];
        final colorImg = r.renderLines(draws, cam, w, h);
        if (useEdl) {
          // dos pasadas: color y profundidad; el sombreado de borde las combina
          edlDepth = r.renderLines(draws, cam, w, h, depthPass: true);
          edlStrength = m.cloud.edlStrength;
          img = colorImg;
        } else {
          img = colorImg;
        }
    }
    if (under != null) {
      canvas.drawImageRect(
        under,
        Rect.fromLTWH(0, 0, under.width.toDouble(), under.height.toDouble()),
        Offset.zero & size,
        Paint(),
      );
    }
    if (fills != null) {
      canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF0A1214));
      paintPlanFills(canvas, size, cam.projection(w / h) * cam.viewMatrix(), d as DrawingDocument, dpr, _interactingNow);
    }
    final depth = edlDepth;
    final prog = EdlFx.program;
    if (depth != null && prog != null) {
      final nf = cam.nearFar;
      final sh = prog.fragmentShader()
        ..setFloat(0, size.width)
        ..setFloat(1, size.height)
        ..setFloat(2, img.width.toDouble())
        ..setFloat(3, img.height.toDouble())
        ..setFloat(4, edlStrength)
        ..setFloat(5, nf.$1)
        ..setFloat(6, nf.$2)
        ..setFloat(7, 1.6)
        ..setImageSampler(0, img)
        ..setImageSampler(1, depth);
      canvas.drawRect(Offset.zero & size, Paint()..shader = sh);
      return;
    }
    canvas.drawImageRect(
      img,
      Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      Offset.zero & size,
      Paint(),
    );
  }

  static const _hugePlan = 500000;

  /// [scale]: píxeles de la imagen por cada punto de pantalla.
  List<LineDraw> _lines(DrawingDocument d, double scale) {
    final masks = d.masks;
    var erased = 0; // máscaras ya aplicadas
    final out = <LineDraw>[];
    // Los grupos van por nivel: antes de los de cada uno, se borra lo que tapan las máscaras.
    void erase(int level) {
      for (; erased < level && erased < masks.length; erased++) {
        final (fill, triangles) = masks[erased];
        if (fill.visible && out.isNotEmpty) out.add(LineDraw(triangles, 0, triangles.vertexCount, erase: true));
      }
    }

    for (final g in d.lines.groups) {
      if (!g.visible) continue;
      erase(g.level);
      out.add(
        LineDraw(
          d.lines,
          g.firstVertex,
          g.vertexCount,
          // En dibujos muy densos una pasada basta: el grosor ya no se aprecia.
          passes: d.lines.segmentCount > 40000 ? 1 : 3,
          width: g.weight == 0 ? 0 : (const [1.35, 1.8, 2.25][g.weight - 1] * scale).round().clamp(2, 9),
        ),
      );
    }
    erase(masks.length);
    return out;
  }

  @override
  bool shouldRepaint(covariant _ViewPainter old) => true;
}

/// Textos del dibujo y marcas de medición, proyectados sobre la imagen.
class _DrawingOverlay extends CustomPainter {
  _DrawingOverlay(
    this.cam,
    this.doc,
    this.measure,
    this.shape,
    this.ctrl,
    Listenable repaint,
  ) : super(repaint: repaint);
  final Shape? shape;
  final DrawingController? ctrl;
  final OrbitCamera cam;
  final DrawingDocument doc;
  final List<vm.Vector2> measure;

  /// Proyección del fotograma en curso: con miles de rótulos no se recalcula en cada punto.
  late vm.Matrix4 _matrix;

  Offset _project(double x, double y, Size size) {
    final m = _matrix.storage;
    final w = m[3] * x + m[7] * y + m[15];
    return Offset(
      ((m[0] * x + m[4] * y + m[12]) / w * 0.5 + 0.5) * size.width,
      (0.5 - (m[1] * x + m[5] * y + m[13]) / w * 0.5) * size.height,
    );
  }

  /// Los trazos que hacen las veces de un texto demasiado pequeño, uno por renglón: se
  /// añaden a los de su color.
  void _greek(Map<int, List<double>> strokes, Size size, DrawingText t) {
    final widths = t.lineWidths;
    final step = t.emHeight * 1.17; // interlineado de la letra del sistema
    final last = (widths.length - 1) * step;
    // Altura del primer renglón respecto al punto del texto.
    final first = switch (t.alignY) {
      TextAnchor.baseline => t.height / 2,
      TextAnchor.bottom => t.height / 2 + last,
      TextAnchor.middle => last / 2,
      TextAnchor.top => -t.height / 2,
    };
    for (var i = 0; i < widths.length; i++) {
      if (widths[i] > 0) _stroke(strokes, size, t, widths[i], first - i * step);
    }
  }

  void _stroke(Map<int, List<double>> strokes, Size size, DrawingText t, double w, double up) {
    final r = t.rotation * math.pi / 180, c = math.cos(r), s = math.sin(r);
    final x = t.x - s * up - c * w * t.alignX / 2, y = t.y + c * up - s * w * t.alignX / 2;
    // El trazo se corta en el borde de su ventana gráfica, igual que el texto.
    var from = 0.0, to = 1.0;
    final box = t.clip;
    if (box != null) {
      for (final (p, q) in [(-c * w, x - box.$1), (c * w, box.$3 - x), (-s * w, y - box.$2), (s * w, box.$4 - y)]) {
        if (p == 0) {
          if (q < 0) return;
        } else if (p < 0) {
          from = math.max(from, q / p);
        } else {
          to = math.min(to, q / p);
        }
      }
      if (from >= to) return;
    }
    final a = _project(x + c * w * from, y + s * w * from, size), b = _project(x + c * w * to, y + s * w * to, size);
    if (!(Offset.zero & size).overlaps(Rect.fromPoints(a, b).inflate(1))) return;
    (strokes[t.color ?? 0xB7CACD] ??= []).addAll([a.dx, a.dy, b.dx, b.dy]);
  }

  /// Cuerpo al que se maquetan los rótulos; luego se escalan.
  static const _em = 100.0;

  /// Dónde cae el texto en pantalla, o null si no puede asomar.
  Offset? _onScreen(DrawingText t, Size size, double pxPerUnit) {
    final o = _project(t.x, t.y, size);
    final reach = math.max(
      t.wrapWidth * pxPerUnit * 1.1,
      t.emHeight * pxPerUnit * (t.text.length + 2) * math.max(1, t.widthFactor),
    );
    return (Offset.zero & size).inflate(reach).contains(o) ? o : null;
  }

  /// Altura de mayúscula, en píxeles, desde la que se escriben las letras. En un plano
  /// baja a 1,7 mientras no entren tantas que cueste moverse ni quepan en la caché.
  double _minCap(Size size, double pxPerUnit, Set<(String, String)> hidden) {
    if (!doc.isPlan || (_interactingNow && doc.texts.length > 5000)) return 3;
    var shown = 0;
    for (final t in doc.texts) {
      if (t.height * pxPerUnit < 1.7 || hidden.contains((t.layer, t.gate))) continue;
      if (_onScreen(t, size, pxPerUnit) != null && ++shown > 4000) return 3;
    }
    return 1.7;
  }

  /// El rótulo maquetado y a qué altura va respecto a su punto. Maquetar cuesta mucho más que
  /// pintar: se hace una vez, sirve para cualquier zoom y se guardan los últimos.
  (TextPainter, double) _layout(DrawingText t) {
    final cache = doc.textLayouts;
    final done = cache[t];
    if (done != null) return done as (TextPainter, double);
    final style = TextStyle(
      color: Color(0xFF000000 | (t.color ?? 0xB7CACD)),
      fontSize: _em,
      fontFamily: t.face?.family,
    );
    var maxWidth = double.infinity;
    // Los programas CAD usan letras más estrechas: un margen evita saltos de línea de más.
    final wrap = t.wrapWidth * _em / t.paintEm * 1.1;
    if (wrap > 0) {
      // Como en AutoCAD, una palabra más ancha que su caja sobresale; no se parte.
      final words = TextPainter(
        text: TextSpan(text: t.text.replaceAll(' ', '\n'), style: style),
        textDirection: TextDirection.ltr,
      )..layout();
      maxWidth = math.max(wrap / t.paintStretch, words.width.ceilToDouble());
      words.dispose();
    }
    final tp = TextPainter(
      text: TextSpan(text: t.text, style: style),
      textAlign: const [TextAlign.left, TextAlign.center, TextAlign.right][t.alignX],
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxWidth);
    final base = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    final capPx = _em * (t.face?.cap ?? 0.72);
    final dy = switch (t.alignY) {
      TextAnchor.baseline => -base,
      TextAnchor.bottom => -tp.height,
      TextAnchor.middle => t.multiline ? -tp.height / 2 : capPx / 2 - base,
      TextAnchor.top => capPx - base,
    };
    if (cache.length >= 6000) {
      for (final old in cache.keys.take(1000).toList()) {
        (cache.remove(old)! as (TextPainter, double)).$1.dispose();
      }
    }
    return cache[t] = (tp, dy);
  }

  @override
  void paint(Canvas canvas, Size size) {
    _matrix = cam.projection(size.width / size.height) * cam.viewMatrix();
    final pxPerUnit = size.height / (2 * cam.distance * math.tan(cam.fovY / 2));
    final hidden = {
      for (final g in doc.lines.groups)
        if (!g.visible) (g.name, g.gate),
    };
    // Hay planos con decenas de miles: pintados de uno en uno no se mueven con soltura.
    final strokes = <int, List<double>>{};
    // Y ni así con decenas de miles: mientras se mueve la vista se dejan fuera.
    final greek = doc.isPlan && !(_interactingNow && doc.texts.length > 5000);
    final minCap = _minCap(size, pxPerUnit, hidden);
    void drawStrokes() {
      strokes.forEach((color, points) {
        canvas.drawRawPoints(
          ui.PointMode.lines,
          Float32List.fromList(points),
          Paint()
            ..color = Color(0x73000000 | color)
            ..strokeWidth = 1,
        );
      });
      strokes.clear();
    }

    // Las máscaras borran los rótulos anteriores a ellas, en una capa aparte.
    final masks = doc.masks;
    final erasing = doc.texts.isNotEmpty && masks.any((m) => m.$1.visible);
    if (erasing) canvas.saveLayer(Offset.zero & size, Paint());
    var erased = 0; // máscaras ya aplicadas
    void erase(int level) {
      if (!erasing || erased >= level || erased >= masks.length) return;
      drawStrokes();
      for (; erased < level && erased < masks.length; erased++) {
        final fill = masks[erased].$1;
        if (!fill.visible) continue;
        final l = fill.loops.first;
        canvas.drawPath(
          Path()..addPolygon([for (var i = 0; i + 1 < l.length; i += 2) _project(l[i], l[i + 1], size)], true),
          Paint()..blendMode = BlendMode.clear,
        );
      }
    }

    for (final t in doc.texts) {
      if (hidden.contains((t.layer, t.gate))) continue;
      erase(t.level);
      final px = t.emHeight * pxPerUnit;
      // Por debajo es ilegible. Por encima, las letras no caben en el atlas de
      // glifos y Android deja sin texto ni iconos toda la pantalla.
      final cap = t.height * pxPerUnit;
      if (cap < minCap) {
        // En un plano queda un trazo tenue: se ve dónde hay rótulos y que no faltan.
        if (greek && cap >= 0.8) _greek(strokes, size, t);
        continue;
      }
      if (px > 400) continue;
      final o = _onScreen(t, size, pxPerUnit);
      if (o == null) continue;
      final (tp, dy) = _layout(t);
      canvas.save();
      final c = t.clip; // solo lo que asoma por su ventana gráfica
      if (c != null) {
        canvas.clipPath(
          Path()..addPolygon([
            _project(c.$1, c.$2, size),
            _project(c.$3, c.$2, size),
            _project(c.$3, c.$4, size),
            _project(c.$1, c.$4, size),
          ], true),
        );
      }
      canvas.translate(o.dx, o.dy);
      // El texto gira con el plano: lo suyo más lo que esté girada la vista.
      canvas.rotate(cam.yaw + math.pi / 2 - t.rotation * math.pi / 180);
      final body = t.paintEm * pxPerUnit;
      canvas.scale(t.paintStretch * body / _em, body / _em);
      tp.paint(canvas, Offset(-tp.width * t.alignX / 2, dy));
      canvas.restore();
    }
    erase(masks.length);
    drawStrokes();
    if (erasing) canvas.restore();
    final dc = ctrl;
    if (dc != null && dc.fill && dc.analysed) {
      final fillPath = Path()..fillType = PathFillType.evenOdd;
      final groups = doc.lines.groups;
      var drawn = 0;
      for (final c in dc.analysis.contours) {
        if (!c.closed || c.poly.length < 6) continue;
        if (groups.isNotEmpty && !dc.included.contains(groups[c.group].name))
          continue;
        if (++drawn > 2500) break;
        for (var i = 0; i + 1 < c.poly.length; i += 2) {
          final o = _project(c.poly[i], c.poly[i + 1], size);
          i == 0 ? fillPath.moveTo(o.dx, o.dy) : fillPath.lineTo(o.dx, o.dy);
        }
        fillPath.close();
      }
      canvas.drawPath(fillPath, Paint()..color = const Color(0x2E5EEAD4));
    }
    final hp = dc?.highlight;
    if (hp != null && hp.poly.isNotEmpty) {
      final paint = Paint()
        ..color = DT.orange
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      if (hp.asSegments) {
        for (var i = 0; i + 3 < hp.poly.length; i += 4) {
          canvas.drawLine(
            _project(hp.poly[i], hp.poly[i + 1], size),
            _project(hp.poly[i + 2], hp.poly[i + 3], size),
            paint,
          );
        }
      } else {
        final path = Path();
        for (var i = 0; i + 1 < hp.poly.length; i += 2) {
          final o = _project(hp.poly[i], hp.poly[i + 1], size);
          i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
        }
        canvas.drawPath(path, paint);
        // Extremos del contorno abierto: dónde falta cerrar.
        final ring = Paint()
          ..color = DT.orange
          ..strokeWidth = 3
          ..style = PaintingStyle.stroke;
        canvas.drawCircle(_project(hp.poly[0], hp.poly[1], size), 12, ring);
        canvas.drawCircle(
          _project(
            hp.poly[hp.poly.length - 2],
            hp.poly[hp.poly.length - 1],
            size,
          ),
          12,
          ring,
        );
      }
    }
    final sh = shape;
    if (sh != null) {
      final path = Path();
      for (var i = 0; i < sh.pointCount; i++) {
        final o = _project(sh.pts[i * 2], sh.pts[i * 2 + 1], size);
        i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = DT.orange
          ..strokeWidth = 3.5
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke,
      );
      if (sh.kind == ShapeKind.circle || sh.kind == ShapeKind.arc) {
        final c = _project(sh.cx, sh.cy, size);
        final cp = Paint()
          ..color = DT.orange
          ..strokeWidth = 2;
        canvas.drawLine(c.translate(-7, 0), c.translate(7, 0), cp);
        canvas.drawLine(c.translate(0, -7), c.translate(0, 7), cp);
      }
    }
    if (measure.isNotEmpty) {
      final paint = Paint()
        ..color = DT.mint
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke;
      final pts = [for (final p in measure) _project(p.x, p.y, size)];
      for (final p in pts) {
        canvas.drawCircle(p, 6, paint);
      }
      if (pts.length == 2) canvas.drawLine(pts[0], pts[1], paint);
    }
  }

  @override
  bool shouldRepaint(covariant _DrawingOverlay old) => true;
}

/// Tarjeta de carga: nombre del archivo, tiempo transcurrido y aviso si es grande.
class _LoadingCard extends StatefulWidget {
  const _LoadingCard({required this.note, required this.name});
  final String? note;
  final String name;
  @override
  State<_LoadingCard> createState() => _LoadingCardState();
}

class _LoadingCardState extends State<_LoadingCard> {
  final _sw = Stopwatch()..start();
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = _sw.elapsed.inSeconds;
    return Glass(
      radius: 24,
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 22),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 34,
              height: 34,
              child: CircularProgressIndicator(
                color: DT.orange,
                strokeWidth: 3,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              widget.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (s >= 2)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  tr('Abriendo… {s} s', {'s': s}),
                  style: const TextStyle(color: DT.muted, fontSize: 13),
                ),
              ),
            if (widget.note != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  widget.note!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    color: DT.muted,
                    height: 1.4,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Desplazable que avisa con una flecha cuando queda contenido por ver.
class _HintScroll extends StatefulWidget {
  const _HintScroll({required this.child});
  final Widget child;
  @override
  State<_HintScroll> createState() => _HintScrollState();
}

class _HintScrollState extends State<_HintScroll> {
  bool _up = false, _down = false;

  bool _note(ScrollMetrics m) {
    final up = m.extentBefore > 1, down = m.extentAfter > 1;
    if (up != _up || down != _down) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() { _up = up; _down = down; });
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    Widget arrow(IconData i) => IgnorePointer(child: Icon(i, size: 18, color: Colors.white70));
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => _note(n.metrics),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) => _note(n.metrics),
        child: Stack(
          alignment: Alignment.center,
          children: [
            SingleChildScrollView(child: widget.child),
            if (_up) Positioned(top: 0, child: arrow(Icons.keyboard_arrow_up)),
            if (_down) Positioned(bottom: 0, child: arrow(Icons.keyboard_arrow_down)),
          ],
        ),
      ),
    );
  }
}
