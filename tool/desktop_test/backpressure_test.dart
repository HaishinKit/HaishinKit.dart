import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:haishin_kit/haishin_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HaishinKitDesktop.registerWith();

  test('close releases a publisher whose peer stopped reading', () async {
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
    server.stderr.transform(utf8.decoder).listen(printOnFailure);
    addTearDown(() async {
      server.stdin.writeln();
      await server.stdin.close();
      await server.exitCode;
    });
    final lines = StreamIterator(
      server.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .where((s) => s.startsWith('rtmp://') || s == 'FRAME'),
    );
    addTearDown(lines.cancel);
    expect(await lines.moveNext(), isTrue);
    final endpoint = Uri.parse(lines.current);
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final upstream = await Socket.connect(endpoint.host, endpoint.port);
    final ready = Completer<StreamSubscription<Uint8List>>();
    Socket? peer;
    proxy.listen((socket) {
      peer = socket;
      upstream.listen(socket.add, onError: (_) {});
      ready.complete(socket.listen(upstream.add, onError: (_) {}));
    });
    final mixer = await MediaMixer.create();
    final session = await StreamSession.create(
      endpoint.replace(port: proxy.port).toString(),
      StreamSessionMode.publish,
    );
    try {
      final screen = mixer.screen!;
      await screen.resize(const ScreenObjectSize(width: 640, height: 360));
      screen.addChild(
        AssetScreenObject()
          ..source = File(
            'example/videos/SampleVideo_360x240_5mb.mp4',
          ).absolute.uri.toString(),
      );
      await mixer.startRunning();
      await session.setVideoSettings(
        const VideoCodecSettings(
          width: 640,
          height: 360,
          bitrate: 8000000,
          frameInterval: 1,
        ),
      );
      await session.connect();
      expect(
        await lines.moveNext().timeout(const Duration(seconds: 10)),
        isTrue,
      );
      expect(lines.current, 'FRAME');
      (await ready.future).pause();
      await Future<void>.delayed(const Duration(seconds: 6));
      final clock = Stopwatch()..start();
      final saving = screen.exportScene();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
      // Allow the SDK's 5 s transport-close deadline in addition to the
      // bridge's 1 s grace period and scheduling time.
      await session.close().timeout(const Duration(seconds: 9));
      expect(await saving.timeout(const Duration(seconds: 5)), isNotEmpty);
      await screen.resize(const ScreenObjectSize(width: 320, height: 180));
    } finally {
      peer?.destroy();
      upstream.destroy();
      await proxy.close();
      await session.dispose();
      await mixer.dispose();
    }
  }, skip: !const bool.fromEnvironment('HAISHINKIT_TEST_BACKPRESSURE'));
}
