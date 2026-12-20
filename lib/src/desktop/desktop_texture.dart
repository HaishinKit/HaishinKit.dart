import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../haishin_kit/video_gravity.dart';
import 'native_library.dart';

/// One engine texture per session, shared by all its visible views.
/// Only the engine raster callback reads pixel buffers. Channel messages
/// contain the texture handle and the most recent packed width and height.
final class TextureHandle {
  TextureHandle._(this.session);
  static const _channel = MethodChannel('com.haishinkit/desktop_texture');
  static final _active = <int, TextureHandle>{};
  final int session;
  final size = ValueNotifier<Size?>(Size.zero);
  late final Future<int?> id = _register();
  int _references = 0;
  bool _closed = false;
  Timer? _timer;

  static TextureHandle acquire(int session) {
    final handle = _active.putIfAbsent(session, () => TextureHandle._(session));
    handle._references++;
    return handle;
  }

  static Future<int?> lookup(int session) async => _active[session]?.id;

  static Future<void> release(int session, {bool force = false}) async {
    final handle = _active[session];
    if (handle == null || (!force && --handle._references > 0)) return;
    _active.remove(session);
    handle._closed = true;
    handle._timer?.cancel();
    final id = await handle.id;
    if (id != null) {
      await _channel.invokeMethod<int>('unregister', id);
    }
  }

  Future<int?> _register() async {
    try {
      // The Flutter desktop swap chain is SDR. On Windows an opt-in native
      // monitor can present P010 independently when the display accepts PQ.
      // GTK3's GL texture API has no compositor HDR color-space negotiation.
      const monitor = bool.fromEnvironment('HAISHINKIT_HDR_MONITOR');
      final id = await _channel.invokeMethod<int>(
        monitor && Platform.isWindows ? 'registerHdr' : 'register',
        session,
      );
      if (id == null || id < 0) return null;
      if (!_closed) unawaited(_update(id));
      return id;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> _update(int texture) async {
    final packed = await _channel.invokeMethod<int>('update', texture);
    if (_closed) return;
    if (packed == null || packed < 0) {
      // A lost graphics device can invalidate a previously registered surface.
      size.value = null;
      return;
    }
    size.value = Size(
      (packed >> 32).toDouble(),
      (packed & 0xffffffff).toDouble(),
    );
    _timer = Timer(const Duration(milliseconds: 33), () => _update(texture));
  }
}

/// Displays a registered texture, falling back to Dart RGBA for headless hosts.
final class DesktopTexture extends StatefulWidget {
  const DesktopTexture({
    super.key,
    required this.id,
    required this.videoGravity,
  });

  final int id;
  final VideoGravity videoGravity;

  @override
  State<DesktopTexture> createState() => _DesktopTextureState();

  BoxFit get fit => switch (videoGravity) {
    VideoGravity.resize => BoxFit.fill,
    VideoGravity.resizeAspect => BoxFit.contain,
    VideoGravity.resizeAspectFill => BoxFit.cover,
  };
}

final class _DesktopTextureState extends State<DesktopTexture> {
  late final TextureHandle _handle;

  @override
  void initState() {
    super.initState();
    _handle = TextureHandle.acquire(widget.id);
  }

  @override
  void dispose() {
    unawaited(TextureHandle.release(widget.id));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<int?>(
    future: _handle.id,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const SizedBox.expand();
      }
      final id = snapshot.data;
      if (id == null) return _RawPreview(widget.id, widget.fit);
      return ColoredBox(
        color: const Color(0xff000000),
        child: SizedBox.expand(
          child: ClipRect(
            child: ValueListenableBuilder<Size?>(
              valueListenable: _handle.size,
              child: Texture(textureId: id),
              builder: (context, size, texture) => size == null
                  ? _RawPreview(widget.id, widget.fit)
                  : FittedBox(
                      fit: widget.fit,
                      child: SizedBox.fromSize(
                        size: size.isEmpty ? const Size(1, 1) : size,
                        child: texture,
                      ),
                    ),
            ),
          ),
        ),
      );
    },
  );
}

final class _RawPreview extends StatefulWidget {
  const _RawPreview(this.id, this.fit);
  final int id;
  final BoxFit fit;

  @override
  State<_RawPreview> createState() => _RawPreviewState();
}

final class _RawPreviewState extends State<_RawPreview>
    with SingleTickerProviderStateMixin {
  static final _frame = DesktopNative.library
      .lookupFunction<
        Pointer<Uint8> Function(Int32, Pointer<Int32>, Pointer<Int32>),
        Pointer<Uint8> Function(int, Pointer<Int32>, Pointer<Int32>)
      >('hk_frame');

  late final Ticker _ticker;
  late final Pointer<Int32> _size;
  ui.Image? _image;
  bool _busy = false;
  Duration? _last;

  @override
  void initState() {
    super.initState();
    _size = DesktopNative.allocate(2 * sizeOf<Int32>()).cast();
    if (_size == nullptr) throw StateError('Native allocation failed.');
    _ticker = createTicker(_update)..start();
  }

  Future<void> _update(Duration elapsed) async {
    if (_busy) return;
    // Bound CPU copies to 30 fps and decode only one frame at a time.
    if (_last != null && elapsed - _last! < const Duration(milliseconds: 32)) {
      return;
    }
    _last = elapsed;
    final pixels = _frame(widget.id, _size, _size + 1);
    if (pixels == nullptr) {
      // Keep the last image only while the capture thread holds the mixer.
      if (_size[0] < 0 && _image != null) {
        _image!.dispose();
        setState(() => _image = null);
      }
      return;
    }
    _busy = true;
    try {
      final width = _size[0];
      final height = _size[1];
      final ui.ImmutableBuffer buffer;
      try {
        buffer = await ui.ImmutableBuffer.fromUint8List(
          pixels.asTypedList(width * height * 4),
        );
      } finally {
        DesktopNative.free(pixels);
      }
      final descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: width,
        height: height,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      try {
        final codec = await descriptor.instantiateCodec();
        try {
          final frame = await codec.getNextFrame();
          if (!mounted) {
            frame.image.dispose();
            return;
          }
          _image?.dispose();
          setState(() => _image = frame.image);
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
        buffer.dispose();
      }
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color(0xff000000),
    child: SizedBox.expand(
      child: RawImage(image: _image, fit: widget.fit),
    ),
  );

  @override
  void dispose() {
    _ticker.dispose();
    DesktopNative.free(_size.cast());
    _image?.dispose();
    super.dispose();
  }
}
