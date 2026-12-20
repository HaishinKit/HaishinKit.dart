import 'dart:convert' as convert;

import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/widgets.dart';
import '../desktop/desktop_texture.dart';
import '../desktop/ffi_stream_session.dart';
import 'platform_interface_stream_session.dart';
import 'stream_session_view_texture_snapshot.dart';

import 'stream_session.dart';
import '../haishin_kit/video_gravity.dart';

/// Displays an SDR video texture from a [StreamSession].
///
/// Use `StreamSessionView` for native HDR on supported iOS and Android devices.
class StreamSessionViewTexture extends StatefulWidget {
  /// Displays video from [session], or an empty view when [session] is null.
  ///
  /// By default, [videoGravity] fits the entire video inside the view while
  /// preserving its aspect ratio.
  const StreamSessionViewTexture(
    this.session, {
    super.key,
    this.videoGravity = VideoGravity.resizeAspect,
  });

  /// The session that provides the video texture.
  final StreamSession? session;

  /// How the video fits within the widget's bounds.
  final VideoGravity videoGravity;

  @override
  State<StreamSessionViewTexture> createState() =>
      _StreamSessionViewTextureState();
}

class _StreamSessionViewTextureState extends State<StreamSessionViewTexture>
    with WidgetsBindingObserver {
  int? _textureId;
  bool _updateScheduled = false;
  final _desktop = StreamSessionPlatformInterface.instance is FfiStreamSession;

  @override
  void initState() {
    super.initState();
    if (_desktop) return;
    WidgetsBinding.instance.addObserver(this);
    initPlatformState();
  }

  @override
  void didChangeMetrics() {
    _scheduleTextureUpdate();
  }

  @override
  void didUpdateWidget(covariant StreamSessionViewTexture oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_desktop) return;

    if (oldWidget.videoGravity != widget.videoGravity) {
      _scheduleTextureUpdate();
    }
  }

  @override
  void dispose() {
    if (!_desktop) WidgetsBinding.instance.removeObserver(this);

    super.dispose();
  }

  Future<void> initPlatformState() async {
    final textureId = await widget.session?.registerTexture({});
    _setTextureId(textureId);
  }

  @override
  Widget build(BuildContext context) {
    if (_desktop) {
      final id = widget.session?.memory;
      return id == null
          ? const SizedBox.expand()
          : DesktopTexture(
              key: ValueKey(id),
              id: id,
              videoGravity: widget.videoGravity,
            );
    }
    return _TextureLayout(
      onSizeAvailable: _scheduleTextureUpdate,
      child: _textureId == null
          ? Container(color: const Color(0xFF000000))
          : Texture(textureId: _textureId!),
    );
  }

  void _scheduleTextureUpdate() {
    if (_updateScheduled) return;
    _updateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateScheduled = false;
      if (!mounted) return;
      final box = context.findRenderObject();
      if (box is! _RenderTextureLayout || !box.hasTextureSize) return;
      _updatePlatformState(box.size);
    });
  }

  Future<void> _updatePlatformState(Size size) async {
    StreamSessionViewTextureSnapshot snapshot =
        StreamSessionViewTextureSnapshot(
          width: size.width,
          height: size.height,
          videoGravity: widget.videoGravity,
        );
    final textureId = await widget.session?.updateTexture({
      "value": convert.json.encode(snapshot.toJson()),
    });
    _setTextureId(textureId);
  }

  void _setTextureId(int? textureId) {
    if (!mounted) return;
    setState(() {
      _textureId = textureId;
    });
  }
}

// A maintained overlay entry can be mounted for several frames before layout.
class _TextureLayout extends SingleChildRenderObjectWidget {
  const _TextureLayout({required this.onSizeAvailable, required super.child});

  final VoidCallback onSizeAvailable;

  @override
  _RenderTextureLayout createRenderObject(BuildContext context) =>
      _RenderTextureLayout(onSizeAvailable);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTextureLayout renderObject,
  ) {
    renderObject.onSizeAvailable = onSizeAvailable;
  }
}

class _RenderTextureLayout extends RenderProxyBox {
  _RenderTextureLayout(this.onSizeAvailable);

  VoidCallback onSizeAvailable;

  // Native texture dimensions are truncated to whole pixels.
  bool get hasTextureSize => hasSize && size.width >= 1 && size.height >= 1;

  @override
  void performLayout() {
    final hadSize = hasTextureSize;
    super.performLayout();
    if (!hadSize && hasTextureSize) onSizeAvailable();
  }
}
