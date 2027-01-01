## Unreleased

* Update the Windows and Linux Native AOT bridge to HaishinKit.net 0.1.0. Rebuild any precompiled `HaishinKitFFI` library before using it with this version.
* Compile the Android sources with AGP's built-in Kotlin instead of applying the Kotlin Gradle Plugin, so Flutter no longer warns that apps depending on this plugin will fail to build on future versions.

## 0.21.0

* Add Windows and Linux x64 beta support through Dart FFI and HaishinKit.net Native AOT. Use the existing MediaMixer, StreamSession and StreamSessionView APIs.
* Add desktop sample runners, native texture previews, scene composition and RTMP(S), SRT, WHIP and WHEP integration tests. Codec and transport availability depends on native libraries.
* Support 10-bit HLG over RTMP(S) with SDR Flutter previews and an optional Windows HDR10 monitor. Physical capture devices and HDR display output still need hardware validation.

* Fix black video when an initially hidden or collapsed `StreamSessionViewTexture` becomes visible.
* Fix exceptions when `StreamSessionViewTexture` is removed during a pending resize, texture registration, or texture update.
* Update Android RTMP, SRT, RTC, and core dependencies to HaishinKit.kt 0.21.2.
* Preserve automatic Dart audio mixer settings when converting to Android's fixed output format, and report invalid or locked format changes as platform errors.
* Update the iOS/macOS native dependency to HaishinKit.swift 2.3.3 and libdatachannel 0.25.0.
* Register AOM/VPX codec factories before creating Apple sessions, enabling SDR AV1/VP8/VP9 publishing and playback.
* Expose Apple software encoders in codec discovery and sample settings, filtered by transport and dynamic range.
* Reject codec switches while connecting or connected and retain the last accepted Dart codec on failure.
* Allow outgoing network connections from the sandboxed macOS example.
* Preserve codec factories registered by native hosts, reflect their available encoders, and retain H.264 for custom session schemes.
* Keep the Dart codec cache consistent across out-of-order acknowledgements without changing native request ordering.
* Require iOS 16+ for Flutter software video publishing while retaining iOS 15 software decoding.

## 0.20.0

* Add portable scene export/import with packaged local media and stable restored object IDs.
* Add AssetScreenObject local video playback and a looping sample video in the example.
* Add sample scene file dialogs and preserve loaded composition dimensions for publishing.

* Add OS video encoder discovery and codec selection, including Android RTMP AV1, VP8, and VP9.
* Add HLG capture and native HDR preview surfaces on supported iOS and Android devices.
* Add sample settings for publishing codecs and HLG with protocol-aware choices.

* Match sample composition and encoder orientation before connecting; keep live output dimensions fixed.

* Update Android native dependencies to HaishinKit.kt 0.21.1 and migrate to its renamed RTC APIs.
* Update the iOS/macOS native dependency to HaishinKit.swift 2.3.2.
* Keep screen object corner radius updates in sync on iOS and macOS.

## 0.19.1

* Update Android native dependencies to HaishinKit.kt 0.20.5.
* Update the iOS/macOS native dependency to HaishinKit.swift 2.3.1.
* Replace deprecated Flutter Material imports in the library.
* Refresh the example UI and update its development dependencies. The example requires Flutter 3.47 and Dart 3.13 or newer.
* Remove obsolete CocoaPods wiring from the iOS example, which uses Swift Package Manager.
* Align iOS example simulator builds with the arm64 native SRT/RTC binaries.

## 0.19.0

* Update Android dependencies to HaishinKit.kt 0.20.3.
* Add Android WHIP publishing and WHEP playback with API 23 support.
* Add Android screen object corner radii with backward-compatible snapshots.
* Add screen object editing APIs for hit testing, positioning, resizing, and native bounds queries, with an interactive example.
* Batch layout changes while preserving automatic object sizing.
* Improve English API documentation and document WHIP/WHEP support on Android, iOS, and macOS.

## 0.18.0

* Preserve complete SRT URLs in the example without appending the RTMP stream name.
* Register Android SRT sessions through the HaishinKit.kt SRT module.
* Update Android dependencies to HaishinKit.kt 0.20.2 and require Android API 23 or newer.
* Use OpenGL for Android texture previews and explicitly release rendering resources when disposing a preview.
* Update Dart dependencies and migrate model generation to Freezed 3. Require Dart 3.12, bundled with Flutter 3.44.

## 0.17.0

* Update Android dependencies to HaishinKit.kt 0.19.0 and iOS/macOS dependencies to HaishinKit.swift 2.3.0.
* Fix cross-platform screen snapshots, including unique object identifiers, nested children, ARGB text colors, and fractional font sizes.
* Align Android screen layout and text rendering with the Swift implementation.
* Require Flutter 3.44 or newer, plus Swift Package Manager and Xcode 26 or newer for Apple platforms. Remove the obsolete CocoaPods specification; minimum deployment targets remain iOS 15 and macOS 12.
* Update the API reference and native dependency setup instructions.

## 0.16.0

* Add screen composition with image, text, and camera-track objects.
* Add native screen sizing, layout updates, and screen object disposal on iOS and macOS.
* Rename `ScreenObject.frame` to `size`.
* Add `MediaMixerOptions` for capture session configuration.
* Add video gravity controls for texture previews and update native texture handling.
* Update Android dependencies to HaishinKit.kt 0.18.2 and use the development version of HaishinKit.swift required by the screen APIs.

## 0.15.0

* Bump up HaishinKit.swift to 2.1.3
* Bump up HaishinKit.kt to 0.16.0

## 0.14.3

* Support macOS and SPM.
* Bump up HaishinKit.swift to 2.0.7

## 0.14.2

* fixed https://github.com/shogo4405/HaishinKit.dart/issues/78

## 0.14.1

* Bump up HaishinKit.swift to 2.0.4
* Bump up HaishinKit.kt to 0.14.2

## 0.14.0

* Bump up HaishinKit.kt to 0.14.1
* Bump up HaishinKit.swift to 2.0.1
    * iOS require version 13.0

## 0.13.0

* Bump up HaishinKit.kt to 0.13.2

## 0.12.0

* Bump up HaishinKit.swift to 1.7.3
    * iOS require version 12.0

## 0.11.3

* Bump up HaishinKit.swift to 1.5.8
