import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:haishin_kit/haishin_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HaishinKitDesktop.registerWith();
  const relay = String.fromEnvironment('HAISHINKIT_MEDIAMTX');
  const pulse = String.fromEnvironment('HAISHINKIT_VIRTUAL_PULSE');
  test('virtual microphone to RTMP AAC to virtual speaker', () async {
    // Refuse to capture if the test-only daemon or its topology is absent.
    expect(Platform.environment['PULSE_SERVER'], pulse);
    expect(pulse, startsWith('unix:/'));
    for (final kind in ['sources', 'sinks']) {
      final devices = await Process.run('pactl', ['list', 'short', kind]);
      expect(devices.exitCode, 0);
      final rows = const LineSplitter().convert(devices.stdout as String);
      expect(
        rows.map((line) => line.split('\t')[1]),
        kind == 'sources'
            ? ['speaker.monitor', 'tone.monitor', 'decoy', 'virtual_mic']
            : ['speaker', 'tone'],
      );
      expect(
        rows.every(
          (line) =>
              line.contains('module-null-sink.c') ||
              line.contains('module-remap-source.c'),
        ),
        isTrue,
      );
    }
    final dir = await Directory.systemTemp.createTemp('haishin_audio_');
    addTearDown(() => dir.delete(recursive: true));
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    final config = File.fromUri(dir.uri.resolve('relay.yml'));
    await config.writeAsString('''
rtsp: false
hls: false
srt: false
moq: false
webrtc: false
rtmpAddress: 127.0.0.1:$port
paths:
  live/test:
''');
    final server = await _start(relay, [config.path]);
    final logs = server.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .asBroadcastStream();
    logs.listen(printOnFailure);
    await logs
        .firstWhere((line) => line.contains('127.0.0.1:$port'))
        .timeout(const Duration(seconds: 5));

    const multi = bool.fromEnvironment('HAISHINKIT_TEST_MULTI_AUDIO');
    final mixer = await MediaMixer.create(
      options: const MediaMixerOptions(multiTrackAudioMixingEnabled: multi),
    );
    addTearDown(mixer.dispose);
    mixer.screen!.addChild(TextScreenObject()..value = 'Audio test');
    mixer.audioMixerSettings = const AudioMixerSettings(
      mainTrack: 3,
      sampleRate: 44100,
    );
    final track = multi ? 2 : 3;
    await expectLater(
      mixer.attachAudio(track, AudioSource(sampleRate: 48000)),
      throwsA(isA<MediaMixerFailedToAttachException>()),
    );
    await mixer.attachAudio(track, AudioSource());
    // Recreating the mixer must reconnect the microphone at the new rate.
    mixer.audioMixerSettings = mixer.audioMixerSettings.copyWith(
      sampleRate: 48000,
    );
    await mixer.startRunning();
    final url = 'rtmp://127.0.0.1:$port/live/test';
    final sender = await StreamSession.create(url, StreamSessionMode.publish);
    addTearDown(sender.dispose);
    final publishing = logs.firstWhere((line) => line.contains('publishing'));
    await sender.connect();
    await publishing.timeout(const Duration(seconds: 8));
    final player = await StreamSession.create(url, StreamSessionMode.playback);
    addTearDown(player.dispose);
    await player.connect();

    const pcm = [
      '--raw',
      '--format=s16le',
      '--rate=48000',
      '--channels=2',
      '--latency-msec=50',
    ];
    final speaker = await _start('pacat', [
      '--record',
      '--device=speaker.monitor',
      ...pcm,
    ]);
    final blocks = StreamController<Int16List>.broadcast();
    addTearDown(blocks.close);
    Future<void> waitFor(bool Function(Int16List) matches) async {
      await blocks.stream
          .firstWhere(matches)
          .timeout(const Duration(seconds: 8));
    }

    bool silent(Int16List samples) => samples.every((v) => v.abs() < 150);
    final data = BytesBuilder(copy: false);
    final subscription = speaker.stdout.listen((chunk) {
      data.add(chunk);
      if (data.length >= 24000 * 4) {
        blocks.add(data.takeBytes().buffer.asInt16List());
      }
    });
    addTearDown(subscription.cancel);
    final sample = File.fromUri(dir.uri.resolve('tone.raw'));
    final sink = sample.openWrite();
    final tone = Int16List(48000 * 2);
    for (var i = 0; i < 48000; i++) {
      tone[2 * i] = tone[2 * i + 1] = (12000 * sin(2 * pi * i / 48)).round();
    }
    for (var i = 0; i < 40; i++) {
      sink.add(tone.buffer.asUint8List());
    }
    await sink.close();
    // A file lets us stop the player without breaking a pending stdin write.
    await _start('pacat', ['--playback', '--device=tone', ...pcm, sample.path]);
    await waitFor(_hasTone);
    if (!multi) {
      mixer.audioMixerSettings = mixer.audioMixerSettings.copyWith(
        mainTrack: 0,
      );
      await waitFor(silent);
      mixer.audioMixerSettings = mixer.audioMixerSettings.copyWith(
        mainTrack: 3,
      );
      await waitFor(_hasTone);
    }
    mixer.audioMixerSettings = mixer.audioMixerSettings.copyWith(isMuted: true);
    await waitFor(silent);
    mixer.audioMixerSettings = mixer.audioMixerSettings.copyWith(
      isMuted: false,
    );
    await waitFor(_hasTone);
    await player.close();
    await sender.close();
    await mixer.stopRunning();
  }, skip: !Platform.isLinux || pulse.isEmpty || relay.isEmpty);
}

Future<Process> _start(String command, List<String> args) async {
  final process = await Process.start(command, args);
  process.stderr.transform(utf8.decoder).listen(printOnFailure);
  addTearDown(() async {
    process.kill();
    await process.exitCode;
  });
  return process;
}

// Require the 1 kHz component to explain most of the signal energy in
// several 50 ms windows. A silent stream or a brief click cannot pass.
bool _hasTone(Int16List samples) {
  const length = 2400;
  var matches = 0;
  for (
    var start = 0;
    start + 2 * length <= samples.length;
    start += 2 * length
  ) {
    double real = 0, imag = 0, energy = 0;
    for (var j = 0; j < length; j++) {
      final value = samples[start + 2 * j].toDouble();
      real += value * cos(2 * pi * j / 48);
      imag += value * sin(2 * pi * j / 48);
      energy += value * value;
    }
    if (energy > length * 1000 * 1000 &&
        2 * (real * real + imag * imag) > 0.6 * energy * length) {
      matches++;
    }
  }
  return matches >= 4;
}
