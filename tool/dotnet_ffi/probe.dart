import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

typedef _Event = Void Function(Int32, Int32);
typedef _Notify = Pointer<NativeFunction<_Event>>;
typedef _Start = Int32 Function(Pointer<Uint8>, Int32, _Notify);
typedef _Run = int Function(Pointer<Uint8>, int, _Notify);

final class _Probe {
  _Probe(DynamicLibrary library)
    : allocate = library
          .lookupFunction<
            Pointer<Uint8> Function(Int32),
            Pointer<Uint8> Function(int)
          >('hk_probe_alloc'),
      free = library
          .lookupFunction<
            Void Function(Pointer<Uint8>),
            void Function(Pointer<Uint8>)
          >('hk_probe_free'),
      start = library.lookupFunction<_Start, _Run>('hk_probe_rtmp');

  final Pointer<Uint8> Function(int) allocate;
  final void Function(Pointer<Uint8>) free;
  final _Run start;

  Future<void> run(Uint8List frame) async {
    final states = <String>[];
    final done = Completer<int>();
    final notify = NativeCallable<_Event>.listener((int kind, int value) {
      if (kind == 0) {
        done.complete(value);
        return;
      }
      const names = {1: 'connecting', 2: 'open', 3: 'closing', 4: 'closed'};
      states.add(names[value] ?? 'unknown($value)');
    });
    try {
      final data = allocate(frame.length);
      if (data == nullptr) throw StateError('Allocation failed.');
      try {
        data.asTypedList(frame.length).setAll(0, frame);
        if (start(data, frame.length, notify.nativeFunction) != 0) {
          throw StateError('Could not start the native probe.');
        }
      } finally {
        // The native worker owns a copy by the time start returns.
        free(data);
      }
      final received = await done.future;
      if (received == -1) throw TimeoutException('RTMP probe timed out.');
      if (received != frame.length) {
        throw StateError('RTMP probe failed ($received). States: $states');
      }
      final trace = states.join(' -> ');
      if (trace != 'connecting -> open -> closing -> closed') {
        throw StateError('Unexpected publisher states: $trace');
      }
      stdout.writeln('PASS  $trace  |  VP8 $received bytes matched');
    } finally {
      // Only the terminal event guarantees no more calls from .NET workers.
      notify.close();
    }
  }
}

Future<void> main() async {
  final suffix = Platform.isWindows
      ? 'dll'
      : Platform.isLinux
      ? 'so'
      : 'dylib';
  final path = File('build/HkRtmpProbe.$suffix').absolute.path;
  // Native AOT libraries must remain loaded for the lifetime of the process.
  final probe = _Probe(DynamicLibrary.open(path));
  // One red 160x96 VP8 keyframe, generated with FFmpeg/libvpx without IVF headers.
  final frame = base64Decode(
    'MAYAnQEqoABgAABHCIWFiIWEiAICAnWqA/gD+gIGypPghqqTXcQ6qk13EOqpNdxD'
    'qqTXcQ6qk13EGAD+/W7z/+OZNzDE/45t//FhPA4oyP/xUQA=',
  );
  stdout.writeln('Dart ${Platform.version} | ${Abi.current()}');
  await probe.run(frame);
  await probe.run(frame);
}
