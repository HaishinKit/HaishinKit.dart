import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../desktop/native_library.dart';
import 'screen_object_snapshot.dart';
import 'screen_object_size.dart';

final _convert = DesktopNative.library
    .lookupFunction<
      Int32 Function(Int32, Pointer<Uint8>, Int32, Pointer<Pointer<Uint8>>),
      int Function(int, Pointer<Uint8>, int, Pointer<Pointer<Uint8>>)
    >('hk_scene');

Future<Uint8List> convertScene(Uint8List input, {required bool read}) =>
    Isolate.run(() {
      if (input.isEmpty || input.length > (read ? 32 : 48) * 1024 * 1024) {
        throw const FormatException('Invalid scene size');
      }
      final data = DesktopNative.allocate(input.length);
      if (data == nullptr) throw StateError('Scene allocation failed');
      try {
        final output = DesktopNative.allocate(
          sizeOf<IntPtr>(),
        ).cast<Pointer<Uint8>>();
        if (output == nullptr) throw StateError('Scene allocation failed');
        try {
          data.asTypedList(input.length).setAll(0, input);
          final size = _convert(read ? 1 : 0, data, input.length, output);
          DesktopNative.check(size, 'scene');
          try {
            return Uint8List.fromList(output.value.asTypedList(size));
          } finally {
            DesktopNative.free(output.value);
          }
        } finally {
          DesktopNative.free(output.cast());
        }
      } finally {
        DesktopNative.free(data);
      }
    });

/// Preserve the original ledger and aliases even after a child is removed.
/// Only resource bytes from the archive can be opened during an import.
final class DesktopScene {
  DesktopScene(this.root, [this.metadata = const {}]);
  final ScreenObjectSnapshot root;
  final Map<String, dynamic> metadata;
  final imageSizes = <String, ScreenObjectSize>{};
  final _original = <String, (String, String)>{};

  Future<Uint8List> encode(ScreenObjectSnapshot current) async {
    var remaining = 32 * 1024 * 1024;
    Future<ScreenObjectSnapshot> visit(ScreenObjectSnapshot node) async {
      final children = <ScreenObjectSnapshot>[];
      for (final child in node.children) {
        children.add(await visit(child));
      }
      node = node.copyWith(children: children);
      final source = node.elements['source'] ?? '';
      if (source.isEmpty || (node.type != 'asset' && node.type != 'image')) {
        return node;
      }
      final original = _original[node.id];
      String embedded;
      if (original != null && original.$1 == source) {
        embedded = original.$2;
      } else if (node.type == 'asset') {
        final uri = Uri.parse(source);
        if (uri.scheme != 'file' || uri.host.isNotEmpty) {
          throw ArgumentError('A local file URI is required.');
        }
        final mime = switch (uri.path.split('.').last.toLowerCase()) {
          'mp4' => 'video/mp4',
          'm4v' => 'video/x-m4v',
          'ts' => 'video/mp2t',
          _ => throw UnsupportedError('Unsupported scene video format'),
        };
        final file = File.fromUri(uri);
        if (await file.length() > remaining) {
          throw ArgumentError('Scene media exceeds 32 MiB');
        }
        final data = await file.readAsBytes();
        remaining -= data.length;
        embedded = Uri.dataFromBytes(data, mimeType: mime).toString();
      } else {
        return node;
      }
      return node.copyWith(elements: {...node.elements, 'source': embedded});
    }

    final snapshot = await visit(current);
    return convertScene(
      utf8.encode(jsonEncode({...metadata, ...snapshot.toJson()})),
      read: false,
    );
  }
}

Future<DesktopScene> decodeScene(
  Uint8List bytes,
  Future<String> Function(Uint8List, String) cache,
) async {
  final data = await convertScene(bytes, read: true);
  final json = jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
  final root = ScreenObjectSnapshot.fromJson(json);
  final size = root.size;
  if (size.width < 2 ||
      size.height < 2 ||
      size.width > 4096 ||
      size.height > 4096 ||
      size.width * size.height > 8388608 ||
      size.width.isOdd ||
      size.height.isOdd) {
    throw const FormatException('Unsupported scene dimensions');
  }
  final resources = json['resources'] as Map<String, dynamic>;
  final metadata = {
    'resources': resources,
    if (json.containsKey('rights')) 'rights': json['rights'],
  };
  final ids = <String>{};
  final aliases = <String, (String, String)>{};
  final cached = <String, String>{};
  var pixels = 0;
  final imageSizes = <String, ScreenObjectSize>{};
  var videoCount = 0;
  var imageBytes = 0;
  Future<ScreenObjectSnapshot> visit(ScreenObjectSnapshot node) async {
    if (!ids.add(node.id) ||
        node.size.width < 0 ||
        node.size.width > 4096 ||
        node.size.height < 0 ||
        node.size.height > 4096 ||
        node.cornerRadius < 0 ||
        node.horizontalAlignment < 0 ||
        node.horizontalAlignment > 2 ||
        node.verticalAlignment < 0 ||
        node.verticalAlignment > 2) {
      throw const FormatException('Invalid scene layout');
    }
    final children = <ScreenObjectSnapshot>[];
    for (final child in node.children) {
      children.add(await visit(child));
    }
    node = node.copyWith(children: children);
    if (node.type == 'text') {
      final font = double.tryParse(node.elements['fontSize'] ?? '32');
      if (font == null || !font.isFinite || font <= 0 || font > 4096) {
        throw const FormatException('Invalid text size');
      }
    }
    if (node.type == 'asset' && ++videoCount > 4) {
      throw const FormatException('Too many video assets');
    }
    final source = node.elements['source'] ?? '';
    if (source.isEmpty || (node.type != 'asset' && node.type != 'image')) {
      return node;
    }
    var local = source;
    if (source.startsWith('media/')) {
      final entry = resources[source.substring(6)];
      if (entry == null) throw const FormatException('Unknown media reference');
      final extension = (entry['extension'] as String).toLowerCase();
      if (node.type == 'asset') {
        if (!const {'.mp4', '.m4v', '.ts'}.contains(extension)) {
          throw const FormatException('Unsupported embedded media');
        }
        local = cached[source] ??= await cache(
          base64Decode(entry['bytes']),
          extension.substring(1),
        );
      } else {
        imageBytes += (entry['bytes'] as String).length;
        if (imageBytes > 48 * 1024 * 1024) {
          throw const FormatException('Expanded scene exceeds 48 MiB');
        }
        final mime = extension == '.jpg' || extension == '.jpeg'
            ? 'jpeg'
            : 'png';
        local = 'data:image/$mime;base64,${entry['bytes']}';
      }
      aliases[node.id] = (local, source);
    } else if (node.type == 'asset' || !source.startsWith('data:image/')) {
      throw const FormatException('External scene references are prohibited');
    }
    if (node.type == 'image') {
      final image = UriData.parse(local).contentAsBytes();
      final buffer = await ui.ImmutableBuffer.fromUint8List(image);
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        pixels += descriptor.width * descriptor.height;
        imageSizes[node.id] = ScreenObjectSize(
          width: descriptor.width,
          height: descriptor.height,
        );
        descriptor.dispose();
        if (pixels > 16777216) {
          throw const FormatException('Scene image budget exceeded');
        }
      } finally {
        buffer.dispose();
      }
    }
    return node.copyWith(elements: {...node.elements, 'source': local});
  }

  final scene = DesktopScene(await visit(root), metadata);
  scene._original.addAll(aliases);
  scene.imageSizes.addAll(imageSizes);
  return scene;
}
