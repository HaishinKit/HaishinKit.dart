import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';

/// Shared Native AOT library. It must stay loaded until process exit.
abstract final class DesktopNative {
  static const _override = String.fromEnvironment('HAISHINKIT_LIBRARY');
  static final library = DynamicLibrary.open(
    _override.isNotEmpty
        ? _override
        : File(Platform.resolvedExecutable).parent.uri
              .resolve(
                Platform.isWindows
                    ? 'HaishinKitFFI.dll'
                    : 'lib/HaishinKitFFI.so',
              )
              .toFilePath(),
  );

  static final allocate = library
      .lookupFunction<
        Pointer<Uint8> Function(Int32),
        Pointer<Uint8> Function(int)
      >('hk_alloc');
  static final free = library
      .lookupFunction<
        Void Function(Pointer<Uint8>),
        void Function(Pointer<Uint8>)
      >('hk_free');

  static int withUtf8(String value, int Function(Pointer<Uint8>, int) call) {
    final bytes = utf8.encode(value);
    final data = allocate(bytes.isEmpty ? 1 : bytes.length);
    if (data == nullptr) throw StateError('Native allocation failed.');
    try {
      data.asTypedList(bytes.length).setAll(0, bytes);
      return call(data, bytes.length);
    } finally {
      free(data);
    }
  }

  static PlatformException error(int result, String operation) {
    final reason = switch (result) {
      -1 => 'Invalid argument or session',
      -2 => 'Unsupported configuration',
      -4 => 'Operation cancelled',
      _ => 'Native operation failed',
    };
    return PlatformException(
      code: operation == 'connect'
          ? 'CONNECT_FAILED'
          : switch (result) {
              -1 => 'INVALID_ARGUMENT',
              -2 => 'UNSUPPORTED',
              -4 => 'CANCELLED',
              _ => 'NATIVE_FAILED',
            },
      message: '$operation: $reason ($result)',
    );
  }

  static void check(int result, String operation) {
    if (result < 0) throw error(result, operation);
  }
}
