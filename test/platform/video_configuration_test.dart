import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haishin_kit/haishin_kit.dart';
import 'package:haishin_kit/src/haishin_kit/method_channel_haishin_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(
    () => messenger.setMockMethodCallHandler(
      MethodChannelHaishinKit.channel,
      null,
    ),
  );

  test(
    'resize acknowledgement can be awaited without delaying later submissions',
    () async {
      final firstReply = Completer<void>();
      final sizes = <Map<String, dynamic>>[];
      messenger.setMockMethodCallHandler(MethodChannelHaishinKit.channel, (
        call,
      ) async {
        if (call.method == 'newMediaMixer') return 1;
        if (call.method == 'newScreen') return 2;
        if (call.method == 'Screen#setSize') {
          sizes.add(
            jsonDecode((call.arguments as Map)['value'] as String)
                as Map<String, dynamic>,
          );
          if (sizes.length == 1) await firstReply.future;
        }
        return null;
      });
      final mixer = await MediaMixer.create();
      final first = mixer.screen!.resize(
        const ScreenObjectSize(width: 720, height: 1280),
      );
      final second = mixer.screen!.resize(
        const ScreenObjectSize(width: 1280, height: 720),
      );
      await pumpEventQueue();
      expect(sizes.map((size) => size['width']), [720, 1280]);
      var acknowledged = false;
      final firstAcknowledged = first.then((_) => acknowledged = true);
      await pumpEventQueue();
      expect(acknowledged, isFalse);
      firstReply.complete();
      await Future.wait([firstAcknowledged, second]);
      expect(acknowledged, isTrue);
      expect(sizes.map((size) => size['width']), [720, 1280]);
      await mixer.dispose();
    },
  );

  test(
    'video settings can be awaited before connecting and retain synchronous getter behavior',
    () async {
      final applied = Completer<void>();
      var connected = false;
      messenger.setMockMethodCallHandler(MethodChannelHaishinKit.channel, (
        call,
      ) async {
        if (call.method == 'newSession') return 3;
        if (call.method == 'StreamSession#setVideoSettings') {
          await applied.future;
        }
        if (call.method == 'StreamSession#connect') connected = true;
        return null;
      });
      final session = await StreamSession.create(
        'rtmp://example.com/live/test',
        StreamSessionMode.publish,
      );
      const settings = VideoCodecSettings(width: 1280, height: 720);
      final configured = session.setVideoSettings(settings);
      expect(session.videoSettings, settings);
      final start = () async {
        await configured;
        await session.connect();
      }();
      await pumpEventQueue();
      expect(connected, isFalse);
      applied.complete();
      await start;
      expect(connected, isTrue);
      await session.dispose();
    },
  );

  test('changing video size preserves native bitrate and profile', () async {
    final native = <String, dynamic>{
      'bitrate': 640000,
      'profileLevel': 'H264_Baseline_3_2',
      'frameInterval': 2,
    };
    Map<Object?, Object?>? submitted;
    messenger.setMockMethodCallHandler(MethodChannelHaishinKit.channel, (
      call,
    ) async {
      if (call.method == 'newSession') return 3;
      if (call.method == 'StreamSession#setVideoSettings') {
        submitted = (call.arguments as Map)['settings'] as Map;
        native.addAll(submitted!.cast<String, dynamic>());
      }
      return null;
    });
    final session = await StreamSession.create(
      'rtmp://example.com/live/test',
      StreamSessionMode.publish,
    );
    await session.setVideoSize(width: 1280, height: 720);
    expect(submitted, {'width': 1280, 'height': 720});
    expect(native['bitrate'], 640000);
    expect(native['profileLevel'], 'H264_Baseline_3_2');
    expect(native['frameInterval'], 2);
    expect(session.videoSettings.width, 1280);
    expect(session.videoSettings.height, 720);
    await session.dispose();
  });

  test(
    'consecutive legacy size writes precede bounds queries and immediate connect',
    () async {
      final calls = <String>[];
      final firstReply = Completer<void>();
      var sizeCalls = 0;
      messenger.setMockMethodCallHandler(MethodChannelHaishinKit.channel, (
        call,
      ) async {
        if (call.method == 'newMediaMixer') return 1;
        if (call.method == 'newScreen') return 2;
        if (call.method == 'newSession') return 3;
        calls.add(call.method);
        if (call.method == 'Screen#setSize' && ++sizeCalls == 1) {
          await firstReply.future;
        }
        if (call.method == 'Screen#getBounds') return <String, dynamic>{};
        return null;
      });
      final mixer = await MediaMixer.create();
      final session = await StreamSession.create(
        'rtmp://example.com/live/test',
        StreamSessionMode.publish,
      );
      mixer.screen!.size = const ScreenObjectSize(width: 720, height: 1280);
      mixer.screen!.size = const ScreenObjectSize(width: 1280, height: 720);
      await mixer.screen!.getBounds();
      await session.connect();
      final relevant = calls
          .where(
            (method) =>
                method == 'Screen#setSize' ||
                method == 'Screen#getBounds' ||
                method == 'StreamSession#connect',
          )
          .toList();
      expect(relevant, [
        'Screen#setSize',
        'Screen#setSize',
        'Screen#getBounds',
        'StreamSession#connect',
      ]);
      firstReply.complete();
      await pumpEventQueue();
      await session.dispose();
      await mixer.dispose();
    },
  );

  test(
    'legacy size writes reach native code before immediate disposal',
    () async {
      final firstReply = Completer<void>();
      final calls = <String>[];
      var sizes = 0;
      messenger.setMockMethodCallHandler(MethodChannelHaishinKit.channel, (
        call,
      ) async {
        if (call.method == 'newMediaMixer') return 1;
        if (call.method == 'newScreen') return 2;
        calls.add(call.method);
        if (call.method == 'Screen#setSize' && ++sizes == 1) {
          await firstReply.future;
        }
        return null;
      });
      final mixer = await MediaMixer.create();
      final screen = mixer.screen!;
      screen.size = const ScreenObjectSize(width: 720, height: 1280);
      screen.size = const ScreenObjectSize(width: 1280, height: 720);
      await mixer.dispose();
      final relevant = calls
          .where(
            (method) =>
                method == 'Screen#setSize' || method == 'Screen#dispose',
          )
          .toList();
      expect(relevant, ['Screen#setSize', 'Screen#setSize', 'Screen#dispose']);
      firstReply.complete();
      await pumpEventQueue();
      expect(calls.where((method) => method == 'Screen#dispose'), hasLength(1));
    },
  );

  test('a failed resize does not prevent a subsequent update', () async {
    var attempts = 0;
    messenger.setMockMethodCallHandler(MethodChannelHaishinKit.channel, (
      call,
    ) async {
      if (call.method == 'newMediaMixer') return 1;
      if (call.method == 'newScreen') return 2;
      if (call.method == 'Screen#setSize' && ++attempts == 1) {
        throw PlatformException(code: 'RESIZE_FAILED');
      }
      return null;
    });
    final mixer = await MediaMixer.create();
    final first = mixer.screen!.resize(
      const ScreenObjectSize(width: 720, height: 1280),
    );
    final next = mixer.screen!.resize(
      const ScreenObjectSize(width: 1280, height: 720),
    );
    await expectLater(first, throwsA(isA<PlatformException>()));
    await next;
    expect(attempts, 2);
    await mixer.dispose();
  });
  test(
    'older codec acknowledgement cannot overwrite later full settings',
    () async {
      final reply = Completer<void>();
      VideoCodec? nativeCodec;
      messenger.setMockMethodCallHandler(MethodChannelHaishinKit.channel, (
        call,
      ) async {
        if (call.method == 'newSession') return 9;
        if (call.method == 'StreamSession#setVideoSettings') {
          final settings = (call.arguments as Map)['settings'] as Map;
          nativeCodec = VideoCodec.values.byName(settings['codec'] as String);
          if (settings.length == 1) await reply.future;
        }
        return null;
      });
      final session = await StreamSession.create(
        'rtmp://example.com/live/test',
        StreamSessionMode.publish,
      );
      final old = session.setVideoCodec(VideoCodec.vp9);
      const replacement = VideoCodecSettings(
        codec: VideoCodec.h264,
        width: 1280,
        height: 720,
      );
      final latest = session.setVideoSettings(replacement);
      expect(session.videoSettings, replacement);
      await latest;
      reply.complete();
      await old;
      expect(session.videoSettings, replacement);
      expect(nativeCodec, VideoCodec.h264);
      await session.dispose();
    },
  );

  test(
    'earlier successful codec survives a newer rejected selection',
    () async {
      final reply = Completer<void>();
      messenger.setMockMethodCallHandler(MethodChannelHaishinKit.channel, (
        call,
      ) async {
        if (call.method == 'newSession') return 10;
        if (call.method == 'StreamSession#setVideoSettings') {
          final settings = (call.arguments as Map)['settings'] as Map;
          if (settings['codec'] == 'av1') {
            throw PlatformException(code: 'INVALID_ARGUMENT');
          }
          await reply.future;
        }
        return null;
      });
      final session = await StreamSession.create(
        'https://example.com/whip',
        StreamSessionMode.publish,
      );
      final accepted = session.setVideoCodec(VideoCodec.vp9);
      await expectLater(
        session.setVideoCodec(VideoCodec.av1),
        throwsA(isA<PlatformException>()),
      );
      reply.complete();
      await accepted;
      expect(session.videoSettings.codec, VideoCodec.vp9);
      await session.dispose();
    },
  );

  test(
    'out-of-order codec replies retain the latest successful selection',
    () async {
      final firstReply = Completer<void>();
      final secondReply = Completer<void>();
      messenger.setMockMethodCallHandler(MethodChannelHaishinKit.channel, (
        call,
      ) async {
        if (call.method == 'newSession') return 11;
        if (call.method == 'StreamSession#setVideoSettings') {
          final settings = (call.arguments as Map)['settings'] as Map;
          await (settings['codec'] == 'vp8'
              ? firstReply.future
              : secondReply.future);
        }
        return null;
      });
      final session = await StreamSession.create(
        'https://example.com/whip',
        StreamSessionMode.publish,
      );
      final first = session.setVideoCodec(VideoCodec.vp8);
      final second = session.setVideoCodec(VideoCodec.vp9);
      secondReply.complete();
      await second;
      firstReply.complete();
      await first;
      expect(session.videoSettings.codec, VideoCodec.vp9);
      await session.dispose();
    },
  );
}
