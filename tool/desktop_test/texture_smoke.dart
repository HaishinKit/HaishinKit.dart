import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:haishin_kit/haishin_kit.dart';

// Run inside a built desktop app so the engine's texture registrar is present.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox.shrink());
  try {
    final mixer = await MediaMixer.create();
    await mixer.screen!.resize(const ScreenObjectSize(width: 320, height: 240));
    final label = TextScreenObject()..value = 'HaishinKit';
    mixer.screen!.addChild(label);
    await mixer.startRunning();
    final session = await StreamSession.create(
      'rtmp://127.0.0.1/live/preview',
      StreamSessionMode.publish,
    );
    final key = GlobalKey();
    runApp(RepaintBoundary(key: key, child: StreamSessionView(session)));
    await WidgetsBinding.instance.endOfFrame;
    const channel = MethodChannel('com.haishinkit/desktop_texture');
    // For a fallback-only run load an external library in a host without
    // the texture registrar and set this define. Never silently pass a
    // registrar test using the fallback.
    const rawPreview = bool.fromEnvironment('HAISHINKIT_TEST_RAW_PREVIEW');
    Future<void> expectImage(String step, {required bool visible}) async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
        final id = await session.updateTexture({});
        if (rawPreview) {
          if (id != null) throw StateError('Expected a Dart RGBA preview');
        } else {
          if (id == null) continue;
          final size = await channel.invokeMethod<int>('update', id);
          if (size != (visible ? (320 << 32 | 240) : 0)) continue;
        }
        final boundary =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final rgba = (await image.toByteData())!;
        image.dispose();
        var lit = 0;
        for (var i = 0; i < rgba.lengthInBytes; i += 4) {
          if (rgba.getUint8(i) > 128) lit++;
        }
        if ((lit > 0) == visible) {
          debugPrint('$step rendered with $lit bright pixels');
          return;
        }
      }
      throw StateError('Unexpected texture after $step');
    }

    await expectImage('start', visible: true);
    mixer.videoMixerSettings = const VideoMixerSettings(isMuted: true);
    await expectImage('mute', visible: false);
    mixer.videoMixerSettings = const VideoMixerSettings();
    await expectImage('unmute', visible: true);
    mixer.screen!.removeChild(label);
    await expectImage('remove last input', visible: false);
    mixer.screen!.addChild(TextScreenObject()..value = 'HaishinKit');
    await expectImage('replace input', visible: true);
    await mixer.stopRunning();
    await expectImage('stop', visible: false);
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    await session.dispose();
    await mixer.dispose();
    exit(0);
  } catch (error, stack) {
    debugPrint('$error\n$stack');
    exit(1);
  }
}
