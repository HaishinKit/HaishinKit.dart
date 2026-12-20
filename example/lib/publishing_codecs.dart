import 'package:haishin_kit/haishin_kit.dart';

/// Protocol support is narrower than the native encoder catalog.
List<VideoCodec> publishingCodecs(
  String url,
  List<VideoCodec> encoders, {
  required bool android,
  bool desktop = false,
  required DynamicRangeMode range,
}) {
  final scheme = Uri.tryParse(url.trim())?.scheme.toLowerCase();
  final allowed = switch (scheme) {
    'rtmp' || 'rtmps' => VideoCodec.values,
    'srt' => [VideoCodec.h264, VideoCodec.hevc],
    'http' || 'https' => [VideoCodec.h264, VideoCodec.vp8, VideoCodec.vp9],
    _ => <VideoCodec>[],
  };
  if (range == DynamicRangeMode.hlg &&
      !const ['rtmp', 'rtmps'].contains(scheme)) {
    return [];
  }
  return encoders
      .where(
        (codec) =>
            allowed.contains(codec) &&
            (range == DynamicRangeMode.sdr ||
                (codec == VideoCodec.hevc ||
                    ((android || desktop) && codec == VideoCodec.av1))),
      )
      .toList();
}

String videoCodecLabel(VideoCodec codec) => switch (codec) {
  VideoCodec.h264 => 'H.264',
  VideoCodec.hevc => 'HEVC (H.265)',
  VideoCodec.av1 => 'AV1',
  VideoCodec.vp8 => 'VP8',
  VideoCodec.vp9 => 'VP9',
};
