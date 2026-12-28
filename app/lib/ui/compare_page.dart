import 'dart:io';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../io/loader.dart';
import '../l10n/l10n.dart';
import '../model/compare.dart';
import 'recents.dart';
import '../model/document.dart';
import '../model/print_summary.dart' show CncStats;
import '../model/unit_system.dart' show Units;
import '../model/units.dart' show LengthUnit;
import 'drawing_tools.dart' show DrawingController;
import '../model/toolpath.dart';

import 'multiview.dart' show pickPaths;

import 'glass.dart';
import 'stl_tools.dart' show dovexaSheet, fmtNum;
import 'theme.dart';

const _colA = Color(0xFFFF4FA3), _colB = Color(0xFF3FD0FF);

enum _Mode { overlay, side, curtain }

/// Un lado de la comparación, ya preparado para dibujar.
class _SegPaths {
  _SegPaths(this.flag, this.isDiff, this.byColor, this.one);
  final Uint8List? flag;
  final bool isDiff;
  final Map<int, Path> byColor;
  final Path one;
}

class _Side {
  _Side(this.path, this.doc);
  final String path;
  final Document doc;
  late final CompareKind kind = kindOf(doc);
  String get name => path.split('/').last;
  Segs? segs;
  Cloud3? cloud;
  _Pts? lines3;
}

/// Puntos o segmentos 3D con su color, agrupados en pocas cubetas de color.
class _Pts {
  /// Caja que ignora el 1 % más alejado de cada eje (viajes, purgas o puntos de reposo lejos de la pieza).
  late final (List<double>, List<double>) box = () {
    final n = xyz.length ~/ 3;
    final mn = <double>[], mx = <double>[];
    for (var j = 0; j < 3; j++) {
      final v = Float32List(n);
      for (var i = 0; i < n; i++) {
        v[i] = xyz[i * 3 + j];
      }
      v.sort();
      final lo = (n * 0.01).floor(), hi = n - 1 - lo;
      mn.add(n == 0 ? 0 : v[lo]);
      mx.add(n == 0 ? 0 : v[hi]);
    }
    return (mn, mx);
  }();

  _Pts(this.xyz, Uint32List color, this.lines) {
    final map = <int, int>{};
    bucket = Uint16List(color.length);
    for (var i = 0; i < color.length; i++) {
      final c = color[i];
      final q = ((c >> 21) & 7) << 6 | ((c >> 13) & 7) << 3 | ((c >> 5) & 7);
      bucket[i] = map.putIfAbsent(q, () {
        colors.add(c);
        return colors.length - 1;
      });
    }
  }
  final Float32List xyz;
  final bool lines;
  late final Uint16List bucket;
  final List<int> colors = [];
  int get count => bucket.length;
}

class ComparePage extends StatefulWidget {
  const ComparePage({super.key, required this.pathA, required this.pathB});
  final String pathA, pathB;
  @override
  State<ComparePage> createState() => _ComparePageState();
}

class _ComparePageState extends State<ComparePage> {
  late String _pa = widget.pathA, _pb = widget.pathB;
  _Side? _a, _b;
  String? _error;
  bool _busy = true;
  _Mode _mode = _Mode.overlay;
  double _tolFrac = 0.001;
  bool _noAutoScale = false;
  bool _sharing = false;

  void _reframe() {
    _zoom = 1;
    _pan = Offset.zero;
  }

  bool _centered = false, _autoAlign = true, _autoMoved = false;
  double _scaleB = 1;
  String? _bad;
  Diff? _d2;
  Diff3? _d3;
  Cloud3? _ca, _cb, _cbShift;
  Segs? _sa, _sbShift;
  double _dx = 0, _dy = 0, _dz = 0;
  /// Centro de A en el archivo: los planos se trabajan restándolo (coordenadas enormes).
  double _ox = 0, _oy = 0, _oz = 0;
  List<double> _ref = const [0, 0, 0];
  double _ks = 1;
  int _stamp = 0;
  bool _onlyDiff = false, _apart = false;

  // Cámara compartida (relativa a cada pieza).
  double _yaw = -0.7, _pitch = 1.0, _zoom = 1;
  Offset _pan = Offset.zero;
  double _split = 0.5;
  List<double>? _center;

  CompareKind? get _kind {
    final a = _a, b = _b;
    return a != null && b != null && a.kind == b.kind
        ? (a.kind == CompareKind.path ? CompareKind.plan : a.kind)
        : null;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<_Side> _side(String p) async {
    final Document d;
    try {
      d = await loadDocument(p);
    } catch (e) {
      _bad = p;
      final raw = '$e';
      final why = !File(p).existsSync() || raw.contains('No such file')
          ? tr(
              'No se encuentra el archivo. Puede que se haya movido o borrado.',
            )
          : e is Error
          ? tr(
              'El archivo está dañado o no es del formato que indica su extensión.',
            )
          : raw.replaceFirst(RegExp(r'^\w*Exception: '), '');
      throw Exception(
        '${tr('No se pudo leer {n}', {'n': p.split('/').last})}\n$why',
      );
    }
    final s = _Side(p, d);
    switch (s.kind) {
      case CompareKind.plan:
        s.segs = segsOf(d as DrawingDocument);
      case CompareKind.solid:
        break;
      case CompareKind.path:
        s.lines3 = _pathLines((d as ToolpathDocument).toolpath);
        s.segs = segsOfPath(d.toolpath);
    }
    return s;
  }

  Future<void> _load() async {
    final stamp = ++_stamp;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await Future.wait([_side(_pa), _side(_pb)]);
      if (!mounted || stamp != _stamp) return;
      final ref = cloudOrigin(r[0].doc);
      // Dos nubes en unidades distintas: B se muestrea respecto al origen de A en unidades de B (en float32 la resta de orígenes enormes pierde centímetros).
      final ma = _mmOf(r[0].doc), mb = _mmOf(r[1].doc);
      _ks = r[0].doc is PointCloudDocument && r[1].doc is PointCloudDocument && ma != null && mb != null && ma != mb ? mb / ma : 1;
      for (final x in r) {
        if (x.kind == CompareKind.solid) {
          x.cloud = await _runSample(x.doc, identical(x, r[1]) && _ks != 1 ? [for (final v in ref) v / _ks] : ref);
        }
      }
      if (!mounted || stamp != _stamp) return;
      _a = r[0];
      _b = r[1];
      RecentsStore.add(_pa);
      RecentsStore.add(_pb);
      if ((_a!.segs?.count ?? 0) + (_b!.segs?.count ?? 0) > 400000) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tr('Archivo muy grande: la comparación puede tardar'),
            ),
          ),
        );
      }
      _ref = ref;
      _autoAlign = true;
      _centered = false;
      _autoMoved = false;
      _noAutoScale = false;
      _autoScale();
      _bad = null;
      _mode = _kind == null ? _Mode.side : _Mode.overlay;
      await _recompute();
    } catch (e) {
      if (mounted) {
        setState(() {
          if (kDebugMode) debugPrint('compare: $e');
          _error = e is Exception
              ? e.toString().replaceFirst('Exception: ', '')
              : tr('No se pudo comparar estos archivos.');
          _busy = false;
        });
      }
    }
  }

  Future<void> _recompute() async {
    final a = _a!, b = _b!;
    final k = _kind;
    final stamp = ++_stamp;
    if (k == null) {
      setState(() => _busy = false);
      return;
    }
    setState(() => _busy = true);
    if (k == CompareKind.plan) {
      // Planos georreferenciados (UTM): coordenadas enormes pierden precisión al pasar a float32; se trabaja respecto al centro de A.
      var sa = a.segs!, sb = b.segs!.scaled(_scaleB);
      _ox = _oy = _oz = 0;
      if (sa.count > 0) {
        final (x0, y0, x1, y1) = sa.fitBox;
        final ox = (x0 + x1) / 2, oy = (y0 + y1) / 2;
        if (ox.abs() > 1000 || oy.abs() > 1000) {
          _ox = ox;
          _oy = oy;
          sa = sa.shifted(-ox, -oy);
          sb = sb.shifted(-ox, -oy);
        }
      }
      final (ax0, ay0, ax1, ay1) = sa.fitBox;
      final (bx0, by0, bx1, by1) = sb.fitBox;
      // Separadas si en algún eje apenas se solapan respecto a la caja menor (una revisión que añade una vista no es un desplazamiento).
      bool apart1(double a0, double a1, double b0, double b1) {
        final inter = math.min(a1, b1) - math.max(a0, b0);
        final small = math.min(a1 - a0, b1 - b0);
        return inter < 0 || (small > 0 && inter / small < 0.5);
      }
      _apart = apart1(ax0, ax1, bx0, bx1) || apart1(ay0, ay1, by0, by1);
      // Un recorrido de máquina nunca se mueve: su cero pieza es parte de lo que se compara.
      if (_autoAlign && a.kind != CompareKind.path) {
        _centered = _apart;
        _autoMoved = _centered;
      }
      _dx = _centered ? (ax0 + ax1 - bx0 - bx1) / 2 : 0;
      _dy = _centered ? (ay0 + ay1 - by0 - by1) / 2 : 0;
      // La tolerancia se mide con B ya colocada: si no, crece con la distancia entre los planos.
      final sx0 = bx0 + _dx, sx1 = bx1 + _dx, sy0 = by0 + _dy, sy1 = by1 + _dy;
      final diag = math.sqrt(
        math.pow(math.max(ax1, sx1) - math.min(ax0, sx0), 2) +
            math.pow(math.max(ay1, sy1) - math.min(ay0, sy0), 2),
      );
      final tol = math.max(diag * _tolFrac, 1e-9);
      final sbs = sb.shifted(_dx, _dy);
      final d = await _runPlan(sa, sbs, tol);
      if (!mounted || stamp != _stamp) return;
      setState(() {
        _sa = sa;
        _sbShift = sbs;
        _d2 = d;
        _d3 = null;
        _busy = false;
      });
    } else {
      // B se muestreó respecto al origen de A sin escalar: al escalar B hay que corregir ese origen.
      _ox = _ref[0];
      _oy = _ref[1];
      _oz = _ref[2];
      final ca = a.cloud!;
      var cb = b.cloud!.scaled(_scaleB);
      final f = _scaleB / _ks - 1;
      if (f != 0) cb = cb.shifted(f * _ox, f * _oy, f * _oz);
      final amin = ca.min, amax = ca.max, bmin = cb.min, bmax = cb.max;
      if (_autoAlign) {
        // Se recoloca solo si en algún eje las cajas apenas se solapan respecto a la más pequeña
        // (una chapa fina con un poste encima sí se solapa: ocupa todo el eje de la chapa).
        _centered = false;
        for (var i = 0; i < 3; i++) {
          final inter = math.min(amax[i], bmax[i]) - math.max(amin[i], bmin[i]);
          final small = math.min(amax[i] - amin[i], bmax[i] - bmin[i]);
          if (inter < 0 || (small > 0 && inter / small < 0.5)) _centered = true;
        }
        _autoMoved = _centered;
      }
      _dx = _centered ? (amin[0] + amax[0] - bmin[0] - bmax[0]) / 2 : 0;
      _dy = _centered ? (amin[1] + amax[1] - bmin[1] - bmax[1]) / 2 : 0;
      _dz = _centered ? (amin[2] + amax[2] - bmin[2] - bmax[2]) / 2 : 0;
      final cbs = cb.shifted(_dx, _dy, _dz);
      final tol = math.max(ca.diag, cb.diag) * _tolFrac;
      final d = await _runSolid(ca, cbs, tol);
      if (!mounted || stamp != _stamp) return;
      setState(() {
        _ca = ca;
        _cbShift = cbs;
        _cb = cb;
        _d3 = d;
        _d2 = null;
        _busy = false;
      });
    }
  }

  // ---- Resumen en una línea
  String get _summary {
    if (_kind == null) return tr('Tipos distintos: solo se pueden ver juntos');
    final d2 = _d2, d3 = _d3;
    if (d2 != null) {
      if (d2.aCount == 0 && d2.bCount == 0) {
        final t = {'t': '${_fx(d2.tol * _uk)}${_unitName()}'};
        return _kind == CompareKind.path
            ? tr('Sin diferencias en planta mayores de {t}', t)
            : tr('Sin diferencias mayores de {t}', t);
}
      return tr('Zonas: {n} · solo en A {a} · solo en B {b}', {
        'n': d2.zones.length,
        'a': d2.zones.where((z) => z.side == 1).length,
        'b': d2.zones.where((z) => z.side == 2).length,
      });
    }
    if (d3 != null) {
      if (d3.aCount == 0 && d3.bCount == 0) {
        return tr('Sin diferencias mayores de {t}', {
          't': '${_fx(d3.tol * _uk)}${_unitName()}',
        });
}
      return tr('Zonas: {n} · solo en A {a} % · solo en B {b} %', {
        'n': d3.zones.length,
        'a': fmtNum(100 * d3.aCount / math.max(1, _ca!.count)),
        'b': fmtNum(100 * d3.bCount / math.max(1, _cb!.count)),
      });
    }
    return '';
  }

  /// Factores de escala siempre con el mismo redondeo y sin ceros sobrantes.
  String _fx(double f) {
    final t = fmtNum(
      f,
      d: f >= 100
          ? 0
          : f >= 10
          ? 1
          : f >= 1
          ? 2
          : f >= 0.01
          ? 3
          : f >= 0.001
          ? 4
          : 6,
    );
    return t.contains(L.decimal)
        ? t
              .replaceAll(RegExp('0+\$'), '')
              .replaceAll(RegExp('\\${L.decimal}\$'), '')
        : t;
  }

  LengthUnit? _luOf(Document d) {
    if (d is DrawingDocument) return DrawingController.unitOfInsUnits(d.insUnits);
    if (d is PointCloudDocument) {
      final i = d.cloud.info, k = i.mmPerUnit;
      if (i.geographic || k == null || !(k > 0)) return null;
      for (final u in [LengthUnit.m, LengthUnit.foot, LengthUnit.usFoot]) {
        if ((u.mmPerUnit - k).abs() < 1e-6) return u;
      }
      return LengthUnit(i.unit, i.unit, k);
    }
    return null;
  }

  double? _mmOf(Document d) => _luOf(d)?.mmPerUnit;

  /// Unidad con la que se muestra un plano (la del visor: ajuste de unidades).
  LengthUnit? _dispOf(Document d) {
    final u = _luOf(d);
    if (u == null) return null;
    // Igual que el visor de nubes: metros o pies, nunca milímetros ni pulgadas.
    if (d is PointCloudDocument) {
      if (Units.cloudFactor(d.cloud.info) == 1) return u;
      return Units.isImperial ? LengthUnit.foot : LengthUnit.m;
    }
    final r = Units.forFile(u);
    // Igual que el visor: un plano métrico de más de 3 m va en pies.
    if (d is DrawingDocument && identical(r, LengthUnit.inch) && !identical(u, r) && !identical(u, LengthUnit.usInch)) {
      final b = d.lines.bounds;
      final big = (b.max[0] - b.min[0] > b.max[1] - b.min[1] ? b.max[0] - b.min[0] : b.max[1] - b.min[1]) * u.mmPerUnit;
      if (big.isFinite && big > 3000) return LengthUnit.foot;
    }
    return r;
  }

  /// Factor de las coordenadas de un plano a la unidad mostrada.
  double _ukOfDoc(Document d) {
    final u = _luOf(d), s = _dispOf(d);
    return u == null || s == null ? 1 : u.mmPerUnit / s.mmPerUnit;
  }

  /// Avisos bajo el resumen: lo que la app hizo o dejó sin decir (centrado, unidades, otro cero pieza, revoluciones).
  int get _warnShown => _mode == _Mode.side ? 1 : 3;

  void _warnsSheet() => dovexaSheet(
        context,
        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final w in _warns)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.warning_amber_rounded, size: 18, color: DT.orangeSoft),
                const SizedBox(width: 8),
                Expanded(child: Text(w.$1, style: const TextStyle(fontSize: 14))),
              ]),
            ),
        ]),
      );

  List<(String, String?, VoidCallback?)> get _warns {
    final w = <(String, String?, VoidCallback?)>[];
    final a = _a, b = _b;
    if (a == null || b == null || _kind == null || _busy) return w;
    var scaleAction = false;
    if (_scaleB != 1) {
      w.add((
        tr('B escalada ×{f}.', {'f': _fx(_scaleB)}),
        tr('Quitar escala'),
        () {
          _scaleB = 1;
          _noAutoScale = true;
          _reframe();
          _recompute();
        },
      ));
    } else if (_kind == CompareKind.plan || (a.doc is PointCloudDocument && b.doc is PointCloudDocument)) {
      final ma = _mmOf(a.doc), mb = _mmOf(b.doc);
      if (ma != null && mb != null && ma != mb) {
        scaleAction = true;
        w.add((
          tr('Unidades distintas ({a} / {b}): se comparan tal cual.', {
            'a': _luOf(a.doc)?.symbol ?? '',
            'b': _luOf(b.doc)?.symbol ?? '',
          }),
          tr('Escalar B ×{f}', {'f': _fx(mb / ma)}),
          () {
            _scaleB = mb / ma;
            _noAutoScale = false;
            _reframe();
            _recompute();
          },
        ));
      } else if ((ma == null) != (mb == null)) {
        w.add((
          tr(
            'Solo uno de los archivos declara su unidad: se comparan tal cual.',
          ),
          null,
          null,
        ));
      }
    }
    if (_scaleB == 1) {
      final ga = _kind == CompareKind.plan
          ? _boxDiag(a.segs!.fitBox)
          : _a!.cloud!.diag;
      final gb = _kind == CompareKind.plan
          ? _boxDiag(b.segs!.fitBox)
          : _b!.cloud!.diag;
      final h = unitHint(ga, gb);
      if (h != null && !scaleAction) {
        final k = ga > gb ? h : 1 / h;
        w.add((
          tr('Los tamaños están en proporción {f}: ¿unidades distintas?', {
            'f': _fx(h),
          }),
          tr('Escalar B ×{f}', {'f': _fx(k)}),
          () {
            _scaleB = k;
            _reframe();
            _recompute();
          },
        ));
      }
    }
    if (a.kind == CompareKind.path && _apart) {
      w.add((
        tr(
          'Los recorridos casi no se solapan: ¿otro cero pieza? Aquí no se mueve ninguno.',
        ),
        null,
        null,
      ));
    }
    final ca = (a.doc is ToolpathDocument
        ? (a.doc as ToolpathDocument).toolpath.stats.cnc
        : null);
    final cb = (b.doc is ToolpathDocument
        ? (b.doc as ToolpathDocument).toolpath.stats.cnc
        : null);
    if (ca != null &&
        cb != null &&
        (ca.spindleMax != cb.spindleMax || ca.spindleMin != cb.spindleMin)) {
      String r(double lo, double hi) => lo == hi
          ? fmtNum(hi, d: 0)
          : '${fmtNum(lo, d: 0)}–${fmtNum(hi, d: 0)}';
      w.add((
        tr('Cambian las revoluciones: S {a} → S {b}', {
          'a': r(ca.spindleMin, ca.spindleMax),
          'b': r(cb.spindleMin, cb.spindleMax),
        }),
        null,
        null,
      ));
    }
    final d3 = _d3;
    if (d3 != null && _ca != null && _cb != null && d3.tol > math.max(_ca!.diag, _cb!.diag) * _tolFrac * 1.01) {
      w.add((
        tr('Por debajo de {t} no se distingue de la precisión del muestreo.', {'t': '${fmtNum(d3.tol * _uk, d: 3)}${_unitName()}'}),
        null,
        null,
      ));
    }
    if (ca != null && cb != null) {
      final za = (a.doc as ToolpathDocument).toolpath.bounds.min[2];
      final zb = (b.doc as ToolpathDocument).toolpath.bounds.min[2];
      if ((za - zb).abs() > 0.05) {
        w.add((
          tr('Cambia la profundidad (Z mínima): A {a} · B {b}', {
            'a': _u(za, d: _inch ? 3 : 2),
            'b': '${_u(zb, d: _inch ? 3 : 2)} ${Units.sym(_inch ? 'in' : 'mm')}',
          }),
          null,
          null,
        ));
      }
    }
    if (ca != null && cb != null && ca.rapidPlunges != cb.rapidPlunges) {
      w.add((tr('Movimientos en rápido (G0) por debajo de Z0: A {a} · B {b}', {'a': ca.rapidPlunges, 'b': cb.rapidPlunges}), null, null));
    }
    if (ca != null && cb != null && ca.spindleCcw != cb.spindleCcw) {
      String d(bool ccw) => ccw ? 'M4' : 'M3';
      w.add((tr('Cambia el sentido del husillo: A {a} · B {b}', {'a': d(ca.spindleCcw), 'b': d(cb.spindleCcw)}), null, null));
    }
    if (ca != null && cb != null && ca.safeZ.isFinite && cb.safeZ.isFinite && (ca.safeZ - cb.safeZ).abs() > 0.05) {
      w.add((tr('Cambia la altura de seguridad (rápidos): A {a} · B {b}', {'a': _u(ca.safeZ, d: _inch ? 3 : 2), 'b': '${_u(cb.safeZ, d: _inch ? 3 : 2)} ${Units.sym(_inch ? 'in' : 'mm')}'}), null, null));
    }
    if (ca != null && cb != null) {
      String tl(CncStats c) => c.tools.map((t) => 'T${t.number}${t.comment == null || t.comment!.isEmpty ? '' : ' ${t.comment}'}').join(', ');
      if (tl(ca) != tl(cb)) w.add((tr('Cambian las herramientas: A {a} · B {b}', {'a': tl(ca), 'b': tl(cb)}), null, null));
    }
    if (ca != null && cb != null) {
      double fm(Document d) {
        final f = (d as ToolpathDocument).toolpath.feed;
        return f.isEmpty ? 0 : f.reduce(math.max);
      }
      final fa = fm(a.doc), fb = fm(b.doc);
      if ((fa - fb).abs() > 0.02 * math.max(fa, fb) + 1e-6) {
        w.add(('${tr('Avance')}: A ${_f(fa)} · B ${_f(fb)} ${Units.sym(_inch ? 'in/min' : 'mm/min')}', null, null));
      }
    }
    // El aviso de centrado va el último: el de escala no debe quedar oculto tras él.
    if (_autoMoved && _centered && (_dx.abs() + _dy.abs() + _dz.abs()) * _uk >= 0.005) {
      final u = _unitName();
      final d = _kind == CompareKind.plan
          ? '(${fmtNum(_dx * _uk, d: _inch ? 3 : 2)}, ${fmtNum(_dy * _uk, d: _inch ? 3 : 2)})$u'
          : '(${fmtNum(_dx * _uk, d: _inch ? 3 : 2)}, ${fmtNum(_dy * _uk, d: _inch ? 3 : 2)}, ${fmtNum(_dz * _uk, d: _inch ? 3 : 2)})$u';
      w.add((
        tr('B se ha movido {d} para centrarla sobre A.', {'d': d}),
        tr('Deshacer'),
        () {
          _autoAlign = false;
          _centered = false;
          _autoMoved = false;
          _recompute();
        },
      ));
    }
    return w;
  }

  /// Si los dos planos declaran unidades distintas, B se escala sola.
  void _autoScale() {
    _scaleB = 1;
    if (!_noAutoScale &&
        ((_kind == CompareKind.plan && _a!.kind == CompareKind.plan) ||
            (_a!.doc is PointCloudDocument && _b!.doc is PointCloudDocument))) {
      final ma = _mmOf(_a!.doc), mb = _mmOf(_b!.doc);
      if (ma != null && mb != null && ma != mb) _scaleB = mb / ma;
    }
  }

  void _swap() {
    final t = _pa;
    _pa = _pb;
    _pb = t;
    final a = _a, b = _b;
    // Nubes en unidades distintas: el muestreo de B depende de cuál sea A, se hace de nuevo.
    if (a == null || b == null || _ks != 1) {
      _load();
      return;
    }
    _a = b;
    _b = a;
    final k = _scaleB;
    _autoScale();
    if (_scaleB == 1 && k != 1 && !_noAutoScale) _scaleB = 1 / k;
    if (_center != null) _reframe();
    _center = null;
    _recompute();
  }

  void _focusZone(Zone z, int n) {
    Navigator.of(context).maybePop();
    final m0 = ScaffoldMessenger.maybeOf(context);
    m0?.hideCurrentSnackBar();
    m0?.showSnackBar(SnackBar(duration: const Duration(milliseconds: 1600), behavior: SnackBarBehavior.floating, margin: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.sizeOf(context).height * 0.5), content: Text(tr(z.side == 1 ? 'Zona {n} · solo en A' : 'Zona {n} · solo en B', {'n': n}))));
    final sz = MediaQuery.sizeOf(context);
    final m = math.min(sz.width, sz.height);
    double zoom;
    if (_kind == CompareKind.plan) {
      final (ax0, ay0, ax1, ay1) = _sa!.box;
      final (bx0, by0, bx1, by1) = _sbShift!.box;
      final bw = math.max(ax1, bx1) - math.min(ax0, bx0),
          bh = math.max(ay1, by1) - math.min(ay0, by0);
      final fit = math.min(sz.width / bw, sz.height / bh) * 0.8;
      zoom = m / (math.max(z.size, bw * 0.002) * 3) / fit;
    } else {
      final mn = [
        for (var i = 0; i < 3; i++) math.min(_ca!.min[i], _cbShift!.min[i]),
      ];
      final mx = [
        for (var i = 0; i < 3; i++) math.max(_ca!.max[i], _cbShift!.max[i]),
      ];
      final radius =
          0.5 *
          math.sqrt(
            math.pow(mx[0] - mn[0], 2) +
                math.pow(mx[1] - mn[1], 2) +
                math.pow(mx[2] - mn[2], 2),
          );
      zoom = 0.4 / (math.max(z.size, radius * 0.01) * 1.5) * radius / 0.42;
      // Una zona en la mitad baja de la pieza se mira desde abajo; si no, desde arriba.
      if (z.center.length > 2 && z.center[2] < (mn[2] + mx[2]) / 2) {
        _pitch = 2.6;
      } else if (_pitch > 1.6) {
        _pitch = 1.0;
      }
    }
    setState(() {
      _center = z.center;
      _pan = Offset.zero;
      _zoom = zoom.clamp(1.0, 200.0);
    });
  }

  final _hdr = GlobalKey();
  double _hdrH = 0;

  @override
  Widget build(BuildContext context) {
    final a = _a, b = _b;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final h =
          (_hdr.currentContext?.findRenderObject() as RenderBox?)
              ?.size
              .height ??
          0;
      final top = MediaQuery.paddingOf(context).top + 8;
      if (mounted && (h + top - _hdrH).abs() > 1) {
        setState(() => _hdrH = h + top);
}
    });
    return Scaffold(
      backgroundColor: DT.ink,
      body: Stack(
        children: [
          Positioned.fill(
            child: _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _error!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: DT.muted),
                          ),
                          const SizedBox(height: 16),
                          FilledButton(
                            onPressed: () async {
                              final r = await pickPaths();
                              if (r.isEmpty || !mounted) return;
                              if (_bad == _pa) {
                                _pa = r.first;
                              } else {
                                _pb = r.first;
                              }
                              _load();
                            },
                            child: Text(tr('Elegir otro archivo')),
                          ),
                        ],
                      ),
                    ),
                  )
                : (a == null || b == null
                      ? const SizedBox()
                      : Padding(
                          padding: EdgeInsets.only(
                            right:
                                (MediaQuery.orientationOf(context) ==
                                        Orientation.landscape
                                    ? 112.0
                                    : 64.0) -
                                8,
                          ),
                          child: RepaintBoundary(
                            key: _shot,
                            child: ColoredBox(
                              color: DT.ink,
                              child: Stack(
                                children: [
                                  Positioned.fill(child: _canvas(a, b)),
                                  Positioned(
                                    left: 10,
                                    bottom: 14,
                                    right: 14,
                                    child: _legend(a.name, b.name),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        )),
          ),
          SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                8,
                8,
                a != null && b != null
                    ? (MediaQuery.orientationOf(context) ==
                              Orientation.landscape
                          ? 112.0
                          : 64.0)
                    : 8,
                8,
              ),
              child: Align(
                alignment: Alignment.topLeft,
                child: Column(
                  key: _hdr,
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Glass(
                      padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
                      child: Row(
                        children: [
                          ToolButton(
                            icon: Icons.arrow_back_rounded,
                            tooltip: tr('Atrás'),
                            onTap: () => Navigator.of(context).maybePop(),
                          ),
                          Expanded(
                            child: _nameChip(
                              'A',
                              _colA,
                              a?.name ?? _pa.split('/').last,
                            ),
                          ),
                          ToolButton(
                            icon: Icons.swap_horiz_rounded,
                            tooltip: tr('Intercambiar A y B'),
                            onTap: _swap,
                          ),
                          Expanded(
                            child: _nameChip(
                              'B',
                              _colB,
                              b?.name ?? _pb.split('/').last,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (a != null && b != null || _busy)
                      Glass(
                        radius: 14,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_busy)
                              const Padding(
                                padding: EdgeInsets.only(right: 8),
                                child: SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              ),
                            Flexible(
                              child: Text(
                                _busy ? tr('Comparando…') : _summary,
                                style: const TextStyle(fontSize: 13),
                              ),
                            ),
                          ],
                        ),
                      ),
                    for (final w in _warns.take(_warnShown))
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Glass(
                          radius: 14,
                          padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.warning_amber_rounded,
                                size: 16,
                                color: DT.orangeSoft,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  w.$1,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: DT.orangeSoft,
                                  ),
                                ),
                              ),
                              if (w.$2 != null)
                                TextButton(
                                  onPressed: w.$3,
                                  child: Text(
                                    w.$2!,
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    if (_warns.length > _warnShown)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: ActionChip(
                          avatar: const Icon(Icons.warning_amber_rounded, size: 16, color: DT.orangeSoft),
                          label: Text(tr('+{n} avisos más', {'n': _warns.length - _warnShown}), style: const TextStyle(fontSize: 12, color: DT.orangeSoft)),
                          onPressed: _warnsSheet,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (a != null && b != null)
            Positioned(
              right: 8,
              top: 0,
              bottom: 0,
              child: SafeArea(
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height - 80,
                    ),
                    child: _rail(),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Nombres completos y resumen: salen también en la imagen que se comparte.
  Widget _legend(String an, String bn) {
    Widget row(String t, Color c, String n) => Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: [
          Container(
            width: 14,
            height: 14,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: c,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              t,
              textScaler: TextScaler.noScaling,
              style: const TextStyle(
                color: DT.ink,
                fontWeight: FontWeight.w800,
                fontSize: 10,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _mid(n, 30),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: DT.muted),
            ),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        row('A', _colA, an),
        row('B', _colB, bn),
        if (!_busy && _sharing)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              _summary,
              style: const TextStyle(fontSize: 11, color: DT.muted),
            ),
          ),
      ],
    );
  }

  Widget _nameChip(String tag, Color c, String name) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: Row(
      children: [
        Container(
          width: 20,
          height: 20,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: c,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            tag,
            textScaler: TextScaler.noScaling,
            style: const TextStyle(
              color: DT.ink,
              fontWeight: FontWeight.w800,
              fontSize: 12,
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            _mid(name, 12),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    ),
  );

  final _shot = GlobalKey();

  /// Comparte la vista actual como imagen.
  Future<void> _shareShot() async {
    try {
      final b =
          _shot.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (b == null) return;
      setState(() => _sharing = true);
      await WidgetsBinding.instance.endOfFrame;
      final img =
          await (_shot.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage(pixelRatio: 2);
      if (mounted) setState(() => _sharing = false);
      final png = (await img.toByteData(
        format: ui.ImageByteFormat.png,
      ))!.buffer.asUint8List();
      await const MethodChannel('dovexa/intent').invokeMethod<void>('share', {
        'name': 'comparacion.png',
        'mime': 'image/png',
        'bytes': png,
      });
    } catch (e) {
      if (kDebugMode) debugPrint(e.toString());
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(tr('No se pudo compartir'))));
}
    }
  }

  Widget _rail() {
    final can = _kind != null;
    final diffMode = can && _d2 != null || _d3 != null;
    return Glass(
      radius: 26,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
      child: Wrap(
        direction: Axis.vertical,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ToolButton(
            icon: Icons.layers_rounded,
            tooltip: can
                ? tr('Superposición')
                : tr('Superposición: solo entre archivos del mismo tipo'),
            active: _mode == _Mode.overlay,
            onTap: () => can ? setState(() => _mode = _Mode.overlay) : _why(),
          ),
          ToolButton(
            icon: Icons.vertical_split_rounded,
            tooltip: tr('Lado a lado'),
            active: _mode == _Mode.side,
            onTap: () => setState(() => _mode = _Mode.side),
          ),
          ToolButton(
            icon: Icons.compare_rounded,
            tooltip: can
                ? tr('Cortina')
                : tr('Cortina: solo entre archivos del mismo tipo'),
            active: _mode == _Mode.curtain,
            onTap: () => can ? setState(() => _mode = _Mode.curtain) : _why(),
          ),
          const _Div(),
          ToolButton(
            icon: Icons.format_list_bulleted_rounded,
            tooltip: tr('Zonas con diferencias'),
            onTap: diffMode ? _zonesSheet : _why,
          ),
          ToolButton(
            icon: Icons.table_rows_rounded,
            tooltip: tr('Resumen'),
            onTap: _tableSheet,
          ),
          ToolButton(
            icon: Icons.tune_rounded,
            tooltip: tr('Tolerancia y alineación'),
            onTap: can ? _tuneSheet : _why,
          ),
          ToolButton(
            icon: Icons.ios_share_rounded,
            tooltip: tr('Compartir'),
            onTap: _shareShot,
          ),
          Visibility(
            visible: _mode == _Mode.overlay && can,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: ToolButton(
              icon: Icons.visibility_off_outlined,
              tooltip: tr('Solo diferencias'),
              active: _onlyDiff,
              onTap: () => setState(() => _onlyDiff = !_onlyDiff),
            ),
          ),
        ],
      ),
    );
  }

  void _why() {
    final m = _kind == null
        ? tr(
            'La diferencia solo tiene sentido entre dos archivos del mismo tipo (dos planos o dos piezas). Aquí puedes verlos juntos y comparar la tabla.',
          )
        : tr('No hay diferencias que mostrar.');
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  // ---- Paneles
  /// Coordenada de una zona en el archivo: las de B se miden ya escaladas y colocadas sobre A.
  double _zoneC(Zone z, int i) {
    final o = i == 0 ? _ox : (i == 1 ? _oy : _oz), d = i == 0 ? _dx : (i == 1 ? _dy : _dz);
    final c = z.center[i] + o;
    if (z.side != 2) return c;
    return (c - d) / _scaleB;
  }

  /// Las coordenadas de una zona de B están en las unidades de B.
  bool _bOwnUnit(Zone z) => z.side == 2 && _luOf(_b!.doc) != null;
  double _zk(Zone z) => _bOwnUnit(z) ? _ukOfDoc(_b!.doc) : _uk;

  void _zonesSheet() {
    final zs = _d2?.zones ?? _d3?.zones ?? const <Zone>[];
    final unit = _unitName();
    dovexaSheet(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tr('Zonas con diferencias'),
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          if (zs.isEmpty)
            Text(
              tr('Sin diferencias fuera de la tolerancia.'),
              style: const TextStyle(color: DT.muted),
            ),
          if (zs.length > 40)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                tr('Se muestran las 40 mayores de {n} zonas.', {
                  'n': zs.length,
                }),
                style: const TextStyle(color: DT.muted, fontSize: 12),
              ),
            ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (var i = 0; i < math.min(zs.length, 40); i++)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      radius: 14,
                      backgroundColor: zs[i].side == 1 ? _colA : _colB,
                      child: Text(
                        zs[i].side == 1 ? 'A' : 'B',
                        style: const TextStyle(
                          color: DT.ink,
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    title: Text(
                      tr(
                        zs[i].side == 1
                            ? 'Zona {n} · solo en A'
                            : 'Zona {n} · solo en B',
                        {'n': i + 1},
                      ),
                    ),
                    subtitle: Text(
                      [
                        if (zs[i].size >= 1e-6) '≈ ${fmtNum(zs[i].size * _uk, d: zs[i].size * _uk < 0.1 ? 4 : 2)}$unit',
                        'X ${fmtNum(_zoneC(zs[i], 0) * _zk(zs[i]), d: _inch ? 3 : 2)} · Y ${fmtNum(_zoneC(zs[i], 1) * _zk(zs[i]), d: _inch ? 3 : 2)}${_d3 != null ? ' · Z ${fmtNum(_zoneC(zs[i], 2) * _zk(zs[i]), d: _inch ? 3 : 2)}' : ''}${unit.isEmpty ? '' : ' ${_bOwnUnit(zs[i]) ? _unitNameOf(_b!.doc).trim() : unit.trim()}'}',
                      ].join('  ·  '),
                    ),
                    onTap: () => _focusZone(zs[i], i + 1),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Archivos en mm (STL, G-code…): en región imperial se muestran en pulgadas, como en el visor.
  bool get _inch {
    final d = _a?.doc;
    if (d is DrawingDocument || (d is PointCloudDocument && _luOf(d) != null)) {
      final s = _dispOf(d!);
      return s != null && s.mmPerUnit > 20 && s.mmPerUnit < 1000; // pulgadas y pies: más decimales
    }
    return Units.isImperial && (d is ToolpathDocument || d is ModelDocument || d is PointCloudDocument);
  }

  double get _uk {
    final d = _a?.doc;
    if (d is DrawingDocument || (d is PointCloudDocument && _luOf(d) != null)) return _ukOfDoc(d!);
    return _inch ? 1 / 25.4 : 1;
  }
  /// Avance: 1 decimal en pulgadas, como el visor.
  String _f(double mm) => fmtNum(mm * _uk, d: _inch ? 1 : 0);
  String _u(double mm, {int d = 0}) => fmtNum(mm * _uk, d: _inch && d < 2 ? d + 2 : d);

  String _unitName() {
    final d = _a?.doc;
    if (d is PointCloudDocument && _luOf(d) != null) return _unitNameOf(d);
    if (d is ToolpathDocument || d is ModelDocument || d is PointCloudDocument) return ' ${_inch ? Units.sym('in') : Units.sym('mm')}';
    if (d is DrawingDocument) return _unitNameOf(d);
    return '';
  }

  void _tuneSheet() {
    final k = _kind!;
    final diagA = k == CompareKind.plan
        ? _boxDiag(_a!.segs!.fitBox)
        : _a!.cloud!.diag;
    final diagB = k == CompareKind.plan
        ? _boxDiag(_b!.segs!.fitBox)
        : _b!.cloud!.diag;
    final hint = _scaleB != 1 ? null : unitHint(diagA, diagB);
    dovexaSheet(
      context,
      StatefulBuilder(
        builder: (ctx, set) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr('Tolerancia y alineación'),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            Text(
              tr('Tolerancia: {t} % del tamaño', {
                't': fmtNum(_tolFrac * 100, d: 2),
              }),
              style: const TextStyle(color: DT.muted),
            ),
            Slider(
              min: 0.0002,
              max: 0.02,
              value: _tolFrac.clamp(0.0002, 0.02),
              semanticFormatterCallback: (v) => '${fmtNum(v * 100, d: 2)} %',
              onChanged: (v) => set(() => _tolFrac = v),
              onChangeEnd: (_) => _recompute(),
            ),
            if (_d3 != null &&
                _d3!.tol > math.max(_ca!.diag, _cb!.diag) * _tolFrac * 1.01)
              Text(
                tr(
                  'Por debajo de {t} no se distingue de la precisión del muestreo.',
                  {'t': '${fmtNum(_d3!.floorTol * _uk, d: 3)}${_unitName()}'},
                ),
                style: const TextStyle(color: DT.orangeSoft, fontSize: 12),
              ),
            const SizedBox(height: 10),
            Text(tr('Alineación'), style: const TextStyle(color: DT.muted)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: Text(tr('Origen común')),
                  selected: !_centered,
                  onSelected: (_) {
                    set(() {});
                    _autoAlign = false;
                    _centered = false;
                    _recompute();
                  },
                ),
                ChoiceChip(
                  label: Text(tr('Centrar cajas')),
                  selected: _centered,
                  onSelected: (_) {
                    set(() {});
                    _autoAlign = false;
                    _centered = true;
                    _recompute();
                  },
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              _centered
                  ? tr(
                      'B se ha movido {d} para centrarla sobre A. No cambia su tamaño.',
                      {
                        'd': k == CompareKind.plan
                            ? '(${fmtNum(_dx * _uk, d: _inch ? 3 : 2)}, ${fmtNum(_dy * _uk, d: _inch ? 3 : 2)})${_unitName()}'
                            : '(${fmtNum(_dx * _uk, d: _inch ? 3 : 2)}, ${fmtNum(_dy * _uk, d: _inch ? 3 : 2)}, ${fmtNum(_dz * _uk, d: _inch ? 3 : 2)})${_unitName()}',
                      },
                    )
                  : tr('Cada archivo se queda donde lo guardó su autor.'),
              style: const TextStyle(color: DT.muted, fontSize: 12),
            ),
            if (hint != null) ...[
              const SizedBox(height: 10),
              Text(
                tr(
                  'Los tamaños están en proporción {f}: ¿unidades distintas?',
                  {'f': fmtNum(hint)},
                ),
                style: const TextStyle(color: DT.orangeSoft, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
    );
  }

  double _boxDiag((double, double, double, double) b) =>
      math.sqrt(math.pow(b.$3 - b.$1, 2) + math.pow(b.$4 - b.$2, 2));

  void _tableSheet() {
    final rows = _rows();
    dovexaSheet(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tr('Resumen'),
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              const Expanded(flex: 5, child: SizedBox()),
              Expanded(
                flex: 4,
                child: Text(
                  'A',
                  textAlign: TextAlign.right,
                  style: TextStyle(color: _colA, fontWeight: FontWeight.w800),
                ),
              ),
              Expanded(
                flex: 4,
                child: Text(
                  'B',
                  textAlign: TextAlign.right,
                  style: TextStyle(color: _colB, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          const Divider(height: 12, color: DT.border),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final r in rows)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 5,
                          child: Text(
                            r.$1,
                            style: const TextStyle(
                              color: DT.muted,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 4,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 10),
                            child: Text(
                              r.$2,
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                fontWeight: r.$2 == r.$3
                                    ? FontWeight.w400
                                    : FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 4,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 10),
                            child: Text(
                              r.$3,
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                fontWeight: r.$2 == r.$3
                                    ? FontWeight.w400
                                    : FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (_kind == null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                tr('Solo se comparan las cifras que los dos archivos tienen.'),
                style: const TextStyle(color: DT.muted, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  String _ar(double v) => fmtNum(v, d: v < 1 ? 3 : 1);

  String _size(List<double> mn, List<double> mx, [int d = 2, double k = 1]) => [
    for (var i = 0; i < mn.length; i++) fmtNum((mx[i] - mn[i]) * k * _uk, d: _inch ? d + 1 : d),
  ].join(' × ');

  List<(String, String, String)> _rows() {
    final a = _a!, b = _b!;
    final rows = <(String, String, String)>[];
    void row(String l, Object? x, Object? y) {
      if (x == null || y == null) return;
      String f(Object o) => o is int ? Units.fmt(o.toDouble(), d: 0) : '$o';
      rows.add((l, f(x), f(y)));
    }

    if (a.kind == b.kind && a.kind == CompareKind.plan) {
      final u = _unitName();
      final da = a.doc as DrawingDocument, db = b.doc as DrawingDocument;
      row(tr('Trazos'), a.segs!.count, b.segs!.count);
      row(tr('Capas con trazos'), a.segs!.layers, b.segs!.layers);
      final (ax0, ay0, ax1, ay1) = a.segs!.box;
      final (bx0, by0, bx1, by1) = b.segs!.box;
      row(
        tr('Extensión'),
        '${_size([ax0, ay0], [ax1, ay1])}$u',
        '${_size([bx0, by0], [bx1, by1], 2, _ukOfDoc(db) / _uk)}${_unitNameOf(db)}',
      );
      row(tr('Textos'), da.texts.length, db.texts.length);
      row(tr('Rellenos'), a.segs!.fills.length, b.segs!.fills.length);
      row(
        tr('Unidad declarada'),
        _luOf(da)?.symbol ?? tr('sin unidad'),
        _luOf(db)?.symbol ?? tr('sin unidad'),
      );
      if (_d2 != null) {
        row('${tr('Solo en A')} (${tr('Trazos')})', _d2!.aCount, '–');
        row('${tr('Solo en B')} (${tr('Trazos')})', '–', _d2!.bCount);
      }
    } else if (a.kind == b.kind && a.kind == CompareKind.solid) {
      row(tr('Triángulos'), a.cloud!.triangles, b.cloud!.triangles);
      final ma = a.cloud!.min,
          xa = a.cloud!.max,
          mb = b.cloud!.min,
          xb = b.cloud!.max;
      row(tr('Caja'), '${_size(ma, xa)}${_unitName()}', '${_size(mb, xb, 2, _scaleB)}${_unitName()}');
      row(
        tr('Superficie'),
        a.cloud!.area > 0 ? '${_ar(a.cloud!.area * _uk * _uk)}${_unitName()}²' : null,
        b.cloud!.area > 0 ? '${_ar(b.cloud!.area * _scaleB * _scaleB * _uk * _uk)}${_unitName()}²' : null,
      );
      final da = a.doc, db = b.doc;
      if (da is ModelDocument && db is ModelDocument) {
        row(tr('Piezas'), da.scene.parts.length, db.scene.parts.length);
}
      if (_d3 != null) {
        row(
          tr('Solo en A'),
          '${fmtNum(100 * _d3!.aCount / math.max(1, _ca!.count))} %',
          '–',
        );
        row(
          tr('Solo en B'),
          '–',
          '${fmtNum(100 * _d3!.bCount / math.max(1, _cb!.count))} %',
        );
      }
    } else if (a.kind == b.kind && a.kind == CompareKind.path) {
      final ta = (a.doc as ToolpathDocument).toolpath,
          tb = (b.doc as ToolpathDocument).toolpath;
      String t(double? s) => s == null
          ? '–'
          : s < 60
              ? '${s.round()} s'
              : s < 3600
                  ? '${(s / 60).floor()} min ${(s % 60).round()} s'
                  : '${(s / 3600).floor()} h ${((s % 3600) / 60).round()} min';
      row(tr('Tiempo'), t(ta.summary.seconds), t(tb.summary.seconds));
      row(tr('Capas'), ta.layerCount, tb.layerCount);
      final sa = ta.bounds, sb = tb.bounds;
      row(tr('Caja'), '${_size(sa.min, sa.max)}${_unitName()}', '${_size(sb.min, sb.max)}${_unitName()}');
      if (_d2 != null) {
        row('${tr('Solo en A')} (${tr('Trazos')})', _d2!.aCount, '–');
        row('${tr('Solo en B')} (${tr('Trazos')})', '–', _d2!.bCount);
      }
      if (ta.isFdm && tb.isFdm) {
        row(
          tr('Material'),
          Units.mass(ta.summary.totalGrams),
          Units.mass(tb.summary.totalGrams),
        );
        row(tr('Retracciones'), ta.summary.retractions, tb.summary.retractions);
      }
      final ca = ta.stats.cnc, cb = tb.stats.cnc;
      if (ca != null && cb != null) {
        String tl(CncStats c) => c.tools.map((t) => 'T${t.number}${t.comment == null || t.comment!.isEmpty ? '' : ' ${t.comment}'}').join(', ');
        row(tr('Herramientas'), tl(ca).isEmpty ? '0' : tl(ca), tl(cb).isEmpty ? '0' : tl(cb));
        row(
          tr('Corte'),
          '${_u(ca.cutMm)} ${Units.sym(_inch ? 'in' : 'mm')}',
          '${_u(cb.cutMm)} ${Units.sym(_inch ? 'in' : 'mm')}',
        );
        row(
          tr('Rápidos'),
          '${_u(ca.rapidMm)} ${Units.sym(_inch ? 'in' : 'mm')}',
          '${_u(cb.rapidMm)} ${Units.sym(_inch ? 'in' : 'mm')}',
        );
        row(
          tr('Profundidad'),
          '${_u(sa.min[2], d: _inch ? 3 : 2)} ${Units.sym(_inch ? 'in' : 'mm')}',
          '${_u(sb.min[2], d: _inch ? 3 : 2)} ${Units.sym(_inch ? 'in' : 'mm')}',
        );
        double fmax(Toolpath t) => t.feed.isEmpty ? 0 : t.feed.reduce(math.max);
        row(
          tr('Avance'),
          '${_f(fmax(ta))} ${Units.sym(_inch ? 'in/min' : 'mm/min')}',
          '${_f(fmax(tb))} ${Units.sym(_inch ? 'in/min' : 'mm/min')}',
        );
        String sp(CncStats c) => c.spindleMin == c.spindleMax
            ? fmtNum(c.spindleMax, d: 0)
            : '${fmtNum(c.spindleMin, d: 0)}–${fmtNum(c.spindleMax, d: 0)}';
        row(tr('Husillo'), sp(ca), sp(cb));
      }
    } else {
      String kindName(CompareKind k) => switch (k) {
        CompareKind.plan => tr('Plano 2D'),
        CompareKind.solid => tr('Pieza 3D'),
        CompareKind.path => tr('Trayectoria'),
      };
      row(tr('Tipo'), kindName(a.kind), kindName(b.kind));
    }
    return rows;
  }

  String _unitNameOf(Document d) {
    final u = _dispOf(d);
    return u == null ? '' : ' ${u.symbol}';
  }

  // ---- Lienzo
  Widget _canvas(_Side a, _Side b) {
    final mode = _kind == null ? _Mode.side : _mode;
    return LayoutBuilder(
      builder: (context, c) {
        final size = Size(c.maxWidth, c.maxHeight);
        final side = mode == _Mode.side;
        final horizontal = size.width > size.height;
        Widget view(int which, Size s) => CustomPaint(
          size: s,
          painter: _ComparePainter(this, which, mode, s),
        );
        Widget body;
        if (side) {
          final panelA = SizedBox(
            child: _frame(
              'A',
              _colA,
              LayoutBuilder(
                builder: (_, cc) => Padding(
                  padding: EdgeInsets.only(top: _hdrH + 4),
                  child: view(0, Size(cc.maxWidth, cc.maxHeight - _hdrH - 4)),
                ),
              ),
            ),
          );
          final panelB = SizedBox(
            child: _frame(
              'B',
              _colB,
              LayoutBuilder(
                builder: (_, cc) => Padding(
                  // Mismo hueco que en A: si no, cada lado se encuadra con un alto distinto y a otra escala.
                  padding: EdgeInsets.only(top: _hdrH + 4),
                  child: view(1, Size(cc.maxWidth, cc.maxHeight - _hdrH - 4)),
                ),
              ),
            ),
          );
          body = horizontal
              ? Row(
                  children: [
                    Expanded(child: panelA),
                    Expanded(child: panelB),
                  ],
                )
              : Column(
                  children: [
                    Expanded(child: panelA),
                    Expanded(child: panelB),
                  ],
                );
        } else {
          body = Stack(
            children: [
              Positioned.fill(child: view(0, size)),
              if (mode == _Mode.curtain)
                Positioned(
                  left: _split * size.width - 22,
                  top: 0,
                  bottom: 0,
                  width: 44,
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onHorizontalDragUpdate: (d) => setState(
                      () => _split = (_split + d.delta.dx / size.width).clamp(
                        0.05,
                        0.95,
                      ),
                    ),
                    child: Center(
                      child: Stack(
                        alignment: Alignment.center,
                        clipBehavior: Clip.none,
                        children: [
                          Container(width: 3, color: Colors.white),
                          Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: DT.orange,
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white, width: 2),
                            ),
                            child: const Icon(Icons.swap_horiz_rounded, size: 20, color: DT.ink),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          );
        }
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTap: () => setState(() {
            _zoom = 1;
            _pan = Offset.zero;
            _center = null;
          }),
          onScaleStart: (d) {
            _g = (_zoom, _pan);
            _f0 = d.localFocalPoint - Offset(size.width / 2, size.height / 2);
          },
          onScaleUpdate: (d) => setState(() {
            if (d.pointerCount >= 2) {
              // El punto bajo los dedos se queda bajo los dedos.
              final z = (_g.$1 * d.scale).clamp(0.2, 200.0);
              final f =
                  d.localFocalPoint - Offset(size.width / 2, size.height / 2);
              _pan = f - (_f0 - _g.$2) * (z / _g.$1);
              _zoom = z;
            } else if (_mode == _Mode.side &&
                    (_a!.kind != CompareKind.plan ||
                        _b!.kind != CompareKind.plan) ||
                _kind != CompareKind.plan) {
              _yaw += d.focalPointDelta.dx * 0.008;
              // Como en el visor: arrastrar hacia abajo sube la cámara. 0 = desde arriba, 1,55 = de lado, π = desde abajo.
              _pitch = (_pitch - d.focalPointDelta.dy * 0.008).clamp(
                0.0,
                3.1,
              );
            } else {
              _pan += d.focalPointDelta;
            }
          }),
          child: body,
        );
      },
    );
  }

  (double, Offset) _g = (1, Offset.zero);
  Offset _f0 = Offset.zero;

  Widget _frame(String tag, Color c, Widget child) => Stack(
    children: [
      Positioned.fill(child: child),
      Positioned.fill(
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: c.withValues(alpha: 0.5), width: 1.5),
            ),
          ),
        ),
      ),
    ],
  );

  // ---- Preparación de dibujo
  _Pts _pathLines(Toolpath t) {
    final ls = t.paths;
    final v = ls.vertices;
    final n = ls.vertexCount ~/ 2;
    final take = math.min(n, 150000);
    final xyz = Float32List(take * 6);
    final col = Uint32List(take * 2);
    for (var k = 0; k < take; k++) {
      final s = (k * n ~/ take);
      for (var e = 0; e < 2; e++) {
        final i = (s * 2 + e) * 6;
        xyz.setRange((k * 2 + e) * 3, (k * 2 + e) * 3 + 3, v, i);
        int f(double x) => (x.clamp(0.0, 1.0) * 255).round();
        col[k * 2 + e] = (f(v[i + 3]) << 16) | (f(v[i + 4]) << 8) | f(v[i + 5]);
      }
    }
    return _Pts(xyz, col, true);
  }
}

Future<Diff> _runPlan(Segs a, Segs b, double tol) =>
    Isolate.run(() => diffPlans(a, b, tol));
Future<Diff3> _runSolid(Cloud3 a, Cloud3 b, double tol) =>
    Isolate.run(() => diffSolids(a, b, tol));
Future<Cloud3> _runSample(Document d, List<double> ref) =>
    d is ModelDocument ? _sampleMesh(solidSource(d)) : _sampleOther(d, ref);
// Funciones aparte: cada cierre solo captura lo suyo (si compartieran contexto, el documento viajaría al otro hilo).
Future<Cloud3> _sampleMesh(SolidSrc src) => Isolate.run(() => sampleSource(src));
Future<Cloud3> _sampleOther(Document d, List<double> ref) =>
    Isolate.run(() => sampleSolid(d, ref: ref));

class _Div extends StatelessWidget {
  const _Div();
  @override
  Widget build(BuildContext context) => Container(
    width: 28,
    height: 1,
    margin: const EdgeInsets.symmetric(vertical: 4),
    color: DT.border,
  );
}

/// Dibuja un lado (0 = A, 1 = B) o, en superposición, los dos a la vez.
class _ComparePainter extends CustomPainter {
  _ComparePainter(this.s, this.which, this.mode, this.size)
    : super(repaint: null);
  final _ComparePageState s;
  final int which;
  final _Mode mode;
  final Size size;

  // Cajas de lo que se encuadra: la pieza propia, o la unión en superposición y cortina.
  Segs _segsOf(_Side x) => s._sa != null && s._kind != null
      ? (which == 0 ? s._sa! : s._sbShift!)
      : x.segs!;
  Cloud3 _cloudOf(_Side x) => s._ca != null && s._kind == CompareKind.solid
      ? (which == 0 ? s._ca! : s._cbShift!)
      : x.cloud!;

  (List<double>, List<double>) _box(_Side x, [Cloud3? c, Segs? sg]) {
    if (x.kind == CompareKind.plan || x.segs != null && mode != _Mode.side) {
      final (a, b, c2, d) = (sg ?? _segsOf(x)).fitBox;
      return ([a, b, 0], [c2, d, 0]);
    }
    if (x.kind == CompareKind.solid) {
      return ((c ?? _cloudOf(x)).min, (c ?? _cloudOf(x)).max);
}
    return x.lines3!.box;
  }

  @override
  void paint(Canvas canvas, Size sz) {
    final a = s._a!, b = s._b!;
    canvas.save();
    canvas.clipRect(Offset.zero & sz);
    final shared = mode != _Mode.side;
    final x = which == 0 ? a : b;
    var (mn, mx) = shared
        ? (a.segs != null
              ? _union(_box(a), _box(b, null, s._sbShift))
              : _union(_box(a), _box(b, s._cbShift)))
        : _box(x);
    if (x.kind == CompareKind.plan && !shared || a.segs != null && shared) {
      _paintPlan(canvas, sz, mn, mx, x, shared);
    } else {
      // Lado a lado: cada pieza centrada en lo suyo, pero las dos a la misma escala (radio de la mayor).
      double? rad;
      if (!shared && a.kind == b.kind && a.kind != CompareKind.plan) {
        final solid = a.kind == CompareKind.solid;
        final (a0, a1) = solid ? (s._ca!.min, s._ca!.max) : a.lines3!.box;
        final (b0, b1) = solid ? (s._cbShift!.min, s._cbShift!.max) : b.lines3!.box;
        double dg(List<double> p, List<double> q) => 0.5 * math.sqrt(math.pow(q[0] - p[0], 2) + math.pow(q[1] - p[1], 2) + math.pow(q[2] - p[2], 2));
        rad = math.max(dg(a0, a1), dg(b0, b1));
      }
      _paint3(canvas, sz, mn, mx, x, rad);
    }
    canvas.restore();
    // Etiqueta de lado
    if (mode == _Mode.curtain) {
      _label(canvas, 'A', _colA, Offset(12, sz.height / 2 - 11));
      _label(canvas, 'B', _colB, Offset(sz.width - 34, sz.height / 2 - 11));
    }
  }

  void _label(Canvas c, String t, Color col, Offset o) {
    final p = TextPainter(
      text: TextSpan(
        text: t,
        style: TextStyle(color: col, fontWeight: FontWeight.w800, fontSize: 18),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    p.paint(c, o);
  }

  (List<double>, List<double>) _union(
    (List<double>, List<double>) p,
    (List<double>, List<double>) q,
  ) => (
    [for (var i = 0; i < 3; i++) math.min(p.$1[i], q.$1[i])],
    [for (var i = 0; i < 3; i++) math.max(p.$2[i], q.$2[i])],
  );

  // ---- 2D
  void _paintPlan(
    Canvas canvas,
    Size sz,
    List<double> mn,
    List<double> mx,
    _Side x,
    bool shared,
  ) {
    final bw = math.max(mx[0] - mn[0], 1e-12),
        bh = math.max(mx[1] - mn[1], 1e-12);
    final k = math.min(sz.width / bw, sz.height / bh) * 0.8 * s._zoom;
    final ctr = s._center ?? [(mn[0] + mx[0]) / 2, (mn[1] + mx[1]) / 2];
    final sw = 1.4 / k;

    void withCam(void Function() f) {
      canvas.save();
      canvas.translate(sz.width / 2 + s._pan.dx, sz.height / 2 + s._pan.dy);
      canvas.scale(k, -k);
      canvas.translate(-ctr[0], -ctr[1]);
      f();
      canvas.restore();
    }

    // Zona visible en coordenadas del dibujo, para no maquetar rótulos fuera de pantalla.
    final vx0 = ctr[0] + (-sz.width / 2 - s._pan.dx) / k,
        vx1 = ctr[0] + (sz.width / 2 - s._pan.dx) / k;
    final vy1 = ctr[1] + (sz.height / 2 + s._pan.dy) / k,
        vy0 = ctr[1] - (sz.height / 2 - s._pan.dy) / k;

    void drawFills(Segs sg, Uint8List? flag, Color? diff, double alpha) {
      for (var i = 0; i < sg.fills.length; i++) {
        final f = sg.fills[i];
        final isDiff = flag != null && i < flag.length && flag[i] == 1;
        if (diff != null ? !isDiff : isDiff) continue;
        final path = _fillPath(f);
        if (diff != null) {
          canvas.drawPath(path, Paint()..color = diff.withValues(alpha: 0.5));
          canvas.drawPath(
            path,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = sw * 2.4
              ..color = diff,
          );
        } else {
          canvas.drawPath(
            path,
            Paint()
              ..color = Color(0xFF000000 | _lift(f.color)).withValues(
                alpha: alpha * f.alpha / 255 * (alpha < 1 ? 1 : 0.9),
              ),
          );
        }
      }
    }

    void drawTexts(Segs sg, Uint8List? flag, Color? diff, double alpha) {
      for (var i = 0; i < sg.texts.length; i++) {
        final t = sg.texts[i];
        final isDiff = flag != null && i < flag.length && flag[i] == 1;
        if (diff != null ? !isDiff : isDiff) continue;
        if (t.h * k < 3 ||
            t.x < vx0 - t.h * 40 ||
            t.x > vx1 + t.h * 40 ||
            t.y < vy0 - t.h * 40 ||
            t.y > vy1 + t.h * 40) {
          continue;
}
        final tp = _textPainter(
          t,
          diff ??
              Color(
                0xFF000000 | _lift(t.color ?? 0xE6EDEF),
              ).withValues(alpha: alpha),
          bold: diff != null,
        );
        final halo = diff == null
            ? null
            : _textPainter(t, DT.ink, bold: true, stroke: true);
        canvas.save();
        // Un rótulo de B que sustituye a uno de A en el mismo sitio se apila justo debajo, para leer los dos.
        var lift = 0.0;
        final dd = s._d2;
        if (diff == _colB && dd != null && mode == _Mode.overlay) {
          for (var q = 0; q < s._sa!.texts.length; q++) {
            final u = s._sa!.texts[q];
            if (dd.aTxt[q] == 1 &&
                (u.x - t.x).abs() < t.h * 0.5 + dd.tol &&
                (u.y - t.y).abs() < t.h * 0.5 + dd.tol) {
              lift = t.h * 1.25;
              break;
            }
          }
        }
        canvas.translate(t.x, t.y - lift);
        canvas.rotate(t.rot * math.pi / 180);
        canvas.scale(1, -1);
        final sc = t.h / _fontPx;
        canvas.scale(sc);
        final dy = switch (t.ay) {
          1 => -tp.height,
          2 => -tp.height / 2,
          3 => 0.0,
          _ => -tp.computeDistanceToActualBaseline(TextBaseline.alphabetic),
        };
        final o = Offset(-tp.width * t.ax / 2, dy);
        halo?.paint(canvas, o);
        tp.paint(canvas, o);
        canvas.restore();
      }
    }

    void draw(
      Segs sg,
      Uint8List? flag,
      Color? diff, {
      double alpha = 1,
      Uint8List? tFlag,
      Uint8List? fFlag,
    }) {
      drawFills(sg, fFlag, diff, alpha);
      final cache = _segPaths[sg] ??= [];
      _SegPaths? hit;
      for (final h in cache) {
        if (identical(h.flag, flag) && h.isDiff == (diff != null)) hit = h;
      }
      if (hit == null) {
        final byColor = <int, Path>{};
        final one = Path();
        for (var i = 0; i < sg.count; i++) {
          final isDiff = flag != null && flag[i] == 1;
          if (diff != null ? !isDiff : isDiff) continue;
          final p = diff == null ? (byColor[sg.color[i]] ??= Path()) : one;
          p.moveTo(sg.xy[i * 4], sg.xy[i * 4 + 1]);
          p.lineTo(sg.xy[i * 4 + 2], sg.xy[i * 4 + 3]);
        }
        if (cache.length > 6) cache.removeAt(0);
        cache.add(hit = _SegPaths(flag, diff != null, byColor, one));
      }
      final byColor = hit.byColor, one = hit.one;
      if (diff != null) {
        canvas.drawPath(
          one,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = sw * (diff == _colA ? 6.0 : 3.4)
            ..color = DT.ink
            ..strokeCap = StrokeCap.round,
        );
        canvas.drawPath(
          one,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = sw * (diff == _colA ? 4.6 : 2.4)
            ..color = diff
            ..strokeCap = StrokeCap.round,
        );
      } else {
        for (final e in byColor.entries) {
          canvas.drawPath(
            e.value,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = sw
              ..color = Color(
                0xFF000000 | _lift(e.key),
              ).withValues(alpha: alpha),
          );
        }
      }
      drawTexts(sg, tFlag, diff, alpha);
    }

    // Un cambio pequeño en un plano grande no se vería: cada zona lleva un aro de tamaño mínimo en pantalla.
    void marks(Iterable<Zone> zs) {
      // Con muchas zonas (cambia todo el recorrido) los aros tapan el dibujo: se marcan solo las pocas distintas.
      if (zs.length > 8) return;
      var n = 0;
      for (final z in zs) {
        if (n++ > 300) break;
        final c = z.center;
        if (c[0] < vx0 || c[0] > vx1 || c[1] < vy0 || c[1] > vy1) continue;
        final r = math.max(z.size / 2 + 4 / k, 13 / k);
        final ring = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = sw * 1.1
          ..color = (z.side == 1 ? _colA : _colB).withValues(alpha: 0.85);
        if (r * k > 70) {
          // Zona grande: el aro sería enorme; se marca su caja.
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTRB(
                z.min[0],
                z.min[1],
                z.max[0],
                z.max[1],
              ).inflate(3 / k),
              Radius.circular(6 / k),
            ),
            ring,
          );
        } else {
          canvas.drawCircle(Offset(c[0], c[1]), r, ring);
        }
      }
    }

    switch (mode) {
      case _Mode.overlay:
        final d = s._d2;
        if (d == null) return;
        withCam(() {
          marks(d.zones);
          if (!s._onlyDiff) {
            draw(
              s._sa!,
              d.aOnly,
              null,
              alpha: 0.35,
              tFlag: d.aTxt,
              fFlag: d.aFil,
            );
}
          draw(s._sa!, d.aOnly, _colA, tFlag: d.aTxt, fFlag: d.aFil);
          draw(s._sbShift!, d.bOnly, _colB, tFlag: d.bTxt, fFlag: d.bFil);
        });
      case _Mode.side:
        withCam(() {
          final d = s._d2;
          final w0 = which == 0;
          draw(
            _segsOf(x),
            null,
            null,
            tFlag: d == null ? null : (w0 ? d.aTxt : d.bTxt),
            fFlag: d == null ? null : (w0 ? d.aFil : d.bFil),
          );
          if (d != null) {
            final w = w0;
            draw(
              _segsOf(x),
              w ? d.aOnly : d.bOnly,
              w ? _colA : _colB,
              tFlag: w ? d.aTxt : d.bTxt,
              fFlag: w ? d.aFil : d.bFil,
            );
            marks(d.zones.where((z) => z.side == (w ? 1 : 2)));
          }
        });
      case _Mode.curtain:
        final xs = s._split * sz.width;
        canvas.save();
        canvas.clipRect(Rect.fromLTWH(0, 0, xs, sz.height));
        withCam(() => draw(s._sa!, null, null));
        canvas.restore();
        canvas.save();
        canvas.clipRect(Rect.fromLTWH(xs, 0, sz.width - xs, sz.height));
        withCam(() => draw(s._sbShift!, null, null));
        canvas.restore();
    }
  }

  static const _fontPx = 20.0;
  static final _segPaths = Expando<List<_SegPaths>>();
  static final _paths = Expando<Path>();
  static final _tps = Expando<Map<int, TextPainter>>();

  Path _fillPath(Fil f) {
    final cached = _paths[f];
    if (cached != null) return cached;
    final p = Path()..fillType = PathFillType.evenOdd;
    for (final l in f.loops) {
      p.addPolygon([
        for (var i = 0; i + 1 < l.length; i += 2) Offset(l[i], l[i + 1]),
      ], true);
    }
    return _paths[f] = p;
  }

  TextPainter _textPainter(
    Txt t,
    Color c, {
    bool bold = false,
    bool stroke = false,
  }) {
    final m = _tps[t] ??= {};
    return m[c.toARGB32() * 4 +
        (bold ? 1 : 0) +
        (stroke ? 2 : 0)] ??= TextPainter(
      text: TextSpan(
        text: t.s,
        style: TextStyle(
          fontSize: _fontPx,
          fontWeight: bold ? FontWeight.w800 : FontWeight.w400,
          color: stroke ? null : c,
          foreground: stroke
              ? (Paint()
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = 5
                  ..color = c)
              : null,
        ),
      ),
      textAlign: const [
        TextAlign.left,
        TextAlign.center,
        TextAlign.right,
      ][t.ax.clamp(0, 2)],
      textDirection: TextDirection.ltr,
    )..layout();
  }

  /// Los colores muy oscuros (negro de AutoCAD) no se ven sobre el fondo oscuro: se aclaran.
  int _lift(int c) {
    final r = (c >> 16) & 255, g = (c >> 8) & 255, b = c & 255;
    final l = (r * 299 + g * 587 + b * 114) / 1000;
    return l < 60 ? 0xE6EDEF : c;
  }

  // ---- 3D
  void _paint3(
    Canvas canvas,
    Size sz,
    List<double> mn,
    List<double> mx,
    _Side x, [
    double? rad,
  ]) {
    final c = [for (var i = 0; i < 3; i++) (mn[i] + mx[i]) / 2];
    final radius = rad ??
        0.5 *
        math.sqrt(
          math.pow(mx[0] - mn[0], 2) +
              math.pow(mx[1] - mn[1], 2) +
              math.pow(mx[2] - mn[2], 2),
        );
    final k =
        math.min(sz.width, sz.height) *
        0.42 /
        math.max(radius, 1e-12) *
        s._zoom;
    final cy = math.cos(s._yaw),
        sy = math.sin(s._yaw),
        cp = math.cos(s._pitch),
        sp = math.sin(s._pitch);
    final cc = s._center ?? c;
    final off = s._pan;
    final kk = k;
    // Profundidad de cada punto proyectado (mayor = más cerca): da relieve a las nubes de puntos.
    final depthOf = Expando<Float32List>();
    Float32List project(
      Float32List xyz, [
      List<bool>? take,
      Uint8List? flag,
      int want = -1,
    ]) {
      // Se dibuja un subconjunto uniforme (los puntos están en orden aleatorio); el cálculo usa todos.
      final n = math.min(xyz.length ~/ 3, 150000);
      final out = Float32List(n * 2);
      final dep = Float32List(n);
      depthOf[out] = dep;
      for (var i = 0; i < n; i++) {
        final px = xyz[i * 3] - cc[0],
            py = xyz[i * 3 + 1] - cc[1],
            pz = xyz[i * 3 + 2] - cc[2];
        final x1 = cy * px - sy * py, y1 = sy * px + cy * py;
        out[i * 2] = (sz.width / 2 + off.dx + x1 * kk);
        out[i * 2 + 1] = (sz.height / 2 + off.dy - (cp * y1 + sp * pz) * kk);
        dep[i] = (cp * pz - sp * y1).toDouble();
      }
      return out;
    }

    // Oclusión: de los puntos que caen en la misma celda de pantalla solo se ven los más cercanos.
    List<Uint8List> occlude(List<(Float32List, Uint8List?, int)> sets) {
      const cell = 3.0;
      final gw = (sz.width / cell).ceil() + 2, gh = (sz.height / cell).ceil() + 2;
      final best = Float32List(gw * gh)..fillRange(0, gw * gh, -1e30);
      int at(Float32List scr, int i) {
        final gx = (scr[i * 2] / cell).floor(), gy = (scr[i * 2 + 1] / cell).floor();
        return gx < 0 || gy < 0 || gx >= gw || gy >= gh ? -1 : gy * gw + gx;
      }
      // Margen de ocultación: el de la precisión del muestreo, para que una cara 0,6 mm más alta tape a la otra.
      final tol = (s._d3?.tol ?? radius * 0.03).clamp(radius * 0.004, radius * 0.03).toDouble();
      for (final (scr, flag, want) in sets) {
        final dep = depthOf[scr]!;
        for (var i = 0; i < dep.length; i++) {
          if (flag != null && flag[i] != want) continue;
          final k = at(scr, i);
          if (k >= 0 && dep[i] > best[k]) best[k] = dep[i];
        }
      }
      return [
        for (final (scr, _, _) in sets)
          () {
            final dep = depthOf[scr]!;
            final v = Uint8List(dep.length);
            for (var i = 0; i < dep.length; i++) {
              final k = at(scr, i);
              v[i] = k < 0 || dep[i] >= best[k] - tol ? 1 : 0;
            }
            return v;
          }(),
      ];
    }

    void pts(
      Float32List scr,
      Uint8List? flag,
      int want,
      Color? color,
      double w, {
      double alpha = 1,
      _Pts? p,
      Cloud3? cl,
      Uint8List? vis,
    }) {
      final n = scr.length ~/ 2;
      if (color != null) {
        final sel = <double>[];
        for (var i = 0; i < n; i++) {
          if ((flag == null || flag[i] == want) && (vis == null || vis[i] == 1)) {
            sel
              ..add(scr[i * 2])
              ..add(scr[i * 2 + 1]);
          }
        }
        canvas.drawRawPoints(
          ui.PointMode.points,
          Float32List.fromList(sel),
          Paint()
            ..color = color.withValues(alpha: alpha)
            ..strokeWidth = w
            ..strokeCap = StrokeCap.round,
        );
        return;
      }
      // Colores propios, en cubetas.
      final colors = p?.colors ?? _cloudColors(cl!);
      final bucket = p?.bucket ?? _cloudBucket(cl!);
      final lists = [for (var i = 0; i < colors.length; i++) <double>[]];
      if (p != null && p.lines) {
        for (var i = 0; i + 1 < n; i += 2) {
          lists[bucket[i]]
            ..add(scr[i * 2])
            ..add(scr[i * 2 + 1])
            ..add(scr[i * 2 + 2])
            ..add(scr[i * 2 + 3]);
        }
        for (var i = 0; i < colors.length; i++) {
          canvas.drawRawPoints(
            ui.PointMode.lines,
            Float32List.fromList(lists[i]),
            Paint()
              ..color = Color(
                0xFF000000 | _lift(colors[i]),
              ).withValues(alpha: alpha)
              ..strokeWidth = 1.2,
          );
        }
        return;
      }
      final dep = depthOf[scr];
      // Tres niveles de profundidad: lo lejano se atenúa.
      final levels = [
        for (var i = 0; i < colors.length; i++)
          [<double>[], <double>[], <double>[]],
      ];
      for (var i = 0; i < n; i++) {
        if (flag != null && flag[i] != want) continue;
        if (vis != null && vis[i] == 0) continue;
        final t = dep == null
            ? 1.0
            : ((dep[i] / math.max(radius, 1e-12) + 1) / 2).clamp(0.0, 1.0);
        levels[bucket[i]][t < 0.34 ? 0 : (t < 0.67 ? 1 : 2)]
          ..add(scr[i * 2])
          ..add(scr[i * 2 + 1]);
      }
      const la = [0.8, 0.92, 1.0];
      for (var i = 0; i < colors.length; i++) {
        for (var l = 0; l < 3; l++) {
          if (levels[i][l].isEmpty) continue;
          canvas.drawRawPoints(
            ui.PointMode.points,
            Float32List.fromList(levels[i][l]),
            Paint()
              ..color = Color(
                0xFF000000 | _lift(colors[i]),
              ).withValues(alpha: alpha * la[l])
              ..strokeWidth = w
              ..strokeCap = StrokeCap.round,
          );
        }
      }
    }

    final pw = (3.2 * math.sqrt(s._zoom)).clamp(3.2, 7.0);
    final d = s._d3;
    switch (mode) {
      case _Mode.overlay:
        if (d == null) return;
        final pa = project(s._ca!.xyz), pb = project(s._cbShift!.xyz);
        // Lo que solo está en B se ve siempre (si A lo tapara, la diferencia no se vería); cada lado se oculta a sí mismo.
        // Solo las diferencias: la pieza que no se pinta no puede tapar nada.
        final vs = s._onlyDiff
            ? [Uint8List(pa.length ~/ 2)..fillRange(0, pa.length ~/ 2, 1), Uint8List(pb.length ~/ 2)..fillRange(0, pb.length ~/ 2, 1)]
            : [occlude([(pa, null, 0)])[0], occlude([(pb, null, 0)])[0]];
        if (!s._onlyDiff) pts(pa, d.aOnly, 0, null, pw, alpha: 0.35, cl: s._ca, vis: vs[0]);
        // Las dos diferencias semitransparentes: si una pieza está dentro de la otra, se ven las dos.
        // Lo que tiene menos puntos se pinta encima: así la pieza pequeña no queda tapada por la grande.
        if (d.aCount >= d.bCount) {
          pts(pa, d.aOnly, 1, _colA, pw + 1.2, alpha: 0.75, vis: vs[0]);
          pts(pb, d.bOnly, 1, _colB, pw + 1.2, alpha: 0.75, vis: vs[1]);
        } else {
          pts(pb, d.bOnly, 1, _colB, pw + 1.2, alpha: 0.75, vis: vs[1]);
          pts(pa, d.aOnly, 1, _colA, pw + 1.2, alpha: 0.75, vis: vs[0]);
        }
      case _Mode.side:
        if (x.kind == CompareKind.solid) {
          final sc = project(_cloudOf(x).xyz);
          pts(sc, null, 0, null, pw, cl: _cloudOf(x), vis: occlude([(sc, null, 0)])[0]);
        } else if (x.kind == CompareKind.path) {
          pts(project(x.lines3!.xyz), null, 0, null, 1.2, p: x.lines3);
        }
      case _Mode.curtain:
        final xs = s._split * sz.width;
        final pa = project(s._ca!.xyz), pb = project(s._cbShift!.xyz);
        final vs = [occlude([(pa, null, 0)])[0], occlude([(pb, null, 0)])[0]];
        canvas.save();
        canvas.clipRect(Rect.fromLTWH(0, 0, xs, sz.height));
        pts(pa, null, 0, null, pw, cl: s._ca, vis: vs[0]);
        canvas.restore();
        canvas.save();
        canvas.clipRect(Rect.fromLTWH(xs, 0, sz.width - xs, sz.height));
        pts(pb, null, 0, null, pw, cl: s._cb, vis: vs[1]);
        canvas.restore();
    }
  }

  static final _cc = Expando<List<int>>(), _cb = Expando<Uint16List>();
  List<int> _cloudColors(Cloud3 c) {
    _prep(c);
    return _cc[c]!;
  }

  Uint16List _cloudBucket(Cloud3 c) {
    _prep(c);
    return _cb[c]!;
  }

  void _prep(Cloud3 c) {
    if (_cc[c] != null) return;
    final p = _Pts(c.xyz, c.color, false);
    _cc[c] = p.colors;
    _cb[c] = p.bucket;
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}

/// Nombres largos: se recorta por el medio para que se vea el final, que es lo que los distingue.
String _mid(String s, [int max = 24]) =>
    s.length <= max ? s : '${s.substring(0, max ~/ 2 - 1)}…${s.substring(s.length - (max ~/ 2 - 1))}';
