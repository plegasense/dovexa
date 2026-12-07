import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

import 'theme.dart';

/// Superficie translúcida para barras y tarjetas flotantes.
///
/// Sin desenfoque de fondo: en tabletas Android de gama media el
/// `BackdropFilter` sobre una vista 3D que cambia cada fotograma costaba unos 35 ms.
class Glass extends StatelessWidget {
  const Glass({
    super.key,
    required this.child,
    this.radius = 22,
    this.padding = EdgeInsets.zero,
    this.color,
  });
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? DT.glass,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: DT.border),
      ),
      child: child,
    );
  }
}

/// Botón de icono para las barras flotantes.
class ToolButton extends StatelessWidget {
  const ToolButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    this.hint = false,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

  /// Señalado por una pista del tutorial.
  final bool hint;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: active,
      label: tooltip,
      excludeSemantics: true,
      onTap: onTap,
      child: Tooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onTap,
        radius: 26,
        child: Container(
          width: 46,
          height: 46,
          margin: const EdgeInsets.symmetric(vertical: 2),
          decoration: BoxDecoration(
            color: active
                ? DT.orange.withValues(alpha: 0.2)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            border: hint ? Border.all(color: DT.mint, width: 2) : null,
          ),
          child: Icon(
            icon,
            size: 22,
            color: active ? DT.orangeSoft : DT.text.withValues(alpha: 0.86),
          ),
        ),
      ),
      ),
    );
  }
}

/// Pequeña etiqueta de información (icono + texto).
class InfoChip extends StatelessWidget {
  const InfoChip(this.icon, this.label, {super.key, this.color, this.onTap});
  final VoidCallback? onTap;
  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? DT.muted;
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0x14FFFFFF),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: c),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: c,
              fontWeight: FontWeight.w500,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
    return onTap == null
        ? chip
        : GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: chip);
  }
}

/// Capa de avisos, encima del navegador: ni una hoja abierta después los tapa.
final noticeLayer = GlobalKey<OverlayState>();
OverlayEntry? _notice;
Timer? _noticeTimer;

/// Aviso breve por encima de todo: un SnackBar queda debajo de las hojas y del panel lateral.
OverlayEntry showNotice(BuildContext context, String text, {Duration time = const Duration(seconds: 4), bool top = false}) {
  hideNotice();
  final colors = Theme.of(context).colorScheme;
  final entry = _notice = OverlayEntry(
    builder: (context) => Positioned(
      left: 12,
      right: 12,
      // Por encima del teclado o de la barra del sistema. Al copiar, arriba:
      // abajo lo tapa la miniatura del portapapeles de Android.
      top: top ? MediaQuery.viewPaddingOf(context).top + 12 : null,
      bottom: top ? null : math.max(MediaQuery.viewInsetsOf(context).bottom, MediaQuery.viewPaddingOf(context).bottom) + 12,
      child: IgnorePointer(
        child: Semantics(
          liveRegion: true,
          child: Material(
            color: colors.inverseSurface,
            elevation: 6,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(text, style: TextStyle(color: colors.onInverseSurface)),
            ),
          ),
        ),
      ),
    ),
  );
  (noticeLayer.currentState ?? Overlay.of(context, rootOverlay: true)).insert(entry);
  _noticeTimer = Timer(time, hideNotice);
  return entry;
}

/// Con [only], quita el aviso solo si sigue siendo ese.
void hideNotice([OverlayEntry? only]) {
  if (only != null && only != _notice) return;
  _noticeTimer?.cancel();
  _notice?.remove();
  _notice = null;
}
