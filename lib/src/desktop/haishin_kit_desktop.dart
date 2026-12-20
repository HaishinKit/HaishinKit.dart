import '../../haishin_kit.dart';
import '../media_mixer/ffi_media_mixer.dart';
import '../media_mixer/platform_interface_media_mixer.dart';
import '../screen_object/ffi_screen.dart';
import '../screen_object/platform_interface_screen.dart';
import '../stream_session/platform_interface_stream_session.dart';
import 'ffi_stream_session.dart';

/// Windows and Linux plugin entry point, invoked by Flutter's Dart registrant.
final class HaishinKitDesktop extends HaishinKitPlatformInterface {
  HaishinKitDesktop._();

  static final _sessions = FfiStreamSession();

  @override
  Future<String> getPlatformVersion() async => 'HaishinKit.net';

  /// Installs the desktop platform implementations.
  static void registerWith() {
    HaishinKitPlatformInterface.instance = HaishinKitDesktop._();
    StreamSessionPlatformInterface.instance = _sessions;
    MediaMixerPlatformInterface.instance = FfiMediaMixer.instance;
    ScreenPlatformInterface.instance = FfiScreen();
  }

  @override
  Future<int> newSession(String url, StreamSessionMode mode) =>
      newSessionWithOptions(url, mode, DynamicRangeMode.sdr);

  @override
  Future<int> newSessionWithOptions(
    String url,
    StreamSessionMode mode,
    DynamicRangeMode dynamicRangeMode,
  ) async => _sessions.create(url, mode, dynamicRangeMode);

  @override
  Future<List<VideoCodec>> supportedVideoCodecs({
    DynamicRangeMode dynamicRangeMode = DynamicRangeMode.sdr,
  }) => FfiStreamSession.codecs(dynamicRangeMode);

  @override
  Future<int?> newMediaMixer(MediaMixerOptions options) =>
      FfiMediaMixer.instance.newMediaMixer(options);

  @override
  Future<int?> newScreen(int? mixer) => FfiMediaMixer.instance.newScreen(mixer);

  @override
  Future<List<VideoSource>> get videoSources =>
      FfiMediaMixer.instance.videoSources;
}
