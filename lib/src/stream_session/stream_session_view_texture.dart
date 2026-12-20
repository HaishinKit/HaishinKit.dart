import 'dart:convert' as convert;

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
  final _desktop = StreamSessionPlatformInterface.instance is FfiStreamSession;

  @override
  void initState() {
    super.initState();
    if (_desktop) return;
    WidgetsBinding.instance.addObserver(this);
    initPlatformState();
    _scheduleTextureUpdate();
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
    if (_textureId == null) {
      return Container(color: const Color(0xFF000000));
    }

    return Texture(textureId: _textureId!);
  }

  void _scheduleTextureUpdate() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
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
