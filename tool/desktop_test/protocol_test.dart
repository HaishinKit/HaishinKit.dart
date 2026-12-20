import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haishin_kit/haishin_kit.dart';
import 'package:haishin_kit/src/desktop/native_library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HaishinKitDesktop.registerWith();

  const relay = String.fromEnvironment('HAISHINKIT_MEDIAMTX');
  const cert = String.fromEnvironment('HAISHINKIT_TEST_CERT');
  const key = String.fromEnvironment('HAISHINKIT_TEST_KEY');
  const rtc = bool.fromEnvironment('HAISHINKIT_TEST_WEBRTC');
  const vpx = bool.fromEnvironment('HAISHINKIT_TEST_VPX');
  const untrusted = bool.fromEnvironment('HAISHINKIT_TEST_UNTRUSTED_CERT');

  test('VP8 and VP9 require the libvpx two-second keyframe interval', () async {
    final sender = await StreamSession.create(
      'rtmp://127.0.0.1/live/test',
      StreamSessionMode.publish,
    );
    addTearDown(sender.dispose);
    await sender.setVideoSettings(VideoCodecSettings(frameInterval: 1));
    for (final codec in [VideoCodec.vp8, VideoCodec.vp9]) {
      await expectLater(
        sender.setVideoCodec(codec),
        throwsA(isA<PlatformException>()),
      );
      expect(sender.videoSettings.codec, VideoCodec.h264);
    }
  });

  test('WHEP codec selection rejects a codec outside the offer set', () async {
    final player = await StreamSession.create(
      'http://127.0.0.1/live/test/whep',
      StreamSessionMode.playback,
    );
    addTearDown(player.dispose);
    await player.setVideoCodec(VideoCodec.vp8);
    await expectLater(
      player.setVideoCodec(VideoCodec.hevc),
      throwsA(isA<PlatformException>()),
    );
    expect(player.videoSettings.codec, VideoCodec.vp8);
    await player.setVideoCodec(VideoCodec.vp9);
    expect(player.videoSettings.codec, VideoCodec.vp9);
  });

  for (final (webrtc, codec) in [
    (true, VideoCodec.h264),
    if (vpx) (true, VideoCodec.vp8),
    if (vpx) (true, VideoCodec.vp9),
    (false, VideoCodec.h264),
  ]) {
    final protocol = webrtc ? 'WHIP/WHEP' : 'RTMPS';
    final reject = !webrtc && untrusted;
    test(
      reject
          ? 'RTMPS rejects an untrusted certificate'
          : '$protocol loopback decodes a published ${codec.name} frame',
      () async {
        final dir = await Directory.systemTemp.createTemp('haishin_protocol_');
        addTearDown(() => dir.delete(recursive: true));
        final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final port = socket.port;
        await socket.close();
        final udp = await RawDatagramSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final ice = udp.port;
        udp.close();
        final config = File.fromUri(dir.uri.resolve('relay.yml'));
        await config.writeAsString('''
rtsp: false
hls: false
srt: false
moq: false
webrtc: $webrtc
webrtcAddress: 127.0.0.1:$port
webrtcLocalUDPAddress: 127.0.0.1:$ice
webrtcIPsFromInterfaces: false
webrtcAdditionalHosts: [127.0.0.1]
rtmp: ${!webrtc}
rtmpEncryption: "strict"
rtmpsAddress: 127.0.0.1:$port
rtmpServerCert: ${jsonEncode(cert)}
rtmpServerKey: ${jsonEncode(key)}
paths:
  live/test:
''');
        final server = await Process.start(relay, [config.path]);
        addTearDown(() async {
          server.kill();
          await server.exitCode;
        });
        server.stderr.transform(utf8.decoder).listen(printOnFailure);
        final logs = server.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .asBroadcastStream();
        logs.listen(printOnFailure);
        await logs
            .firstWhere((line) => line.contains('127.0.0.1:$port'))
            .timeout(const Duration(seconds: 6));
        String url(String path) => webrtc
            ? 'http://127.0.0.1:$port/live/test/$path'
            : 'rtmps://127.0.0.1:$port/live/test';
        if (reject) {
          // Establish a positive control for this exact endpoint with a
          // test-only TLS context. This does not affect the .NET TLS policy.
          final context = SecurityContext()..setTrustedCertificates(cert);
          final control = await SecureSocket.connect(
            '127.0.0.1',
            port,
            context: context,
            timeout: const Duration(seconds: 5),
          );
          try {
            // RTMP C0 (version 3) and a 1536-byte C1 handshake block.
            control.add([3, ...List.filled(1536, 0)]);
            await control.flush();
            final reply = await control.first.timeout(
              const Duration(seconds: 5),
            );
            expect(reply.first, 3);
          } finally {
            control.destroy();
          }
          final sender = await StreamSession.create(
            url(''),
            StreamSessionMode.publish,
          );
          addTearDown(sender.dispose);
          final events = sender.readyState.toList();
          await expectLater(
            sender.connect(),
            throwsA(isA<StreamSessionConnectFailedException>()),
          );
          await sender.dispose();
          expect(await events, [
            StreamSessionReadyState.connecting,
            StreamSessionReadyState.closing,
            StreamSessionReadyState.closed,
          ]);
          return;
        }
        final mixer = await MediaMixer.create();
        addTearDown(mixer.dispose);
        await mixer.screen!.resize(
          const ScreenObjectSize(width: 320, height: 240),
        );
        mixer.screen!.addChild(TextScreenObject()..value = 'HaishinKit');
        await mixer.startRunning();
        final sender = await StreamSession.create(
          url('whip'),
          StreamSessionMode.publish,
        );
        addTearDown(sender.dispose);
        await sender.setVideoSettings(
          VideoCodecSettings(
            width: 320,
            height: 240,
            frameInterval: codec == VideoCodec.h264 ? 1 : 2,
            codec: codec,
          ),
        );
        final publishing = logs
            .firstWhere((line) => line.contains('publishing'))
            .timeout(const Duration(seconds: 12));
        await Future.wait([sender.connect(), publishing], eagerError: true);
        final player = await StreamSession.create(
          url('whep'),
          StreamSessionMode.playback,
        );
        addTearDown(player.dispose);
        if (webrtc) await player.setVideoCodec(codec);
        await player.connect();
        await _checkVideo(player);
        await player.close();
        await sender.close();
        await mixer.stopRunning();
      },
      skip: relay.isEmpty || (webrtc ? !rtc : cert.isEmpty || key.isEmpty),
    );
  }
}

Future<void> _checkVideo(StreamSession player) async {
  final read = DesktopNative.library
      .lookupFunction<
        Pointer<Uint8> Function(Int32, Pointer<Int32>, Pointer<Int32>),
        Pointer<Uint8> Function(int, Pointer<Int32>, Pointer<Int32>)
      >('hk_frame');
  final size = DesktopNative.allocate(8).cast<Int32>();
  try {
    for (var retry = 0; retry < 300; retry++) {
      final pixels = read(player.memory!, size, size + 1);
      if (pixels != nullptr) {
        try {
          expect(size[0], 320);
          expect(size[1], 240);
          for (var i = 0; i < 320 * 240 * 4; i += 4) {
            if (pixels[i] > 120) return;
          }
        } finally {
          DesktopNative.free(pixels);
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    fail('No visible video frame received');
  } finally {
    DesktopNative.free(size.cast());
  }
}
