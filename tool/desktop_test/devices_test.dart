import 'dart:ffi';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haishin_kit/haishin_kit.dart';
import 'package:haishin_kit/src/desktop/native_library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HaishinKitDesktop.registerWith();

  test('enumerate cameras without starting capture', () async {
    final cameras = await HaishinKitPlatformInterface.instance.videoSources;
    expect(cameras.map((camera) => camera.id), everyElement(isNotEmpty));
    debugPrint('Detected ${cameras.length} camera(s)');
  });

  // Explicit opt-in. Only read dimensions, never persist or send the frame.
  const camera = int.fromEnvironment('HAISHINKIT_CAMERA', defaultValue: -1);
  test('a selected camera produces a live frame', () async {
    final sources = await HaishinKitPlatformInterface.instance.videoSources;
    expect(camera, lessThan(sources.length));
    final mixer = await MediaMixer.create();
    addTearDown(mixer.dispose);
    await mixer.screen!.resize(const ScreenObjectSize(width: 640, height: 480));
    await mixer.attachVideo(0, sources[camera]);
    final session = await StreamSession.create(
      'rtmp://127.0.0.1/live/preview',
      StreamSessionMode.publish,
    );
    addTearDown(session.dispose);
    final dimensions = DesktopNative.allocate(8).cast<Int32>();
    expect(dimensions, isNot(nullptr));
    addTearDown(() => DesktopNative.free(dimensions.cast()));
    final read = DesktopNative.library
        .lookupFunction<
          Pointer<Uint8> Function(Int32, Pointer<Int32>, Pointer<Int32>),
          Pointer<Uint8> Function(int, Pointer<Int32>, Pointer<Int32>)
        >('hk_frame');
    final delivered = DesktopNative.library
        .lookupFunction<Int64 Function(Int32), int Function(int)>(
          'hk_camera_frames',
        );
    await mixer.startRunning();
    for (var i = 0; i < 100; i++) {
      final pixels = read(session.memory!, dimensions, dimensions + 1);
      if (pixels != nullptr) {
        DesktopNative.free(pixels);
        if (delivered(mixer.memory!) > 0) {
          expect([dimensions[0], dimensions[1]], [640, 480]);
          await mixer.stopRunning();
          await mixer.attachVideo(0, null);
          return;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('No camera frame received');
  }, skip: camera < 0);
}
