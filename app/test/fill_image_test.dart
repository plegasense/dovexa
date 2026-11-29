import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dovexa/model/document.dart';
import 'package:dovexa/model/lines.dart';
import 'package:dovexa/model/mesh.dart';
import 'package:dovexa/render/camera.dart';
import 'package:dovexa/render/fills.dart';
import 'package:flutter_test/flutter_test.dart';

const _size = ui.Size(400, 300);

Future<ByteData> _pixels(void Function(ui.Canvas) draw) async {
  final recorder = ui.PictureRecorder();
  draw(ui.Canvas(recorder));
  final image = await recorder.endRecording().toImage(400, 300);
  return (await image.toByteData())!;
}

void main() {
  test('la imagen de una vista sirve mientras tape la pantalla sin ampliarse demasiado', () {
    final cam = OrbitCamera()..ortho = true;
    cam.setView(-math.pi / 2, math.pi / 2 - 0.0005);
    cam.fit(Bounds([-30, -30, 0], [30, 30, 0]));
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder);
    final image = recorder.endRecording().toImageSync(6, 6);
    final matrix = cam.projection(4 / 3) * cam.viewMatrix();
    final shot = ViewImage(image, const ui.Rect.fromLTWH(-100, -75, 600, 450), _size, matrix);
    bool covers() => shot.covers(_size, cam.projection(4 / 3) * cam.viewMatrix());
    expect(covers(), isTrue);
    cam.pan(80, -60, 300);
    expect(covers(), isTrue);
    cam.pan(80, 0, 300);
    expect(covers(), isFalse, reason: 'asoma un borde sin pintar');
    cam.pan(-160, 60, 300);
    cam.zoom(2);
    expect(covers(), isFalse, reason: 'demasiado ampliada');
  });

  testWidgets('en movimiento, la imagen de los rellenos cae donde caerían pintados uno a uno', (t) async {
    await t.runAsync(() async {
      // Un tablero de 60 × 60 cuadros alternos: más rellenos que el umbral.
      final fills = [
        for (var i = 0; i < 60; i++)
          for (var j = 0; j < 60; j++)
            if ((i ~/ 6 + j ~/ 6).isEven)
              DrawingFill('0', '', 0xFF8000, [
                Float64List.fromList([i - 30, j - 30, i - 29, j - 30, i - 29, j - 29, i - 30, j - 29]),
              ]),
      ]..addAll([
          for (var i = 0; i < 300; i++)
            DrawingFill('0', '', 0xFF8000, [
              Float64List.fromList([1000.0 + i, 0, 1001.0 + i, 0, 1001.0 + i, 1]),
            ]),
        ]);
      expect(fills.length, greaterThanOrEqualTo(2000));
      final box = Bounds([-30, -30, 0], [30, 30, 0]);
      final doc = DrawingDocument('t.dwg', LineSet(vertices: Float32List(0), bounds: box), [])..fills = fills;
      final cam = OrbitCamera()..ortho = true;
      cam.setView(-math.pi / 2, math.pi / 2 - 0.0005);
      cam.fit(box);
      ui.Size s = _size;
      final m0 = cam.projection(s.width / s.height) * cam.viewMatrix();
      await _pixels((c) => paintPlanFills(c, s, m0, doc, 1, false));
      // Mover, acercar y girar.
      cam.pan(23, -17, s.height);
      cam.zoom(1 / 1.2);
      cam.setView(cam.yaw + 0.3, cam.pitch);
      final m = cam.projection(s.width / s.height) * cam.viewMatrix();
      final cached = await _pixels((c) => paintPlanFills(c, s, m, doc, 1, true));
      final direct = await _pixels((c) => paintFills(c, s, m, fills));
      var painted = 0, differ = 0;
      for (var k = 3; k < direct.lengthInBytes; k += 4) {
        final a = direct.getUint8(k) > 127, b = cached.getUint8(k) > 127;
        if (a) painted++;
        if (a != b) differ++;
      }
      expect(painted, greaterThan(5000));
      // Solo pueden diferir los bordes (se reescala una imagen).
      expect(differ / painted, lessThan(0.08));
    });
  });
}
