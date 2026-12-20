import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';

import '../desktop/native_library.dart';
import 'dynamic_range_mode.dart';
import 'media_mixer_options.dart';
import 'platform_interface_media_mixer.dart';
import 'video_source.dart';

typedef _NativeCommand = Int32 Function(Pointer<Uint8>, Int32);
typedef _Command = int Function(Pointer<Uint8>, int);

final _command = DesktopNative.library.lookupFunction<_NativeCommand, _Command>(
  'hk_mixer',
);

int _invoke(String payload) => DesktopNative.withUtf8(payload, _command);

Future<String?> _queryAudio(String tool, List<String> args) async {
  try {
    final result = await Process.run(tool, args).timeout(
      const Duration(seconds: 2),
      onTimeout: () => ProcessResult(0, 1, '', ''),
    );
    final text = (result.stdout as String).trim();
    return result.exitCode == 0 && text.isNotEmpty ? text : null;
  } on ProcessException {
    return null;
  }
}

// Run child processes from Dart, where the host VM handles SIGCHLD.
Future<Map<String, String>> _linuxMicrophones() async {
  final override = Platform.environment['PULSE_SOURCE'];
  if (override != null &&
      override.isNotEmpty &&
      override != '@DEFAULT_SOURCE@') {
    return {'pulseDefault': override};
  }
  final pulse = await _queryAudio('pactl', ['get-default-source']);
  final info = await _queryAudio('wpctl', [
    'inspect',
    '@DEFAULT_AUDIO_SOURCE@',
  ]);
  final node = RegExp(
    r'^\s*\*?\s*node\.name\s*=\s*"([^"]+)"',
    multiLine: true,
  ).firstMatch(info ?? '')?.group(1);
  return {'pulseDefault': ?pulse, 'pipeWireDefault': ?node};
}

List<VideoSource> _listCameras() {
  const capacity = 1024 * 1024;
  final cameras = DesktopNative.library
      .lookupFunction<_NativeCommand, _Command>('hk_cameras');
  final data = DesktopNative.allocate(capacity);
  if (data == nullptr) throw StateError('Native allocation failed.');
  try {
    final size = cameras(data, capacity);
    DesktopNative.check(size, 'videoSources');
    final devices = jsonDecode(utf8.decode(data.asTypedList(size))) as List;
    return devices
        .cast<Map<String, dynamic>>()
        .map(VideoSource.fromJson)
        .toList();
  } finally {
    DesktopNative.free(data);
  }
}

/// Keep blocking device operations off the UI isolate. Serialize per mixer
/// because property setters and Screen.resize can run before a prior await.
final class FfiMediaMixer extends MediaMixerPlatformInterface {
  FfiMediaMixer._();
  static final instance = FfiMediaMixer._();
  final _pending = <int, Future<void>>{};

  Future<List<VideoSource>> get videoSources => Isolate.run(_listCameras);

  Future<int> newMediaMixer(MediaMixerOptions options) async {
    final id = _invoke(
      jsonEncode({
        'operation': 'create',
        'hlg': options.dynamicRangeMode == DynamicRangeMode.hlg,
        'multiTrackAudio': options.multiTrackAudioMixingEnabled,
      }),
    );
    DesktopNative.check(id, 'newMediaMixer');
    _pending[id] = Future.value();
    return id;
  }

  Future<int> newScreen(int? mixer) async {
    if (mixer == null || !_pending.containsKey(mixer)) {
      throw StateError('Invalid mixer');
    }
    return mixer;
  }

  Future<void> _send(String operation, Map<String, dynamic> params) {
    final id = params['memory'] as int;

    final value = params['value'];
    final payload = jsonEncode({
      'operation': operation,
      ...params,
      if (value is String) 'value': jsonDecode(value),
    });
    return enqueue(
      id,
      () => _run(operation, payload),
      dispose: operation == 'dispose',
    );
  }

  Future<void> enqueue(
    int id,
    Future<void> Function() task, {
    bool dispose = false,
  }) {
    final previous = _pending[id];
    if (previous == null) throw StateError('Disposed mixer');
    final request = previous.then((_) => task());
    if (dispose) {
      _pending.remove(id);
    } else {
      // Keep the queue usable after a failed device update. The separate
      // future returned below still reports errors from fire-and-forget setters.
      _pending[id] = request.catchError((Object _) {});
    }
    return request.then<void>((_) {});
  }

  static Future<void> _run(String operation, String payload) async {
    final result = await Isolate.run(() => _invoke(payload));
    if (result < 0 &&
        (operation == 'attachAudio' || operation == 'attachVideo')) {
      throw PlatformException(
        code: 'FAILED_TO_ATTACH',
        message: DesktopNative.error(result, operation).message,
      );
    }
    DesktopNative.check(result, operation);
  }

  @override
  Future<void> attachAudio(Map<String, dynamic> params) {
    final source = params['source'];
    if (!Platform.isLinux || source == null) {
      return _send('attachAudio', params);
    }
    return enqueue(params['memory'] as int, () async {
      await _run(
        'attachAudio',
        jsonEncode({
          'operation': 'attachAudio',
          ...params,
          'source': {...source as Map, ...await _linuxMicrophones()},
        }),
      );
    });
  }

  @override
  Future<void> attachVideo(Map<String, dynamic> params) =>
      _send('attachVideo', params);
  @override
  Future<void> setAudioMixerSettings(Map<String, dynamic> params) =>
      _send('audioSettings', params);
  @override
  Future<void> setVideoMixerSettings(Map<String, dynamic> params) =>
      _send('videoSettings', params);
  @override
  Future<void> setFrameRate(Map<String, dynamic> params) =>
      _send('frameRate', params);
  @override
  Future<void> setSessionPreset(Map<String, dynamic> params) =>
      throw UnsupportedError(
        'Capture session presets require Apple platforms.',
      );
  @override
  Future<void> setScreenSettings(Map<String, dynamic> params) =>
      _send('resize', params);
  @override
  Future<void> startRunning(Map<String, dynamic> params) =>
      _send('start', params);
  @override
  Future<void> stopRunning(Map<String, dynamic> params) =>
      _send('stop', params);
  @override
  Future<void> dispose(Map<String, dynamic> params) => _send('dispose', params);
}
