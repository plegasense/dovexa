import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:vector_math/vector_math.dart' as vm;

import '../model/mesh.dart';

/// Cámara orbital con eje Z hacia arriba (convención CAD).
class OrbitCamera extends ChangeNotifier {
  vm.Vector3 target = vm.Vector3.zero();
  double distance = 10;
  double yaw = -math.pi / 4; // giro alrededor de Z
  double pitch = math.pi / 6; // elevación
  double fovY = vm.radians(40);
  double sceneRadius = 1;
  double aspect = 1; // ancho / alto de la vista; se actualiza desde la interfaz
  bool ortho = false; // proyección ortogonal (dibujos 2D)
  bool orbitEnabled = true;

  /// Límites del zoom, en radios de la escena (un plano deja acercar y alejar mucho más).
  (double, double) zoomRange = (0.02, 60);

  /// Fuerza un repintado (p. ej. tras cambiar colores).
  void touch() => notifyListeners();

  /// [pad]: aleja más cuando lo dibujado sobresale de [b] (el material bruto en CNC).
  void fit(Bounds b, {double pad = 1}) {
    final c = b.center;
    target = vm.Vector3(c[0], c[1], c[2]);
    sceneRadius = math.max(b.radius, 1e-6);
    // En vertical (móvil) manda el campo de visión horizontal, que es más estrecho.
    final asp = aspect.isFinite && aspect > 0 ? aspect : 0.5;
    final half = math.atan(math.tan(fovY / 2) * math.min(1.0, asp));
    distance = ortho
        ? sceneRadius / math.tan(half) * 1.32
        : sceneRadius / math.sin(half) * 1.22;
    distance *= pad;
    notifyListeners();
  }

  /// Un plano visto desde arriba llena la vista: se ajusta a su ancho y su alto,
  /// no a la esfera que lo envuelve (que en apaisado lo dejaba en menos de media pantalla).
  /// [top]: parte del alto que tapa la cabecera; el plano queda debajo.
  /// [margin]: holgura alrededor; la de 1.4 deja sitio a la barra de herramientas.
  void fitPlane(Bounds b, {double top = 0, double margin = 1.4}) {
    fit(b);
    final asp = aspect.isFinite && aspect > 0 ? aspect : 0.5;
    // Con la vista girada, lo ancho del plano ocupa en parte el alto de la pantalla.
    final co = math.cos(yaw + math.pi / 2).abs(), si = math.sin(yaw + math.pi / 2).abs();
    final cover = top.clamp(0.0, 0.4);
    final tall = (b.size[0] * si + b.size[1] * co) * (cover > 0 ? 1 / (0.93 - cover) : margin);
    final half = math.max(tall, (b.size[0] * co + b.size[1] * si) * margin / asp) / 2;
    if (half <= 0) return;
    distance = half / math.tan(fovY / 2);
    if (cover > 0) target += _upVec() * ((cover - 0.03) * half);
    notifyListeners();
  }

  void orbit(double dx, double dy) {
    if (!orbitEnabled) return;
    yaw -= dx * 0.008;
    pitch = (pitch + dy * 0.008).clamp(-math.pi / 2 + 0.01, math.pi / 2 - 0.01);
    notifyListeners();
  }

  void zoom(double factor) {
    distance = (distance / factor).clamp(sceneRadius * zoomRange.$1, sceneRadius * zoomRange.$2);
    notifyListeners();
  }

  void pan(double dx, double dy, double viewportHeight) {
    final scale = 2 * distance * math.tan(fovY / 2) / viewportHeight;
    final right = _right();
    final up = _upVec();
    target += right * (-dx * scale) + up * (dy * scale);
    notifyListeners();
  }

  /// Hace [change] (zoom o giro) sin que se mueva lo que hay en el punto ([x], [y]) de una vista [width] × [height].
  void keepingStill(double x, double y, double width, double height, VoidCallback change) {
    final dx = x - width * (0.5 + ndcShiftX / 2), dy = y - height * (0.5 - ndcShiftY / 2);
    vm.Vector3 offset() => (_right() * dx - _upVec() * dy) * (2 * distance * math.tan(fovY / 2) / height);
    final before = offset();
    change();
    target += before - offset();
    notifyListeners();
  }

  void setView(double newYaw, double newPitch) {
    yaw = newYaw;
    pitch = newPitch;
    notifyListeners();
  }

  vm.Vector3 get eye {
    final cp = math.cos(pitch);
    return target +
        vm.Vector3(math.cos(yaw) * cp, math.sin(yaw) * cp, math.sin(pitch)) *
            distance;
  }

  vm.Vector3 _forward() => (target - eye)..normalize();
  vm.Vector3 _right() => _forward().cross(vm.Vector3(0, 0, 1))..normalize();
  vm.Vector3 _upVec() => _right().cross(_forward())..normalize();

  vm.Matrix4 viewMatrix() =>
      vm.makeViewMatrix(eye, target, vm.Vector3(0, 0, 1));

  /// Desplazamiento horizontal de la imagen (en coordenadas normalizadas) para dejar libre la barra de herramientas.
  double ndcShiftX = 0;

  /// Igual en vertical (positivo sube la imagen): deja libre el panel de abajo.
  double ndcShiftY = 0;

  /// Planos cercano y lejano de la proyección en perspectiva (para la pasada de profundidad).
  (double, double) get nearFar {
    final near = math.max(distance - sceneRadius * 1.5, distance * 0.01);
    return (near, distance + sceneRadius * 3);
  }

  vm.Matrix4 projection(double aspect) {
    final base = _projection(aspect);
    if (ndcShiftX == 0 && ndcShiftY == 0) return base;
    return vm.Matrix4.translationValues(ndcShiftX, ndcShiftY, 0) * base;
  }

  vm.Matrix4 _projection(double aspect) {
    if (ortho) {
      final hh = distance * math.tan(fovY / 2), hw = hh * aspect;
      // Profundidad en [0, 1] (Vulkan/Metal). La matriz estilo OpenGL ([-1, 1]) dejaba fuera
      // la mitad del volumen: en una tableta con Vulkan los dibujos salían en blanco.
      final n = distance * 0.01, f = distance + sceneRadius * 4;
      return vm.Matrix4(
        1 / hw,
        0,
        0,
        0, //
        0,
        1 / hh,
        0,
        0,
        0,
        0,
        1 / (n - f),
        0,
        0,
        0,
        n / (n - f),
        1,
      );
    }
    final near = math.max(distance - sceneRadius * 1.5, distance * 0.01);
    final far = distance + sceneRadius * 3;
    return _perspectiveZeroToOne(fovY, aspect, near, far);
  }

  /// Dirección de la luz principal: sale de la cámara, algo desplazada.
  vm.Vector3 lightDir() {
    final f = _forward();
    final r = _right();
    final u = _upVec();
    return (-f + r * -0.35 + u * 0.55)..normalize();
  }
}

/// Perspectiva con profundidad en [0, 1] (Metal/Vulkan), vista hacia -Z.
vm.Matrix4 _perspectiveZeroToOne(
  double fovY,
  double aspect,
  double near,
  double far,
) {
  final f = 1 / math.tan(fovY / 2);
  return vm.Matrix4(
    f / aspect,
    0,
    0,
    0,
    0,
    f,
    0,
    0,
    0,
    0,
    far / (near - far),
    -1,
    0,
    0,
    near * far / (near - far),
    0,
  );
}
