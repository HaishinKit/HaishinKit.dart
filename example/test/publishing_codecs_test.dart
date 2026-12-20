import 'package:flutter_test/flutter_test.dart';
import 'package:haishin_kit/haishin_kit.dart';
import 'package:haishin_kit_example/publishing_codecs.dart';

void main() {
  test('Desktop HLG allows Main10 codecs on RTMP(S)', () {
    List<VideoCodec> available(String scheme) => publishingCodecs(
      '$scheme://localhost/live/test',
      VideoCodec.values,
      android: false,
      desktop: true,
      range: DynamicRangeMode.hlg,
    );
    expect(available('rtmps'), [VideoCodec.hevc, VideoCodec.av1]);
    expect(available('srt'), isEmpty);
  });

  for (final android in [false, true]) {
    test(
      '${android ? 'Android' : 'Apple'} protocol gates preserve available encoders',
      () {
        List<VideoCodec> available(String url, [List<VideoCodec>? encoders]) =>
            publishingCodecs(
              url,
              encoders ?? VideoCodec.values,
              android: android,
              range: DynamicRangeMode.sdr,
            );
        expect(available('rtmp://example.com/live/test'), VideoCodec.values);
        expect(available('rtmps://example.com/live/test'), VideoCodec.values);
        expect(available('srt://example.com:9000'), [
          VideoCodec.h264,
          VideoCodec.hevc,
        ]);
        expect(available('https://example.com/whip'), [
          VideoCodec.h264,
          VideoCodec.vp8,
          VideoCodec.vp9,
        ]);
        expect(
          available('https://example.com/whip', [VideoCodec.av1]),
          isEmpty,
        );
        expect(available('rtmp://example.com/live/test', [VideoCodec.vp9]), [
          VideoCodec.vp9,
        ]);
        expect(available('invalid'), isEmpty);
      },
    );
    test(
      '${android ? 'Android' : 'Apple'} HLG excludes SDR software codecs',
      () {
        expect(
          publishingCodecs(
            'rtmp://example.com/live/test',
            VideoCodec.values,
            android: android,
            range: DynamicRangeMode.hlg,
          ),
          android ? [VideoCodec.hevc, VideoCodec.av1] : [VideoCodec.hevc],
        );
        expect(
          publishingCodecs(
            'srt://example.com:9000',
            VideoCodec.values,
            android: android,
            range: DynamicRangeMode.hlg,
          ),
          isEmpty,
        );
        expect(
          publishingCodecs(
            'https://example.com/whip',
            VideoCodec.values,
            android: android,
            range: DynamicRangeMode.hlg,
          ),
          isEmpty,
        );
      },
    );
  }
}
