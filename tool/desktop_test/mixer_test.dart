import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:haishin_kit/haishin_kit.dart';
import 'package:haishin_kit/src/desktop/native_library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HaishinKitDesktop.registerWith();

  final videoFile = File('example/videos/SampleVideo_360x240_5mb.mp4');
  const relay = String.fromEnvironment('HAISHINKIT_MEDIAMTX');
  const srt = bool.fromEnvironment('HAISHINKIT_TEST_SRT');
  const hdr = String.fromEnvironment('HAISHINKIT_TEST_HLG');
  const range = hdr == '' ? DynamicRangeMode.sdr : DynamicRangeMode.hlg;
  final transport = srt ? 'SRT' : 'RTMP';
  test('publish and play a local clip over $transport', () async {
    final dir = await Directory.systemTemp.createTemp('haishin_relay_');
    addTearDown(() => dir.delete(recursive: true));
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    final config = File.fromUri(dir.uri.resolve('relay.yml'));
    await config.writeAsString('''
rtsp: false
hls: false
webrtc: false
srt: $srt
srtAddress: 127.0.0.1:$port
moq: false
rtmp: ${!srt}
rtmpAddress: 127.0.0.1:$port
paths:
  live/test:
''');
    final process = await Process.start(relay, [config.path]);
    addTearDown(() async {
      process.kill();
      await process.exitCode;
    });
    process.stderr.transform(utf8.decoder).listen(printOnFailure);
    final logs = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .asBroadcastStream();
    logs.listen(printOnFailure);
    await logs
        .firstWhere(
          (line) =>
              line.contains(transport) && line.contains('127.0.0.1:$port'),
        )
        .timeout(const Duration(seconds: 5));
    String url(String action) => srt
        ? 'srt://127.0.0.1:$port?streamid=$action:live/test'
        : 'rtmp://127.0.0.1:$port/live/test';
    final codec = hdr.isEmpty ? VideoCodec.h264 : VideoCodec.values.byName(hdr);
    if (hdr.isNotEmpty) {
      expect(
        await HaishinKitPlatformInterface.instance.supportedVideoCodecs(
          dynamicRangeMode: range,
        ),
        contains(codec),
      );
    }
    final mixer = await MediaMixer.create(
      options: const MediaMixerOptions(dynamicRangeMode: range),
    );
    addTearDown(mixer.dispose);
    await mixer.screen!.resize(const ScreenObjectSize(width: 320, height: 240));
    mixer.screen!.addChild(
      AssetScreenObject()..source = videoFile.absolute.uri.toString(),
    );
    await mixer.startRunning();
    final sender = await StreamSession.create(
      url('publish'),
      StreamSessionMode.publish,
      dynamicRangeMode: range,
    );
    addTearDown(sender.dispose);
    await sender.setVideoSettings(
      VideoCodecSettings(
        width: 320,
        height: 240,
        frameInterval: 1,
        codec: codec,
      ),
    );
    final publishing = logs.firstWhere((line) => line.contains('publishing'));
    await sender.connect();
    await publishing.timeout(const Duration(seconds: 8));
    final player = await StreamSession.create(
      url('read'),
      StreamSessionMode.playback,
      dynamicRangeMode: range,
    );
    addTearDown(player.dispose);
    await player.connect();
    await _expectFrame(player, asset: true);
    final depth = DesktopNative.library
        .lookupFunction<Int32 Function(Int32), int Function(int)>(
          'hk_frame_depth',
        );
    expect(depth(player.memory!), hdr.isEmpty ? 8 : 10);
    await player.close();
    expect(depth(player.memory!), 0);
    if (!srt && hdr.isEmpty) {
      final closed = sender.readyState.firstWhere(
        (state) => state == StreamSessionReadyState.closed,
      );
      process.kill();
      await closed.timeout(const Duration(seconds: 8));
      await sender.setVideoSize(width: 640, height: 360);
      await mixer.screen!.resize(
        const ScreenObjectSize(width: 640, height: 360),
      );
      await _expectFrame(sender, asset: true, width: 640, height: 360);
    } else {
      await sender.close();
    }
  }, skip: relay.isEmpty);
  test(
    'plays a cached MP4 and releases its temporary file',
    () async {
      final mixer = await MediaMixer.create();
      final session = await StreamSession.create(
        'rtmp://127.0.0.1/live/asset',
        StreamSessionMode.publish,
      );
      final screen = mixer.screen!;
      late File cached;
      try {
        await screen.resize(const ScreenObjectSize(width: 320, height: 240));
        final source = await screen.cacheAsset(await videoFile.readAsBytes());
        cached = File.fromUri(Uri.parse(source));
        expect(await cached.exists(), isTrue);
        final asset = AssetScreenObject()..source = source;
        screen.addChild(asset);
        await mixer.startRunning();
        await _expectFrame(session, asset: true);
        final archive = await screen.exportScene();
        screen.removeChild(asset);
        expect(await screen.getBounds(), isEmpty);
        await screen.importScene(archive);
        final clip = screen.children.singleWhere(
          (node) => node.type == 'asset',
        );
        final restored = File.fromUri(Uri.parse(clip.elements['source']!));
        expect(restored.path, isNot(cached.path));
        expect(await restored.length(), await cached.length());
      } finally {
        await session.dispose();
        await mixer.dispose();
      }
      expect(await cached.exists(), isFalse);
    },
    skip:
        !videoFile.existsSync() ||
        (!Platform.isWindows &&
            !const bool.fromEnvironment('HAISHINKIT_TEST_H264')),
  );

  test('mixes overlays into native NV12 frames without a camera', () async {
    final mixer = await MediaMixer.create();
    final screen = mixer.screen!;
    final session = await StreamSession.create(
      'rtmp://127.0.0.1/live/preview',
      StreamSessionMode.publish,
    );
    try {
      await screen.resize(const ScreenObjectSize(width: 320, height: 180));
      final label = TextScreenObject()
        ..value = 'HaishinKit'
        ..fontSize = 20
        ..verticalAlignment = VerticalAlignment.bottom;
      final video = VideoScreenObject()
        ..track = 1
        ..size = const ScreenObjectSize(width: 64, height: 64)
        ..horizontalAlignment = HorizontalAlignment.right;
      final recorder = PictureRecorder();
      Canvas(recorder).drawColor(const Color(0xffff0000), BlendMode.src);
      final picture = recorder.endRecording();
      final frame = await picture.toImage(16, 16);
      final png = await frame.toByteData(format: ImageByteFormat.png);
      frame.dispose();
      picture.dispose();
      final logo = ImageScreenObject()
        ..setImage(ImageScreenObjectFormat.png, png!.buffer);
      screen.addChild(label);
      screen.addChild(video);
      screen.addChild(logo);
      final bounds = await screen.getBounds();
      expect(bounds[label.id]!.bottom, 180);
      expect(bounds[video.id], const Rect.fromLTWH(256, 0, 64, 64));
      expect(bounds[logo.id], const Rect.fromLTWH(0, 0, 16, 16));
      await mixer.startRunning();
      await _expectFrame(session);
      final archive = await screen.exportScene();
      Future<void> checkPassthrough() async {
        // Without a camera on track 1, passthrough must not leak overlays.
        mixer.videoMixerSettings = const VideoMixerSettings(
          mode: VideoRenderingMode.passthrough,
          mainTrack: 1,
        );
        await mixer.startRunning(); // Wait for the queued settings update.
        final size = DesktopNative.allocate(8).cast<Int32>();
        try {
          final read = DesktopNative.library
              .lookupFunction<
                Pointer<Uint8> Function(Int32, Pointer<Int32>, Pointer<Int32>),
                Pointer<Uint8> Function(int, Pointer<Int32>, Pointer<Int32>)
              >('hk_frame');
          final pixels = read(session.memory!, size, size + 1);
          if (pixels != nullptr) DesktopNative.free(pixels);
          expect(pixels, nullptr);
        } finally {
          DesktopNative.free(size.cast());
        }
        mixer.videoMixerSettings = const VideoMixerSettings(mainTrack: 1);
        await _expectFrame(session);
      }

      await checkPassthrough();
      logo.isVisible = false;
      screen.removeChild(label);
      await screen.resize(const ScreenObjectSize(width: 480, height: 272));
      final resized = await screen.getBounds();
      expect(resized.keys, [video.id]);
      expect(resized[video.id]!.right, 480);
      await screen.importScene(archive);
      await _expectFrame(session);
      await checkPassthrough();
      await mixer.stopRunning();
    } finally {
      await session.dispose();
      await mixer.dispose();
    }
  });
}

Future<void> _expectFrame(
  StreamSession session, {
  bool asset = false,
  int width = 320,
  int? height,
}) async {
  final read = DesktopNative.library
      .lookupFunction<
        Pointer<Uint8> Function(Int32, Pointer<Int32>, Pointer<Int32>),
        Pointer<Uint8> Function(int, Pointer<Int32>, Pointer<Int32>)
      >('hk_frame');
  final size = DesktopNative.allocate(8).cast<Int32>();
  try {
    for (var retry = 0; retry < 300; retry++) {
      final pixels = read(session.memory!, size, size + 1);
      if (pixels != nullptr) {
        try {
          expect(size[0], width);
          expect(size[1], height ?? (asset ? 240 : 180));
          if (asset) {
            // The decoder warms up asynchronously. Ignore the blank canvas.
            for (var i = 0; i < size[0] * size[1] * 4; i += 4) {
              if (pixels[i] > 30) return;
            }
          } else {
            expect(pixels[0], greaterThan(200));
            expect(pixels[1], lessThan(35));
            expect(pixels[2], lessThan(35));
            return;
          }
        } finally {
          DesktopNative.free(pixels);
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('No frame received');
  } finally {
    DesktopNative.free(size.cast());
  }
}
