import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:haishin_kit/haishin_kit.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Apple codec registration and transport selection', (
    tester,
  ) async {
    if (!Platform.isIOS && !Platform.isMacOS) return;
    final encoders = await HaishinKitPlatformInterface.instance
        .supportedVideoCodecs();
    const software = [VideoCodec.av1, VideoCodec.vp8, VideoCodec.vp9];
    final softwareCount = software.where(encoders.contains).length;
    // iOS 15 retains decoding but cannot convert normal Flutter inputs for encoding.
    expect(softwareCount, Platform.isMacOS ? 3 : anyOf(0, 3));
    final canPublishSoftware = softwareCount == 3;
    for (final entry in {
      'rtmp://127.0.0.1/live/test': VideoCodec.values,
      'srt://127.0.0.1:8890': [VideoCodec.h264, VideoCodec.hevc],
      'http://127.0.0.1:8889/test/whip': [
        VideoCodec.h264,
        VideoCodec.vp8,
        VideoCodec.vp9,
      ],
    }.entries) {
      final session = await StreamSession.create(
        entry.key,
        StreamSessionMode.publish,
      );
      try {
        for (final codec in VideoCodec.values) {
          final previous = session.videoSettings.codec;
          if (entry.value.contains(codec) &&
              (!software.contains(codec) || canPublishSoftware)) {
            await session.setVideoCodec(codec);
            expect(session.videoSettings.codec, codec);
          } else {
            await expectLater(
              session.setVideoCodec(codec),
              throwsA(isA<PlatformException>()),
            );
            expect(session.videoSettings.codec, previous);
          }
        }
        // Exercise software -> system -> software, and repeated sessions.
        await session.setVideoCodec(VideoCodec.h264);
        if (canPublishSoftware && entry.value.contains(VideoCodec.vp9)) {
          await session.setVideoCodec(VideoCodec.vp9);
        }
      } finally {
        await session.dispose();
      }
    }
  });
}
