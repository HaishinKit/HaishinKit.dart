import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../desktop/native_library.dart';
import '../media_mixer/ffi_media_mixer.dart';
import 'desktop_scene.dart';
import 'screen_object_container.dart';
import 'platform_interface_screen.dart';
import 'screen_object_snapshot.dart';
import 'screen_object_size.dart';
import 'video_screen_object.dart';

enum _LayerOperation { background, stage, commit, abort, mediaState }

final _sceneLayers = DesktopNative.library
    .lookupFunction<
      Int32 Function(Int32, Int32, Int32),
      int Function(int, int, int)
    >('hk_scene_layers');

Future<int> _layers(
  int mixer,
  _LayerOperation operation, [
  int slot = 0,
]) async {
  final result = await Isolate.run(
    () => _sceneLayers(mixer, operation.index, slot),
  );
  DesktopNative.check(result, 'scene layers');
  return result;
}

final _overlay = DesktopNative.library
    .lookupFunction<
      Int32 Function(
        Int32,
        Int32,
        Int32,
        Int32,
        Int32,
        Int32,
        Int32,
        Pointer<Uint8>,
        Int32,
      ),
      int Function(int, int, int, int, int, int, int, Pointer<Uint8>, int)
    >('hk_overlay');

/// Upload static pixels only when Flutter invalidates a child. The camera
/// reference stays native, so live video never crosses Dart for composition.
Future<void> _upload(
  int mixer,
  int slot,
  int source,
  int x,
  int y,
  int width,
  int height,
  Uint8List? bytes,
) async {
  final result = await Isolate.run(() {
    final data = bytes == null
        ? nullptr.cast<Uint8>()
        : DesktopNative.allocate(bytes.length);
    if (bytes != null && data == nullptr) {
      throw StateError('Native allocation failed');
    }
    try {
      if (bytes != null) data.asTypedList(bytes.length).setAll(0, bytes);
      return _overlay(
        mixer,
        slot,
        source,
        x,
        y,
        width,
        height,
        data,
        bytes?.length ?? 0,
      );
    } finally {
      if (data != nullptr) DesktopNative.free(data);
    }
  });
  DesktopNative.check(result, 'screen layout');
}

final class _Scene {
  _Scene(this.id, {this.measuring = false});
  final bool measuring;
  int _pixels = 0;
  final _camera = VideoScreenObject();
  Future<ScreenObjectSnapshot?> background() async {
    final encoded = await _layers(id, _LayerOperation.background);
    if (encoded == 0) return null;
    _camera.track = encoded - 1;
    return _camera.snapshot().copyWith(
      elements: {..._camera.elements, 'videoGravity': 'resizeAspect'},
    );
  }

  final int id;
  final nodes = <String, ScreenObjectSnapshot>{};
  late DesktopScene document = DesktopScene(
    ScreenObjectContainer().snapshot().copyWith(type: 'screen'),
  );
  final slots = <String, int>{};
  final _bases = <String, int>{};
  final bounds = <String, List<int>>{};
  int next = 256;
  ScreenObjectSize size = const ScreenObjectSize(width: 480, height: 272);

  Iterable<ScreenObjectSnapshot> _walk(ScreenObjectSnapshot node) sync* {
    yield node;
    for (final child in node.children) {
      yield* _walk(child);
    }
  }

  Future<void> _clear(String key) async {
    final slot = slots.remove(key);
    if (slot != null) await _upload(id, slot, -2, 0, 0, 0, 0, null);
    bounds.remove(key);
  }

  Future<void> validateVideos(int firstSlot) async {
    // Hidden and zero-sized assets did not get render slots. Open temporary
    // readers inside the pending range so those files are checked as well.
    final temporary = <int>[];
    try {
      for (final node in nodes.values.expand(_walk)) {
        if (node.type != 'asset' || slots.containsKey(node.id)) continue;
        final slot = next++;
        final path = Uri.parse(node.elements['source']!).toFilePath();
        final options = utf8.encode(
          jsonEncode({
            'path': path,
            'loop': false,
            'gravity': 'resizeAspect',
            'radius': 0,
          }),
        );
        await _upload(id, slot, -3, 0, 0, 2, 2, options);
        temporary.add(slot);
      }
      final timer = Stopwatch()..start();
      while (await _layers(id, _LayerOperation.mediaState, firstSlot) == 0) {
        if (timer.elapsed >= const Duration(seconds: 5)) {
          throw const FormatException(
            'Scene video did not decode within five seconds.',
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    } finally {
      for (final slot in temporary) {
        await _upload(id, slot, -2, 0, 0, 0, 0, null);
      }
    }
  }

  Future<void> abort(int firstSlot) async {
    for (final key in nodes.keys.toList()) {
      await remove(key);
    }
    await _layers(id, _LayerOperation.abort, firstSlot);
  }

  Future<void> remove(String key) async {
    final root = nodes.remove(key);
    if (root == null) return;
    for (final child in _walk(root)) {
      await _clear(child.id);
    }
    _bases.remove(key);
  }

  Future<void> update(ScreenObjectSnapshot node, {bool force = false}) async {
    final previous = nodes[node.id];
    if (!force && previous == node) return;
    final ids = <String>{};
    for (final root in [...nodes.values.where((n) => n.id != node.id), node]) {
      for (final item in _walk(root)) {
        if (!ids.add(item.id) || ids.length > 255) {
          throw ArgumentError('Invalid scene hierarchy');
        }
      }
    }
    // Reserve contiguous slots per top-level subtree. Inserting a child must
    // not move it in front of a later sibling of its parent.
    var position = _bases.putIfAbsent(node.id, () {
      final base = next;
      next += 256;
      return base;
    });
    final sequence = _walk(node).toList();
    if (previous != null) {
      final retained = {
        for (final (index, item) in sequence.indexed) item.id: position + index,
      };
      for (final item in _walk(previous)) {
        if (!retained.containsKey(item.id) ||
            slots[item.id] != retained[item.id]) {
          await _clear(item.id);
        }
      }
    }
    nodes[node.id] = node;
    Future<void> visit(
      ScreenObjectSnapshot item,
      int x,
      int y,
      ScreenObjectSize parent,
      bool visible,
    ) async {
      final slot = position++;
      // A hidden subtree can become visible after import. Include it in the budget.
      final paint = measuring || (visible && item.isVisible);
      if (!paint) {
        await _clear(item.id);
      } else {
        await _render(item, slot, x, y, parent);
      }
      final box = bounds[item.id];
      for (final child in item.children) {
        await visit(
          child,
          box?[0] ?? x,
          box?[1] ?? y,
          box == null
              ? parent
              : ScreenObjectSize(
                  width: box[2] - box[0],
                  height: box[3] - box[1],
                ),
          paint,
        );
      }
    }

    await visit(node, 0, 0, size, true);
  }

  Future<void> _render(
    ScreenObjectSnapshot node,
    int slot,
    int left,
    int top,
    ScreenObjectSize size,
  ) async {
    final fields = node.elements;
    if ((!node.isVisible && !measuring) ||
        ((node.type == 'image' || node.type == 'asset') &&
            (fields['source'] ?? '').isEmpty) ||
        (node.type == 'text' && (fields['value'] ?? '').isEmpty)) {
      await _clear(node.id);
      return;
    }

    ui.Paragraph? paragraph;
    ui.Image? image;
    try {
      var source = -1;
      final margin = node.layoutMargin;
      var naturalWidth = size.width - margin.left - margin.right;
      var naturalHeight = size.height - margin.top - margin.bottom;
      if (node.type == 'video') {
        source = int.parse(fields['track'] ?? '0');
        if (source < 0 || source > 255) {
          throw ArgumentError('Invalid video track.');
        }
      } else if (node.type == 'asset') {
        source = -3;
      } else if (node.type == 'text') {
        final builder = ui.ParagraphBuilder(ui.ParagraphStyle())
          ..pushStyle(
            ui.TextStyle(
              color: ui.Color(
                int.parse(
                  (fields['color'] ?? '#FFFFFFFF').substring(1),
                  radix: 16,
                ),
              ),
              fontSize: double.parse(fields['fontSize'] ?? '32'),
            ),
          )
          ..addText(fields['value']!);
        paragraph = builder.build()
          ..layout(
            ui.ParagraphConstraints(
              width: (node.size.width > 0 ? node.size.width : size.width)
                  .toDouble(),
            ),
          );
        naturalWidth = paragraph.longestLine.ceil();
        naturalHeight = paragraph.height.ceil();
      } else if (node.type == 'image' && measuring) {
        final descriptor = document.imageSizes[node.id]!;
        naturalWidth = descriptor.width;
        naturalHeight = descriptor.height;
      } else if (node.type == 'image') {
        final data = UriData.parse(fields['source']!).contentAsBytes();
        final codec = await ui.instantiateImageCodec(data);
        try {
          image = (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
        naturalWidth = image.width;
        naturalHeight = image.height;
      } else {
        // Containers and unsupported platform nodes preserve their layout and children.
        source = -2;
      }
      // The NV12 compositor groups chroma samples in 2x2 cells.
      int dimension(int requested, int fallback) {
        final value = requested > 0 ? requested : fallback;
        if (value > 4096) throw ArgumentError('Overlay exceeds 4096 pixels.');
        return value < 2 ? 2 : (value + 1) & ~1;
      }

      if ((node.size.width == 0 && naturalWidth <= 0) ||
          (node.size.height == 0 && naturalHeight <= 0)) {
        await _clear(node.id);
        return;
      }
      final w = dimension(node.size.width, naturalWidth);
      final h = dimension(node.size.height, naturalHeight);
      int offset(int alignment, int space, int start, int end) =>
          switch (alignment) {
            1 => space ~/ 2,
            2 => space - end,
            _ => start,
          };
      final x =
          left +
          offset(
            node.horizontalAlignment,
            size.width - w,
            margin.left,
            margin.right,
          );
      final y =
          top +
          offset(
            node.verticalAlignment,
            size.height - h,
            margin.top,
            margin.bottom,
          );
      if (measuring) {
        // Use exactly the same resolved layout and 2x2 rounding as the renderer.
        // Reject the whole graph before decoding or rasterizing the first layer.
        if (source == -1) {
          _pixels += w * h;
          if (_pixels > 16777216) {
            throw const FormatException('Scene raster budget exceeded');
          }
        }
        bounds[node.id] = [x, y, x + w, y + h];
        return;
      }
      Uint8List? pixels;
      if (source == -3 || source >= 0) {
        final options = <String, dynamic>{
          'gravity': fields['videoGravity'] ?? 'resizeAspect',
          'radius': node.cornerRadius,
        };
        if (source == -3) {
          final uri = Uri.parse(fields['source']!);
          if (uri.scheme != 'file' || uri.host.isNotEmpty) {
            throw ArgumentError('A local file URI is required.');
          }
          options['path'] = uri.toFilePath();
          options['loop'] = fields['looping'] == 'true';
        }
        pixels = utf8.encode(jsonEncode(options));
      }
      if (source == -1) {
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);
        final rect = ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
        if (node.cornerRadius > 0) {
          canvas.clipRRect(
            ui.RRect.fromRectAndRadius(
              rect,
              ui.Radius.circular(node.cornerRadius),
            ),
          );
        }
        if (paragraph != null) canvas.drawParagraph(paragraph, ui.Offset.zero);
        if (image != null) {
          canvas.drawImageRect(
            image,
            ui.Rect.fromLTWH(
              0,
              0,
              image.width.toDouble(),
              image.height.toDouble(),
            ),
            rect,
            ui.Paint(),
          );
        }
        final picture = recorder.endRecording();
        try {
          final rendered = await picture.toImage(w, h);
          try {
            final rgba = await rendered.toByteData(
              format: ui.ImageByteFormat.rawStraightRgba,
            );
            if (rgba == null) throw StateError('Could not rasterize overlay.');
            pixels = Uint8List.sublistView(rgba);
          } finally {
            rendered.dispose();
          }
        } finally {
          picture.dispose();
        }
      }
      if (source != -2) {
        await _upload(id, slot, source, x, y, w, h, pixels);
        slots[node.id] = slot;
      } else {
        await _clear(node.id);
      }
      bounds[node.id] = [x, y, x + w, y + h];
    } finally {
      paragraph?.dispose();
      image?.dispose();
    }
  }
}

final class FfiScreen extends ScreenPlatformInterface {
  final _scenes = <int, _Scene>{};
  final _cache = <int, Directory>{};
  int _nextFile = 0;
  final _mixer = FfiMediaMixer.instance;
  _Scene _scene(Map<String, dynamic> params) {
    final id = params['memory'] as int;
    return _scenes.putIfAbsent(id, () => _Scene(id));
  }

  @override
  Future<void> setSize(Map<String, dynamic> params) {
    final scene = _scene(params);
    final resize = _mixer.setScreenSettings(params);
    return _mixer.enqueue(scene.id, () async {
      await resize;
      scene.size = ScreenObjectSize.fromJson(jsonDecode(params['value']));
      for (final child in scene.nodes.values.toList()) {
        await scene.update(child, force: true);
      }
    });
  }

  @override
  Future<void> addChild(Map<String, dynamic> params) {
    final scene = _scene(params);
    final node = ScreenObjectSnapshot.fromJson(jsonDecode(params['value']));
    return _mixer.enqueue(scene.id, () => scene.update(node));
  }

  @override
  Future<void> layout(Map<String, dynamic> params) {
    final scene = _scene(params);
    final node = ScreenObjectSnapshot.fromJson(jsonDecode(params['value']));
    // Flutter invalidates descendants before their parent. The parent snapshot
    // contains the final tree and is the only source of relative positions.
    return _mixer.enqueue(scene.id, () async {
      if (scene.nodes.containsKey(node.id)) await scene.update(node);
    });
  }

  @override
  Future<void> removeChild(Map<String, dynamic> params) {
    final scene = _scene(params);
    return _mixer.enqueue(scene.id, () => scene.remove(params['value']));
  }

  @override
  Future<Map<String, dynamic>> getBounds(Map<String, dynamic> params) async {
    final scene = _scene(params);
    final result = <String, dynamic>{};
    await _mixer.enqueue(scene.id, () async {
      for (final id in params['ids']) {
        if (scene.bounds.containsKey(id)) result[id] = scene.bounds[id];
      }
    });
    return result;
  }

  @override
  Future<void> dispose(Map<String, dynamic> params) {
    final id = params['memory'] as int;
    return _mixer.enqueue(id, () async {
      final scene = _scenes.remove(id);
      if (scene != null) {
        for (final node in scene.nodes.values.toList()) {
          await scene.remove(node.id);
        }
      }
      final directory = _cache.remove(id);
      if (directory != null && await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
  }

  @override
  Future<Uint8List> exportScene(Map<String, dynamic> params) async {
    final scene = _scene(params);
    late Uint8List bytes;
    await _mixer.enqueue(scene.id, () async {
      final root = scene.document.root.copyWith(
        size: scene.size,
        children: [?await scene.background(), ...scene.nodes.values],
      );
      bytes = await scene.document.encode(root);
    });
    return bytes;
  }

  @override
  Future<String> importScene(Map<String, dynamic> params) async {
    final old = _scene(params);
    final files = <File>[];
    try {
      final document = await decodeScene(params['bytes'], (
        data,
        extension,
      ) async {
        final uri = await cacheAsset({
          'memory': old.id,
          'bytes': data,
          'extension': extension,
        });
        files.add(File.fromUri(Uri.parse(uri)));
        return uri;
      });
      return await _install(old, document);
    } catch (_) {
      if (identical(_scenes[old.id], old)) {
        for (final file in files) {
          try {
            await file.delete();
          } on FileSystemException {
            // Screen disposal retries cleanup if the OS still holds the file.
          }
        }
      }
      rethrow;
    }
  }

  Future<String> _install(_Scene old, DesktopScene document) async {
    final root = document.root;
    final measure = _Scene(old.id, measuring: true)
      ..document = document
      ..size = root.size;
    for (final child in root.children) {
      await measure.update(child);
    }

    // Keep pending camera nodes invisible until every layer is ready. Import
    // replaces the entire graph, including the default camera background.
    late int firstSlot;
    final staged = _Scene(old.id)
      ..document = document
      ..size = root.size;
    await _mixer.enqueue(old.id, () async {
      firstSlot = old.next;
      staged.next = firstSlot;
      await _layers(old.id, _LayerOperation.stage, firstSlot);
      try {
        for (final child in root.children) {
          await staged.update(child);
        }
        await staged.validateVideos(firstSlot);
      } catch (_) {
        await staged.abort(firstSlot);
        rethrow;
      }
    });
    try {
      await _mixer.setScreenSettings({
        'memory': old.id,
        'value': jsonEncode(root.size),
      });
    } catch (_) {
      await _mixer.enqueue(old.id, () => staged.abort(firstSlot));
      rethrow;
    }
    await _mixer.enqueue(old.id, () async {
      await _layers(old.id, _LayerOperation.commit, firstSlot);
      _scenes[old.id] = staged;
      for (final id in old.nodes.keys.toList()) {
        await old.remove(id);
      }
    });
    return jsonEncode(root);
  }

  @override
  Future<String> cacheAsset(Map<String, dynamic> params) async {
    final id = params['memory'] as int;
    final bytes = params['bytes'] as Uint8List;
    final extension = params['extension'] as String;
    if (bytes.length > 32 * 1024 * 1024 ||
        !RegExp(r'^[a-zA-Z0-9]{1,8}$').hasMatch(extension)) {
      throw ArgumentError('Invalid asset size or extension');
    }
    late String uri;
    await _mixer.enqueue(id, () async {
      final directory = _cache[id] ??= await Directory.systemTemp.createTemp(
        'haishin_kit_',
      );
      final file = File.fromUri(
        directory.uri.resolve('${_nextFile++}.$extension'),
      );
      await file.writeAsBytes(bytes);
      uri = file.uri.toString();
    });
    return uri;
  }
}
