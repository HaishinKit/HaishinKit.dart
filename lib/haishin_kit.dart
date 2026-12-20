/// Capture, mix, preview, publish, and play audio and video on native platforms.
///
/// Use [MediaMixer] to attach input sources and compose overlays through its
/// [Screen], [StreamSession] for network sessions, and [StreamSessionView]
/// for native video previews and playback.
///
/// ## Platform integration
///
/// Windows and Linux x64 use a .NET 10 Native AOT shared library built by
/// Flutter's CMake build. Install the SDK, MSVC with the Windows SDK on
/// Windows, or clang and zlib development headers on glibc Linux.
/// Desktop publishing selects the newest live [MediaMixer] matching the
/// session's dynamic range at [StreamSession.create]. Resize its screen
/// and use the same size for [StreamSession.setVideoSize]. With no mixer,
/// a publisher establishes a transport connection only.
///
/// Desktop [StreamSessionView] uses a native texture with a CPU fallback.
/// HLG previews are tone mapped to SDR. Codec libraries are host dependent.
/// Linux H.264/AAC requires the HaishinKit OpenH264 bridge, OpenH264 and
/// FDK AAC. SRT requires libsrt and WHIP/WHEP require libdatachannel.
/// Dispose sessions before their mixer and before a development hot restart.
///
/// Use Flutter 3.44+, Dart 3.12+, and Xcode 26+ for Apple builds. The native Apple
/// bridge uses HaishinKit.swift 2.3.3 through Swift Package Manager, targeting
/// iOS 15 and macOS 12. CocoaPods installation of this plugin is not supported.
/// Enable Swift Package Manager before resolving the consuming app:
///
/// ```sh
/// flutter config --enable-swift-package-manager
/// flutter clean
/// flutter pub get
/// ```
///
/// Add camera/microphone usage descriptions to the app's iOS/macOS Info.plist:
///
/// ```xml
/// <key>NSCameraUsageDescription</key>
/// <string>Use the camera for publishing.</string>
/// <key>NSMicrophoneUsageDescription</key>
/// <string>Use the microphone for publishing.</string>
/// ```
///
/// On macOS, enable `com.apple.security.device.audio-input` and
/// `com.apple.security.device.camera` and `com.apple.security.network.client`
/// in the app's Debug and Release entitlements.
///
/// Android uses HaishinKit.kt 0.21.1 modules from JitPack and OpenGL composition.
/// Use compile SDK 37+. The native bridge declares API 23, while Flutter 3.44
/// requires an Android app minimum of API 24. With the repository's current
/// Kotlin plugin configuration, set these Android Gradle properties:
///
/// ```properties
/// android.builtInKotlin=false
/// android.newDsl=false
/// ```
///
/// Request camera and microphone permissions before capture. Android WHIP audio
/// publishing needs an Opus encoder (available on Android 10+) and 48 kHz PCM.
/// Plain HTTP requires the consuming app to allow cleartext traffic in its
/// Android network-security configuration.
///
/// ## Native platform feature comparison
///
/// Swift **2.3.3** capabilities were checked against release source on 2026-12-01.
/// Kotlin **0.21.1** retains the comparison checked on 2026-11-28. This is an API
/// comparison, not a streaming interoperability test or a promise that every
/// feature is exposed by Flutter or supported by every device/server.
/// The Flutter table describes this source revision. Apple software codec support
/// is unreleased and is not included in the published `haishin_kit: 0.20.0`.
///
/// ### Native video and transport support
///
/// | Capability | Swift 2.3.3 | Kotlin 0.21.1 |
/// | --- | --- | --- |
/// | RTMP/RTMPS camera encoding | H.264, HEVC; AV1/VP8/VP9 with registered optional factories | H.264, HEVC, AV1, VP8, VP9 |
/// | RTMP/RTMPS video reception | H.264, HEVC; AV1 with VideoToolbox hardware or registered AOM; VP8/VP9 with registered VPX | H.264, HEVC, AV1, VP8, VP9 with suitable OS decoders |
/// | SRT MPEG-TS video, send/receive | H.264, HEVC | H.264, HEVC |
/// | SRT MPEG-TS audio | AAC | AAC |
/// | WHIP/WHEP video | H.264; VP8/VP9 (profile 0) with registered VPX | H.264, VP8, VP9 (profile 0) |
/// | WHIP/WHEP audio | Opus | Opus |
/// | HLG composition | 10-bit HLG with HEVC Main10 encoding | 10-bit HLG with HEVC Main10 or AV1 Main10 encoding |
/// | Rendering | Core Image / Metal | OpenGL; optional Vulkan for SDR |
/// | Portable scenes | Native SceneFile ZIP with embedded media | Same portable SceneFile format |
/// | Local video assets | AssetScreenObject; video track only | AssetScreenObject; video track only |
///
/// Codec support has three separate requirements: the transport must carry it,
/// a compatible system or registered software encoder/decoder must be available,
/// and the peer must accept the stream. Profile, size, frame rate and concurrent codec use also matter.
/// An OS capability listing is not a successful encode/decode test.
/// The SRT rows describe these SDKs' MPEG-TS implementation, rather than every
/// codec that the MPEG-TS container can represent.
///
/// Swift's default streaming encoder uses VideoToolbox H.264/HEVC. Registering
/// AOMHaishinKit or VPXHaishinKit codec factories enables their software codecs
/// on the supported native transports above. This Flutter bridge links and
/// registers AOM/VPX before creating sessions or reporting encoder availability.
/// Native hosts may pre-register these identifiers; their factories are preserved
/// and discovery reflects the encoding capabilities of those exact factories.
/// AV1/VP8/VP9 publishing uses 8-bit SDR software encoding on iOS 16+ and macOS
/// 12+. iOS 15 keeps software decoding; normal Flutter camera/composition input
/// cannot be converted for these encoders and explicit publishing selection fails.
/// RTMP AV1 reception prefers supported VideoToolbox hardware, with AOM fallback
/// on unsupported hardware. Software decoding does not support HDR.
///
/// ### Flutter exposure and migration status
///
/// PR references describe the existing APIs. Apple software codec registration
/// and selection are unreleased. Use matching package and native release versions.
///
/// | Flutter capability | iOS / macOS | Android | Availability |
/// | --- | --- | --- | --- |
/// | RTMP/RTMPS, SRT, WHIP publishing and WHEP playback | Native session bridge | Native session bridge | Included in 0.20.0 |
/// | RTMP playback codec detection | Native H.264/HEVC/AV1/VP8/VP9 receive behavior | Native H.264/HEVC/AV1/VP8/VP9 receive behavior | Apple software decoding: unreleased; no publishing codec selection required |
/// | Native encoder discovery and codec selection | RTMP five codecs; SRT H.264/HEVC; WHIP H.264/VP8/VP9 | RTMP five codecs; SRT H.264/HEVC; WHIP H.264/VP8/VP9 | Apple software codecs: unreleased; existing API: [PR #204](https://github.com/HaishinKit/HaishinKit.dart/pull/204) |
/// | HLG capture and native HDR preview | iOS 16+; macOS remains SDR | Android 13+ | RTMP only; [PR #204](https://github.com/HaishinKit/HaishinKit.dart/pull/204) |
/// | Scene export/import and local video assets | iOS/macOS | Android | [PR #206](https://github.com/HaishinKit/HaishinKit.dart/pull/206) |
/// | Explicit audio codec selection / complete audio capability report | Not exposed | Not exposed | Protocol defaults: AAC for RTMP/SRT, Opus for WHIP |
/// | Native recording and video-effect controls | Not exposed | Not exposed | Native SDK APIs are broader than the Flutter bridge |
/// | Vulkan backend selection | Not applicable | Not exposed; Flutter previews use OpenGL | Native module selection does not change Flutter's preview API |
///
/// HLG additionally needs a compatible camera, Main10 encoder, display, and
/// server/player. HDR previews require the new native-surface widget; the legacy
/// Flutter texture is SDR-only. The portable scene bridge packages local media,
/// not capture permissions/devices, session settings or connection credentials.
/// Its archive/resource limit is 32 MiB. Unsupported scene objects remain
/// invisible and retain their serialized content for re-export.
///
/// Native Swift also targets tvOS, visionOS and Mac Catalyst; this Flutter
/// package declares only iOS and macOS on Apple platforms. Do not infer Flutter
/// support from native package targets. AssetScreenObject is unavailable on
/// native visionOS, and its example uses a generated test signal for publishing.
///
/// Sources for this comparison:
/// [Swift encoder settings](https://github.com/HaishinKit/HaishinKit.swift/blob/2.3.3/HaishinKit/Sources/Codec/VideoCodecSettings.swift),
/// [Swift AV1 reception](https://github.com/HaishinKit/HaishinKit.swift/blob/2.3.3/HaishinKit/Sources/Docs.docc/av1-playback.md),
/// [Swift RTC formats](https://github.com/HaishinKit/HaishinKit.swift/blob/2.3.3/RTCHaishinKit/Sources/RTC/RTCStream.swift),
/// [Kotlin RTMP muxer](https://github.com/HaishinKit/HaishinKit.kt/blob/0.21.1/rtmp/src/main/java/com/haishinkit/rtmp/RtmpMuxer.kt),
/// [Kotlin SRT stream](https://github.com/HaishinKit/HaishinKit.kt/blob/0.21.1/srt/src/main/java/com/haishinkit/srt/SrtStream.kt),
/// [Kotlin RTC formats](https://github.com/HaishinKit/HaishinKit.kt/blob/0.21.1/rtc/src/main/java/com/haishinkit/rtc/RtcVideoCodec.kt).
/// Refresh both the native release tags and Flutter exposure table when
/// upgrading dependencies; a platform codec's presence alone is insufficient.
///
/// ## Publishing and session lifecycle
///
/// The transport comes from the URL. Include the RTMP stream name in the full
/// RTMP/RTMPS URL; pass complete SRT URLs with their query options. WHIP publishes
/// and WHEP plays back using their respective complete HTTP(S) endpoints.
///
/// ```dart
/// final mixer = await MediaMixer.create();
/// await mixer.attachAudio(0, AudioSource(sampleRate: 48000));
/// final cameras = await HaishinKitPlatformInterface.instance.videoSources;
/// if (cameras.isEmpty) throw StateError('No camera is available.');
/// await mixer.attachVideo(0, cameras.first);
/// final session = await StreamSession.create(
///   'https://example.com/whip',
///   StreamSessionMode.publish,
/// );
/// await mixer.startRunning();
/// await session.connect();
/// // When finished, including after failure or cancellation:
/// await session.close();
/// await session.dispose();
/// await mixer.dispose();
/// ```
///
/// Observe [StreamSession.readyState] and handle [StreamSessionException] from
/// connection attempts. The 48 kHz capture option in this example applies to
/// Android; native capture behavior on Apple platforms is managed by the bridge.
/// Android WHIP uses Opus and H.264 Baseline level 3.1, so keep custom video
/// settings within those capabilities.
///
/// ## Playback
///
/// ```dart
/// final session = await StreamSession.create(
///   'https://example.com/whep',
///   StreamSessionMode.playback,
/// );
/// ```
///
/// Put [StreamSessionView] in the widget tree before calling
/// [StreamSession.connect]. Close and dispose the session when playback finishes.
/// SRT and HTTP(S) endpoints preserve paths/query parameters and do not use a
/// separate RTMP stream-name field. The Dart API currently uses native default
/// ICE/authentication settings, without parameters for bearer tokens or STUN/TURN.
///
/// ## Video assets and portable scenes
///
/// [AssetScreenObject] renders a local video's picture without mixing its audio.
/// Supply a file URI or copy bundled/downloaded bytes into screen-owned storage:
///
/// ```dart
/// final source = await mixer.screen!.cacheAsset(videoBytes, extension: 'mp4');
/// final clip = AssetScreenObject()
///   ..source = source
///   ..isLooping = true
///   ..size = const ScreenObjectSize(width: 320, height: 240);
/// mixer.screen!.addChild(clip);
/// ```
///
/// `await mixer.screen!.exportScene()` captures the actual native composition,
/// including the default camera node, as a `.scene` ZIP with local media.
/// Persist the returned bytes using your app's file-storage UI. Restore with
/// `await mixer.screen!.importScene(bytes)` while disconnected. Capture must be
/// running for Android's frame-coherent export. Await scene operations before
/// editing or disposing. Scene archives and packaged resources are limited to
/// 32 MiB by the Flutter bridge. The native reader validates the shared archive
/// format. Scene files do not attach capture devices or restore session settings.
///
/// Imported children are [RestoredScreenObject] nodes with stable IDs, editable
/// layout and retained type/element properties. Unsupported objects/resources
/// survive subsequent exports without rendering. Screen-owned media URIs expire
/// on disposal; export a scene before disposing to persist media elsewhere.

/// ## Video codecs and HLG HDR
///
/// Query `HaishinKitPlatformInterface.instance.supportedVideoCodecs()` for native
/// encoders. iOS 16+ and macOS include AOM/VPX encoders for 8-bit SDR; Android
/// reports OS encoders. Server/protocol support is a separate requirement:
/// RTMP publishes H.264/HEVC/AV1/VP8/VP9, SRT publishes H.264/HEVC, and WHIP
/// publishes H.264/VP8/VP9. Use only codecs returned by the availability query.
/// The Apple bridge registers software codecs automatically; registration does
/// not guarantee that every profile, size or frame rate can be encoded.
///
/// Use `await session.setVideoCodec(codec)` before connecting to preserve native
/// bitrate and dimensions. `setVideoSettings` explicitly applies all fields.
///
/// HLG capture and display require iOS 16+ or Android 13+, compatible camera,
/// encoder and display hardware, and an Enhanced RTMP server. Select the same
/// immutable range when creating the mixer and session:
///
/// ```dart
/// final mixer = await MediaMixer.create(options: const MediaMixerOptions(
///   dynamicRangeMode: DynamicRangeMode.hlg,
/// ));
/// final session = await StreamSession.create(
///   'rtmp://example.com/live/camera', StreamSessionMode.publish,
///   dynamicRangeMode: DynamicRangeMode.hlg,
/// );
/// await session.setVideoCodec(VideoCodec.hevc);
/// ```
///
/// Attach capture sources and start the mixer as usual. Use [StreamSessionView]
/// for the HDR preview; the legacy texture widget is SDR-only. HLG publishing
/// uses HEVC Main10 on iOS and HEVC Main10 or AV1 Main10 on supported Android
/// devices. HDR mode is RTMP-only in this plugin; macOS remains SDR. For playback,
/// select the range when creating the session and use [StreamSessionView]. Apple
/// HLG playback supports HEVC; AV1 HDR metadata is outside the native Apple SDK.
///
/// ## Developing the plugin
///
/// Regenerate data classes after editing their source definitions:
///
/// ```sh
/// dart run build_runner build --delete-conflicting-outputs
/// ```
library;

export 'src/desktop/haishin_kit_desktop.dart';
export 'src/screen_object/asset_screen_object.dart';
export 'src/screen_object/restored_screen_object.dart';

// HaishinKit
export 'src/haishin_kit/platform_interface_haishin_kit.dart';
// MediaMixer
export 'src/media_mixer/audio_mixer_settings.dart';
export 'src/media_mixer/audio_source.dart';
export 'src/media_mixer/media_mixer.dart';
export 'src/media_mixer/media_mixer_exception.dart';
export 'src/media_mixer/media_mixer_options.dart';
export 'src/media_mixer/video_mixer_settings.dart';
export 'src/media_mixer/video_source.dart';
export 'src/screen_object/horizontal_alignment.dart';
// ScreenObject
export 'src/haishin_kit/video_gravity.dart';
export 'src/screen_object/screen_coordinate_transform.dart';
export 'src/screen_object/screen_object_editor.dart';
export 'src/screen_object/image_screen_object.dart';
export 'src/screen_object/screen.dart';
export 'src/screen_object/screen_object.dart';
export 'src/screen_object/screen_object_container.dart';
export 'src/screen_object/screen_object_edge_insets.dart';
export 'src/screen_object/screen_object_size.dart';
export 'src/screen_object/text_screen_object.dart';
export 'src/screen_object/vertical_alignment.dart';
export 'src/screen_object/video_screen_object.dart';
// StreamSession
export 'src/stream_session/audio_codec_settings.dart';
export 'src/stream_session/stream_session.dart';
export 'src/stream_session/stream_session_exception.dart';
export 'src/stream_session/stream_session_mode.dart';
export 'src/stream_session/stream_session_ready_state.dart';
export 'src/stream_session/stream_session_view_texture.dart';
export 'src/stream_session/video_codec_settings.dart';

export 'src/media_mixer/dynamic_range_mode.dart';

export 'src/stream_session/stream_session_view.dart';
