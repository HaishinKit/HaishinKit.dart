import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import '../../haishin_kit.dart';
import '../stream_session/platform_interface_stream_session.dart';
import 'native_library.dart';
import 'desktop_texture.dart';

typedef _Event = Void Function(Int32, Int32);
typedef _Notify = Pointer<NativeFunction<_Event>>;
typedef _Create = Int32 Function(Pointer<Uint8>, Int32, Int32, Int32, _Notify);
typedef _Command = Int32 Function(Int32);
typedef _Settings = Int32 Function(Int32, Pointer<Uint8>, Int32);

/// Dart peer for the session exports in HaishinKitFFI.
final class FfiStreamSession extends StreamSessionPlatformInterface {
  final _sessions = <int, _Session>{};

  static final _create = DesktopNative.library
      .lookupFunction<
        _Create,
        int Function(Pointer<Uint8>, int, int, int, _Notify)
      >('hk_create');
  static final _codecs = _command('hk_codecs');
  static final _connect = _command('hk_connect');
  static final _close = _command('hk_close');
  static final _dispose = _command('hk_dispose');
  static final _video = _settings('hk_video');
  static final _audio = _settings('hk_audio');

  static int Function(int) _command(String symbol) =>
      DesktopNative.library.lookupFunction<_Command, int Function(int)>(symbol);
  static int Function(int, Pointer<Uint8>, int) _settings(String symbol) =>
      DesktopNative.library
          .lookupFunction<_Settings, int Function(int, Pointer<Uint8>, int)>(
            symbol,
          );

  static Future<List<VideoCodec>> codecs(DynamicRangeMode range) async {
    // Driver and software encoder probes can block the calling thread.
    final mask = await Isolate.run(
      () => _codecs(range == DynamicRangeMode.hlg ? 1 : 0),
    );
    DesktopNative.check(mask, 'supportedVideoCodecs');
    return [
      for (final codec in VideoCodec.values)
        if (mask & (1 << codec.index) != 0) codec,
    ];
  }

  int create(String url, StreamSessionMode mode, DynamicRangeMode range) {
    final session = _Session();
    try {
      final id = DesktopNative.withUtf8(
        url,
        (data, length) => _create(
          data,
          length,
          mode == StreamSessionMode.publish ? 0 : 1,
          range == DynamicRangeMode.hlg ? 1 : 0,
          session.callback.nativeFunction,
        ),
      );
      DesktopNative.check(id, 'newSession');
      _sessions[id] = session;
      session.onDisposed = () => _sessions.remove(id);
      return id;
    } catch (_) {
      session.callback.close();
      rethrow;
    }
  }

  _Session _session(int? id) =>
      _sessions[id] ?? (throw StateError('StreamSession is disposed.'));

  @override
  Stream<StreamSessionReadyState> readyState(int? memory) =>
      _session(memory).events.stream;

  static Future<void> _apply(int id, String payload, bool video) async {
    // A live encoder runs on the mixer thread, which can be waiting on I/O.
    // Resolve the FFI function in the worker, never capture the session.
    final result = await Isolate.run(
      () => DesktopNative.withUtf8(
        payload,
        (data, length) => (video ? _video : _audio)(id, data, length),
      ),
    );
    DesktopNative.check(
      result,
      video ? 'setVideoSettings' : 'setAudioSettings',
    );
  }

  Future<void> _configure(Map<String, dynamic> params, bool video) {
    final id = params['memory'] as int;
    final payload = jsonEncode(params['settings']);
    return _session(id).configure(() => _apply(id, payload, video));
  }

  @override
  Future<void> setAudioSettings(Map<String, dynamic> params) async =>
      _configure(params, false);

  @override
  Future<void> setVideoSettings(Map<String, dynamic> params) async =>
      _configure(params, true);

  @override
  Future<int?> registerTexture(Map<String, dynamic> params) async {
    final id = params['memory'] as int;
    _session(id).ensureActive();
    return TextureHandle.acquire(id).id;
  }

  @override
  Future<int?> updateTexture(Map<String, dynamic> params) =>
      TextureHandle.lookup(params['memory'] as int);

  @override
  Future<void> unregisterTexture(Map<String, dynamic> params) =>
      TextureHandle.release(params['memory'] as int);

  @override
  Future<void> connect(Map<String, dynamic> params) async {
    final id = params['memory'] as int;
    await _session(id).submit(_Operation.connect, () => _connect(id));
  }

  @override
  Future<void> close(Map<String, dynamic> params) async {
    final id = params['memory'] as int;
    await _session(id).submit(_Operation.close, () => _close(id));
  }

  @override
  Future<void> dispose(Map<String, dynamic> params) async {
    final id = params['memory'] as int;
    try {
      await _sessions[id]?.submit(_Operation.dispose, () => _dispose(id));
    } finally {
      await TextureHandle.release(id, force: true);
    }
  }
}

enum _Operation { connect, close, dispose }

final class _Session {
  final events = StreamController<StreamSessionReadyState>.broadcast();
  late final callback = NativeCallable<_Event>.listener(_notify);
  late final void Function() onDisposed;
  final _pending = <_Operation, Completer<void>>{};
  Future<void> _tail = Future.value();
  _Operation? _last;
  Future<void>? _lastResult;

  void ensureActive() {
    if (_last == _Operation.dispose) {
      throw StateError('StreamSession is disposing.');
    }
  }

  Future<void> _enqueue(Future<void> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.catchError((Object _) {});
    return result;
  }

  Future<void> configure(Future<void> Function() task) {
    ensureActive();
    _last = null;
    return _enqueue(task);
  }

  Future<void> submit(_Operation operation, int Function() start) {
    if (operation != _Operation.dispose) ensureActive();
    if (_last == operation && _lastResult != null) return _lastResult!;
    _last = operation;
    final result = Completer<void>();
    _lastResult = result.future;
    unawaited(
      _enqueue(() async {
        try {
          final response = _dispatch(operation, start);
          result.complete(response);
          // Let close/dispose cancel an in-flight connection. Wait for a close
          // before dispatching a subsequent connect on the same native handle.
          if (operation != _Operation.connect) await response;
        } catch (error, stack) {
          if (!result.isCompleted) result.completeError(error, stack);
        }
      }),
    );
    return result.future.whenComplete(() {
      if (_lastResult == result.future) _lastResult = null;
    });
  }

  Future<void> _dispatch(_Operation operation, int Function() start) {
    final pending = _pending[operation];
    if (pending != null) return pending.future;
    // NativeCallable.listener dispatches asynchronously on this isolate.
    DesktopNative.check(start(), operation.name);
    final request = Completer<void>();
    _pending[operation] = request;
    return request.future;
  }

  void _complete(_Operation operation, int result) {
    final request = _pending.remove(operation);
    if (result == 0) {
      request?.complete();
    } else {
      request?.completeError(DesktopNative.error(result, operation.name));
    }
  }

  void _notify(int kind, int value) {
    switch (kind) {
      case 0:
        // Only this terminal notification guarantees no more native calls.
        callback.close();
        onDisposed();
        _complete(_Operation.connect, -4);
        _complete(_Operation.close, -4);
        _complete(_Operation.dispose, value);
        unawaited(events.close());
      case 1:
        events.add(switch (value) {
          1 => StreamSessionReadyState.connecting,
          2 => StreamSessionReadyState.open,
          3 => StreamSessionReadyState.closing,
          4 => StreamSessionReadyState.closed,
          _ => throw StateError('Unknown native session state: $value'),
        });
      case 2:
        _complete(_Operation.connect, value);
      case 3:
        _complete(_Operation.close, value);
      case 4:
        events.addError(DesktopNative.error(value, 'stream'));
    }
  }
}
