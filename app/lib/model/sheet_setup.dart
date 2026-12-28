/// La hoja de un PDF a escala: papel, orientación, escala y marco. Todo en milímetros de papel.
library;

import 'dart:math' as math;

class PaperSize {
  const PaperSize(this.name, this.w, this.h);
  final String name;
  final double w, h; // vertical
}

const papers = [
  PaperSize('A4', 210, 297),
  PaperSize('A3', 297, 420),
  PaperSize('A2', 420, 594),
  PaperSize('A1', 594, 841),
  PaperSize('A0', 841, 1189),
  PaperSize('Carta', 215.9, 279.4),
  PaperSize('ANSI D', 558.8, 863.6),
  PaperSize('Tabloid', 279.4, 431.8),
  PaperSize('Legal', 215.9, 355.6),
  PaperSize('ANSI C', 431.8, 558.8),
];

/// Papeles que la app elige sola: ISO, o los de América del Norte donde se usan.
List<PaperSize> autoPapers(bool us) => us ? [papers[5], papers[7], papers[9], papers[6]] : papers.take(5).toList();

/// Escalas preferentes (ISO 5455), de mayor a menor: 1:N con N > 0, o N:1 con N < 0.
const standardScales = <int>[-10, -5, -2, 1, 2, 5, 10, 20, 25, 50, 75, 100, 200, 250, 500, 1000, 2000, 5000];

/// Escalas en pulgadas y pies (1:4 es 3"=1', 1:8 es 1½"=1', 1:12 es 1"=1', 1:24 es 1/2"=1', 1:96 es 1/8"=1'; 1:120 a 1:480 son 1"=10' a 1"=40'):
/// sustituyen a las ISO cuando el ajuste de unidades es imperial.
const imperialScales = <int>[4, 8, 12, 24, 48, 96, 120, 240, 480];

/// Escalas que se ofrecen: ISO en métrico; en imperial, las de 1:2 a 2:1 y las de pulgadas.
List<int> scalesFor(bool imperial) => imperial ? const [-10, -5, -2, 1, 2, ...imperialScales] : standardScales;

String scaleName(int n) => n < 0 ? '${-n}:1' : '1:$n';

/// Márgenes ISO 5457: 20 mm a la izquierda (archivo), 10 en los demás lados; sin marco, 10 en todos.
class SheetSetup {
  SheetSetup({this.paper, this.landscape, this.scale, this.frame = true, this.us = false, this.arch = false});

  /// Región de América del Norte: el papel automático es Carta/Tabloid.
  final bool us;

  /// Ajuste de unidades imperial: escalas en pulgadas y pies.
  final bool arch;

  /// null: la app elige. Igual con [landscape] y [scale] (null en la escala: ajustar).
  PaperSize? paper;
  bool? landscape;
  int? scale;
  bool frame;
}

class SheetPlan {
  const SheetPlan(this.paper, this.landscape, this.pw, this.ph, this.area, this.ratio, this.fits, this.scale, this.fitRatio);
  final PaperSize paper;
  final bool landscape;
  final double pw, ph; // página, mm
  final (double, double, double, double) area; // izquierda, arriba, derecha, abajo, mm
  /// Papel por real: 0,5 es 1:2.
  final double ratio;
  final bool fits;
  final int? scale; // N de 1:N si es una de las normalizadas
  final double fitRatio; // el mayor que cabe
}

/// Escalas que la app prueba al elegir sola: en América del Norte, también las de arquitectura.
List<int> _autoScales(bool arch) => scalesFor(arch);

const _gap = 4.0; // aire entre el marco y el dibujo, mm

(double, double, double, double) _area(double pw, double ph, bool frame) {
  final l = frame ? 20.0 : 5.0, m = frame ? 10.0 : 5.0;
  final g = frame ? _gap : 0.0;
  return (l + g, m + g, pw - m - g, ph - m - g);
}

/// [wMm] y [hMm]: lo que mide el dibujo en la realidad (a 1:1). [known]: si se sabe la unidad;
/// si no, solo se puede ajustar.
SheetPlan planSheet(SheetSetup s, double wMm, double hMm, {required bool known}) {
  SheetPlan make(PaperSize p, bool land, int? scale) {
    final pw = land ? p.h : p.w, ph = land ? p.w : p.h;
    final a = _area(pw, ph, s.frame);
    final fit = math.min((a.$3 - a.$1) / wMm, (a.$4 - a.$2) / hMm);
    final r = scale == null ? fit : (scale < 0 ? -scale.toDouble() : 1 / scale);
    return SheetPlan(p, land, pw, ph, a, r, r <= fit * 1.0001, scale, fit);
  }

  bool landFor(PaperSize p) => s.landscape ?? wMm >= hMm;
  int? chosen = s.scale;
  if (!known) chosen = null;
  if (s.paper != null) {
    final land = landFor(s.paper!);
    if (chosen == null && known) {
      // Papel fijado y escala libre: la mayor escala normalizada que cabe.
      final fit = make(s.paper!, land, null).fitRatio;
      for (final n in _autoScales(s.arch)) {
        if ((n < 0 ? -n.toDouble() : 1 / n) <= fit * 1.0001) return make(s.paper!, land, n);
      }
    }
    return make(s.paper!, land, chosen);
  }

  // La app elige el papel más pequeño en el que una escala normalizada llena bien la hoja
  // (umbral por calibrar con planos reales).
  SheetPlan? best;
  final auto = autoPapers(s.us);
  for (final p in auto) {
    final land = landFor(p);
    if (!known) {
      final r = make(p, land, null);
      if (p == auto[0] || p == auto[1]) return r;
      continue;
    }
    if (chosen != null) {
      final r = make(p, land, chosen);
      if (r.fits) return r;
      best = r;
      continue;
    }
    final base = make(p, land, null);
    int? pick;
    for (final n in _autoScales(s.arch)) {
      final r = n < 0 ? -n.toDouble() : 1 / n;
      if (r <= base.fitRatio) {
        pick = n;
        break;
      }
    }
    if (pick == null) continue;
    final plan = make(p, land, pick);
    best ??= plan;
    final r = pick < 0 ? -pick.toDouble() : 1 / pick;
    if (r / base.fitRatio >= 0.6) return plan;
  }
  // Con escala fijada que no cabe en los papeles automáticos, se prueban todos, del menor al mayor.
  if (chosen != null && (best == null || !best.fits)) {
    final all = [...papers]..sort((a, b) => (a.w * a.h).compareTo(b.w * b.h));
    for (final p in all) {
      final r = make(p, landFor(p), chosen);
      if (r.fits) return r;
    }
  }
  return best ?? make(auto.last, landFor(auto.last), null);
}
