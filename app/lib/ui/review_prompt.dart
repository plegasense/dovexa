import 'package:flutter/foundation.dart';
import 'package:in_app_review/in_app_review.dart';

import '../model/unit_system.dart';

/// Pide la reseña de Google Play muy de vez en cuando: tras varios archivos propios abiertos
/// sin problema, al menos una semana después del primer uso y nunca más de una vez cada
/// cuatro meses. Es el panel de Play: la app no envía nada ni necesita permiso de Internet.
class ReviewPrompt {
  static const _minOpens = 5;
  static const _minUse = Duration(days: 7);
  static const _gap = Duration(days: 120);
  static bool _pending = false;

  /// Se llama al abrir bien un archivo propio. [stillFine] dice si, pasado un rato, el
  /// archivo sigue en pantalla y sin error: solo entonces se pide.
  static void opened(bool Function() stillFine) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final r = Map<String, dynamic>.from(Units.review);
    final opens = ((r['opens'] as num?) ?? 0).toInt() + 1;
    final first = ((r['first'] as num?) ?? now).toInt();
    final last = (r['last'] as num?)?.toInt();
    Units.setReview({...r, 'opens': opens, 'first': first});
    if (_pending || opens < _minOpens) return;
    if (now - first < _minUse.inMilliseconds) return;
    if (last != null && now - last < _gap.inMilliseconds) return;
    _pending = true;
    Future.delayed(const Duration(seconds: 20), () async {
      try {
        if (!stillFine()) return;
        final rv = InAppReview.instance;
        if (!await rv.isAvailable()) return;
        // Se anota antes de pedir: Google decide si lo muestra y no avisa.
        await Units.setReview({...Units.review, 'last': DateTime.now().millisecondsSinceEpoch});
        await rv.requestReview();
      } catch (e) {
        debugPrint('reseña: $e');
      } finally {
        _pending = false;
      }
    });
  }
}
