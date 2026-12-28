import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:url_launcher/url_launcher.dart';

import '../l10n/l10n.dart';
import '../model/unit_system.dart';

/// Pide la reseña de Google Play muy de vez en cuando: tras varios archivos propios abiertos
/// sin problema, al menos una semana después del primer uso y nunca más de una vez cada
/// cuatro meses. Pregunta antes con un diálogo y, si el usuario acepta, abre la ficha de Dovexa
/// en Google Play con un Intent: la app no envía nada ni necesita permiso de Internet, y no
/// incluye ninguna biblioteca propietaria de Google (incompatible con la GPL-3.0).
class ReviewPrompt {
  static const _minOpens = 5;
  static const _minUse = Duration(days: 7);
  static const _gap = Duration(days: 120);
  static bool _pending = false;

  /// Se llama al abrir bien un archivo propio. [stillFine] dice si, pasado un rato, el
  /// archivo sigue en pantalla y sin error: solo entonces se pide.
  static void opened(BuildContext context, bool Function() stillFine) {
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
        // Se anota antes de preguntar, también si dice «Ahora no».
        await Units.setReview({...Units.review, 'last': DateTime.now().millisecondsSinceEpoch});
        if (!context.mounted) return;
        final yes = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text(tr('¿Te está gustando Dovexa?')),
            content: Text(tr(
                'Si te ha resultado útil, una valoración en Google Play ayuda a que más gente la encuentre. Se abrirá la ficha de Dovexa en Play.')),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Ahora no'))),
              FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Valorar'))),
            ],
          ),
        );
        if (yes != true) return;
        if (!await launchUrl(Uri.parse('market://details?id=app.datum.datum'),
            mode: LaunchMode.externalApplication)) {
          await launchUrl(Uri.parse('https://play.google.com/store/apps/details?id=app.datum.datum'),
              mode: LaunchMode.externalApplication);
        }
      } catch (e) {
        if (kDebugMode) debugPrint('reseña: $e');
      } finally {
        _pending = false;
      }
    });
  }
}
