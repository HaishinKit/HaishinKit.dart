# 📡 [HaishinKit](https://haishinkit.com/) Plugin

[![Dart CI](https://github.com/HaishinKit/HaishinKit.dart/actions/workflows/dart.yml/badge.svg?branch=main)](https://github.com/HaishinKit/HaishinKit.dart/actions/workflows/dart.yml)
[![pub package](https://img.shields.io/pub/v/haishin_kit.svg)](https://pub.dev/packages/haishin_kit)
[![Android API 24+](https://img.shields.io/badge/Android-API%2024%2B-3DDC84?logo=android&logoColor=white)](#-installation)
[![Apple platforms](https://img.shields.io/badge/Apple-iOS%2015%2B%20%7C%20macOS%2012%2B-black?logo=apple)](#-installation)
[![Windows x64 beta](https://img.shields.io/badge/Windows-x64%20beta-0078D4)](#-installation)
[![Linux x64 beta](https://img.shields.io/badge/Linux-x64%20beta-FCC624?logo=linux&logoColor=black)](#-installation)
[![BSD-3-Clause](https://img.shields.io/badge/License-BSD--3--Clause-blue)](LICENSE)

HaishinKit brings live audio and video streaming to Flutter on Android, iOS,
macOS, **Windows x64 (beta)**, and **Linux x64 (beta)**. Capture, compose,
preview, publish, and play streams with RTMP, RTMPS, SRT, WHIP, and WHEP.

Windows and Linux use HaishinKit.net through Dart FFI. The same `MediaMixer`,
`StreamSession`, and `StreamSessionView` APIs support native textures and
RTMP(S) HLG streaming with SDR previews. See the
[desktop build and test guide](tool/desktop_test/README.md) for codec
dependencies and platform limitations.

[API reference](https://docs.haishinkit.com/dart/latest/) ·
[pub.dev](https://pub.dev/packages/haishin_kit) · [Example app](example/README.md)

## 💖 Sponsorship

[Support HaishinKit on GitHub Sponsors](https://github.com/sponsors/shogo4405) to help fund ongoing maintenance and streaming compatibility testing.

## 🎨 Features

- Camera and microphone capture through a common `MediaMixer` interface.
- RTMP/RTMPS and SRT publishing/playback, WHIP publishing, and WHEP playback.
- Text, image, and video compositions, snapshots, and ScreenObject editing APIs.
- Local video asset composition and portable scene files with embedded media.
- Native video textures for Flutter previews and playback.
- Native video codec selection, including Apple AOM/VPX software encoding and Android OS encoders.
- HLG capture and native HDR previews on supported iOS and Android devices.
- A common `StreamSession` lifecycle across supported platforms.

## 📦 Installation

For the stable mobile and macOS release, add the published package to your app's `pubspec.yaml`:

```yaml
dependencies:
  haishin_kit: ^0.20.0
```

For the **Windows and Linux x64 beta** (`0.21.0-beta.1`), use a local checkout:

```yaml
dependencies:
  haishin_kit:
    path: ../HaishinKit.dart
```

```sh
flutter pub get
```

Use **Flutter 3.44+** and **Dart 3.12+**. Platform requirements:

| Platform | Minimum |
|---|---|
| Android | Android 7 / API 24 with Flutter 3.44; compile SDK 37+ |
| iOS | iOS 15; Xcode 26+ |
| macOS | macOS 12; Xcode 26+ |
| Windows beta | x64, Visual Studio C++ desktop tools and Windows SDK |
| Linux beta | x64, glibc, GTK 3, libepoxy, clang and zlib development files |

Windows and Linux builds require the .NET 10 SDK or a matching prebuilt Native AOT library.

The Android app minimum follows Flutter's SDK minimum; the native bridge declares
API 23. Android WHIP audio publishing requires an Opus encoder, provided by
Android 10+.

Apple builds use Swift Package Manager. Enable it before building:

```sh
flutter config --enable-swift-package-manager
```

See the [integration guide in the library documentation](https://github.com/HaishinKit/HaishinKit.dart/blob/main/lib/haishin_kit.dart)
for permissions, Android build properties, Apple setup, and session lifecycle.

## 📚 Documentation

Use the generated [dartdoc reference](https://docs.haishinkit.com/dart/latest/)
for capture, composition, stream sessions, and protocol integration.

The [library documentation source](lib/haishin_kit.dart) includes a versioned
Swift/Kotlin feature comparison and tracks which native features Flutter exposes.

The stable install example targets **0.20.0**. The `main` branch may include changes
ahead of the published package or API reference; use a matching release tag when
working with a published version.

## 🐾 Examples

The [Flutter sample](example/README.md) demonstrates camera publishing, playback,
text/image overlays, optional picture-in-picture camera capture, and touch editing.
Its studio interface keeps the preview clear, with camera tools in a bottom sheet.

Flutter example running on Android (English, Pixel 5a):

<p>
  <img src="https://raw.githubusercontent.com/HaishinKit/HaishinKit.dart/0.20.0/example/design/screenshots/publish.png" width="240" alt="Flutter sample publishing screen with a live camera preview in English on a Pixel 5a">
  <img src="https://raw.githubusercontent.com/HaishinKit/HaishinKit.dart/0.20.0/example/design/screenshots/settings.png" width="240" alt="Flutter sample connection settings in English on a Pixel 5a">
  <img src="https://raw.githubusercontent.com/HaishinKit/HaishinKit.dart/0.20.0/example/design/screenshots/playback.png" width="240" alt="Flutter sample playback waiting screen in English on a Pixel 5a">
</p>

From a repository checkout:

```sh
cd example
flutter pub get
flutter run
```

A reachable streaming server is required for publishing/playback. See the
[example guide](example/README.md) for endpoint settings and platform setup.

## 🌏 Native projects

- [HaishinKit.swift](https://github.com/HaishinKit/HaishinKit.swift) — Apple platforms.
- [HaishinKit.kt](https://github.com/HaishinKit/HaishinKit.kt) — Android.
- [HaishinKit.net](https://github.com/HaishinKit/HaishinKit.net) — Windows and Linux (beta).

## 💖 Support

See the [support guide](https://github.com/HaishinKit/.github/blob/main/SUPPORT.md) for bug reports, questions, and paid development.

## 📜 License

[BSD 3-Clause](LICENSE). Native dependencies carry their own licenses;
see the native projects for third-party notices.
