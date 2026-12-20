import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haishin_kit/haishin_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HaishinKitDesktop.registerWith();

  test('a second close cancels the intervening connect', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((socket) => addTearDown(socket.destroy));
    final session = await StreamSession.create(
      'rtmp://127.0.0.1:${server.port}/live/test',
      StreamSessionMode.publish,
    );
    try {
      final first = session.close();
      final connection = expectLater(
        session.connect(),
        throwsA(isA<StreamSessionConnectFailedException>()),
      );
      final last = session.close();
      await Future.wait([
        first,
        connection,
        last,
      ]).timeout(const Duration(seconds: 5));
    } finally {
      await session.dispose();
      await server.close();
    }
  });

  test(
    'dispose cancels a stalled handshake and closes the state stream',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final peer = Completer<Socket>();
      server.listen(peer.complete);
      final session = await StreamSession.create(
        'rtmp://127.0.0.1:${server.port}/live/test',
        StreamSessionMode.publish,
      );
      final states = session.readyState.toList();
      final failed = expectLater(
        session.connect(),
        throwsA(isA<StreamSessionConnectFailedException>()),
      );
      Socket? socket;
      try {
        socket = await peer.future.timeout(const Duration(seconds: 5));
        await Future.wait([
          session.dispose(),
          session.dispose(),
        ]).timeout(const Duration(seconds: 5));
        await failed;
        expect(await states, contains(StreamSessionReadyState.connecting));
      } finally {
        socket?.destroy();
        await server.close();
        await session.dispose();
      }
    },
  );

  test('deliver a mixed H.264 frame to the RTMP decoder input', () async {
    final server = await Process.start('dotnet', [
      'run',
      '--project',
      'tool/desktop_test/Listener.csproj',
      '-c',
      'Release',
      '--no-build',
      '--',
      '--video',
    ]);
    final errors = server.stderr.transform(utf8.decoder).join();
    final lines = StreamIterator(
      server.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .where((s) => s.startsWith('rtmp://') || s == 'FRAME'),
    );
    try {
      expect(await lines.moveNext(), isTrue);
      final url = lines.current;
      final mixer = await MediaMixer.create();
      try {
        final screen = mixer.screen!;
        await screen.resize(const ScreenObjectSize(width: 640, height: 360));
        screen.addChild(TextScreenObject()..value = 'HaishinKit');
        await mixer.startRunning();
        final session = await StreamSession.create(
          url,
          StreamSessionMode.publish,
        );
        try {
          final configured = session.setVideoSettings(
            VideoCodecSettings(width: 640, height: 360),
          );
          await Future.wait([configured, session.connect()]);
          expect(
            await lines.moveNext().timeout(const Duration(seconds: 12)),
            isTrue,
          );
          expect(lines.current, 'FRAME');
          await _checkLiveSettings(session);
          await session.close();
        } finally {
          await session.dispose();
        }
        await mixer.stopRunning();
      } finally {
        await mixer.dispose();
      }
    } finally {
      await lines.cancel();
      server.stdin.writeln();
      await server.stdin.close();
      expect(await server.exitCode, 0, reason: await errors);
    }
  }, skip: !const bool.fromEnvironment('HAISHINKIT_TEST_H264'));

  test('publish twice on loopback with independent state streams', () async {
    for (var run = 0; run < 2; run++) {
      final server = await Process.start('dotnet', [
        'run',
        '--project',
        'tool/desktop_test/Listener.csproj',
        '-c',
        'Release',
        '--no-build',
      ]);
      final errors = server.stderr.transform(utf8.decoder).join();
      try {
        final url = await server.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .firstWhere((s) => s.startsWith('rtmp://'));
        final session = await StreamSession.create(
          url,
          StreamSessionMode.publish,
        );
        final states = session.readyState.toList();
        try {
          await session.setVideoSize(width: 640, height: 360);
          expect(session.videoSettings.width, 640);
          await session.connect();
          await session.close();
        } finally {
          await session.dispose();
        }
        expect(await states, [
          StreamSessionReadyState.connecting,
          StreamSessionReadyState.open,
          StreamSessionReadyState.closing,
          StreamSessionReadyState.closed,
        ]);
        await session.dispose();
        await expectLater(session.connect(), throwsStateError);
      } finally {
        server.stdin.writeln();
        await server.stdin.close();
        expect(await server.exitCode, 0, reason: await errors);
      }
    }
  });

  test('closed loopback port produces a typed connection error', () async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final url = 'rtmp://127.0.0.1:${socket.port}/live/test';
    await socket.close();
    for (final mode in StreamSessionMode.values) {
      final session = await StreamSession.create(url, mode);
      try {
        await expectLater(
          session.connect(),
          throwsA(isA<StreamSessionConnectFailedException>()),
        );
      } finally {
        await session.dispose();
      }
    }
  });

  test('HLG is RTMP-only and requires a Main10 codec', () async {
    await expectLater(
      StreamSession.create(
        'srt://localhost:9000',
        StreamSessionMode.publish,
        dynamicRangeMode: DynamicRangeMode.hlg,
      ),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'UNSUPPORTED'),
      ),
    );
    expect(
      await HaishinKitPlatformInterface.instance.supportedVideoCodecs(
        dynamicRangeMode: DynamicRangeMode.hlg,
      ),
      everyElement(isIn([VideoCodec.hevc, VideoCodec.av1])),
    );
    final session = await StreamSession.create(
      'rtmp://localhost/live/test',
      StreamSessionMode.publish,
      dynamicRangeMode: DynamicRangeMode.hlg,
    );
    try {
      await expectLater(
        session.setVideoCodec(VideoCodec.h264),
        throwsA(isA<PlatformException>()),
      );
    } finally {
      await session.dispose();
    }
  });

  test('create, resize and stop a mixer without capturing a device', () async {
    final mixer = await MediaMixer.create();
    try {
      await mixer.screen!.resize(
        const ScreenObjectSize(width: 640, height: 360),
      );
      await expectLater(
        mixer.attachVideo(0, const VideoSource(id: 'missing-device')),
        throwsA(isA<MediaMixerException>()),
      );
      await mixer.startRunning();
      await mixer.stopRunning();
    } finally {
      await mixer.dispose();
    }
  });
}

// A second publisher can occupy the shared encoder thread while negotiating.
// The UI isolate must still run timers and be able to cancel the handshake.
Future<void> _checkLiveSettings(StreamSession live) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final peer = Completer<Socket>();
  server.listen(peer.complete);
  final stalled = await StreamSession.create(
    'rtmp://127.0.0.1:${server.port}/live/slow',
    StreamSessionMode.publish,
  );
  Socket? socket;
  try {
    await stalled.setVideoSize(width: 640, height: 360);
    final failed = expectLater(
      stalled.connect(),
      throwsA(isA<StreamSessionConnectFailedException>()),
    );
    socket = await peer.future.timeout(const Duration(seconds: 5));
    final clock = Stopwatch()..start();
    final update = expectLater(
      live.setVideoSize(width: 320, height: 180),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'UNSUPPORTED'),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
    socket.destroy();
    await Future.wait([update, failed]).timeout(const Duration(seconds: 5));
  } finally {
    socket?.destroy();
    await stalled.dispose();
    await server.close();
  }
}
