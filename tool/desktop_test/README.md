# 🖥️ Windows and Linux integration tests

Flutter loads the desktop plugin automatically. Build an x64 Flutter app
with this repository as a path dependency. Flutter's CMake build publishes
the .NET 10 Native AOT library in Release mode and bundles it alongside the
Windows executable or under the Linux bundle's `lib/` directory.

## 🧰 Requirements

Use Flutter 3.44+, Dart 3.12+, the .NET 10 SDK and NuGet access. Install
Desktop development with C++ and a Windows SDK on Windows. On glibc Linux
install clang, zlib and libepoxy development headers alongside Flutter's build tools.

The [NuGet providers](https://www.nuget.org/packages/HaishinKit.Codecs/0.1.0-preview.2)
register codecs. Supply their native dependencies in the app's library
search path. Windows can use Media Foundation for H.264 and AAC. Linux
requires OpenH264, its [matching bridge](https://github.com/HaishinKit/HaishinKit.net/tree/43aa5178ff8a44cc1a82da0e6df5f545751ee03f/Codecs/OpenH264/native)
and `libfdk-aac.so.2` for the H.264 test. Optional transports need libsrt
or libdatachannel and the corresponding codecs. Check distribution terms
before bundling third-party libraries.

To bundle selected libraries, set `HAISHINKIT_RUNTIME_LIBRARIES` before
the first Flutter build. CMake caches this semicolon-separated list of
absolute paths. Reconfigure after changing it. For example:

```sh
export HAISHINKIT_RUNTIME_LIBRARIES="/opt/hk/libhkopenh264.so;/opt/hk/libfdk-aac.so.2;/opt/hk/libhkaom.so"
flutter build linux --release
```

Include transitive dependencies or install them on the host. For example,
the bridges above may link against system OpenH264 and libaom. Check with
`ldd`. The build does not fetch optional codec libraries.

For a build host without the .NET SDK, set `HAISHINKIT_PREBUILT` to the
absolute path of a trusted `HaishinKitFFI.dll` or `HaishinKitFFI.so`
published for the same architecture and source revision. This skips
NuGet restore and Native AOT compilation. Rebuild that binary when the
bridge changes. Set `HAISHINKIT_NOTICES` to an absolute path containing
your distribution's notices to install it as `HaishinKit-NOTICES.txt`
beside the library. Both values are cached by CMake. The application
distributor supplies and reviews the notices and the selected binaries.

## 🧪 Run from the repository root

The tests use an ephemeral loopback RTMP listener and synthetic overlays.
They do not require camera or microphone access. The test runner bypasses
the app build, so supply the absolute path to the library.

Windows PowerShell

```powershell
flutter pub get --no-example
dotnet build tool/desktop_test/Listener.csproj -c Release
dotnet publish native/haishin_kit -c Release -r win-x64 -o build/desktop
flutter test --no-pub --dart-define="HAISHINKIT_LIBRARY=$PWD\build\desktop\HaishinKitFFI.dll" --dart-define=HAISHINKIT_TEST_H264=true tool/desktop_test
```

Linux x64

```sh
flutter pub get --no-example
dotnet build tool/desktop_test/Listener.csproj -c Release
dotnet publish native/haishin_kit -c Release -r linux-x64 -o build/desktop
flutter test --no-pub --dart-define="HAISHINKIT_LIBRARY=$PWD/build/desktop/HaishinKitFFI.so" --dart-define=HAISHINKIT_TEST_H264=true tool/desktop_test
```

Omit the H.264 flag to run without an encoder. The H.264 test sends a
composited frame and checks for data at the decoder input. Use the
[standalone probe](../dotnet_ffi/README.md) for a byte-exact VP8 comparison.

With H.264 and AAC installed, add
`--dart-define=HAISHINKIT_TEST_BACKPRESSURE=true` to exercise a stalled
receiver. A loopback proxy pauses reads after the first decoded access unit.
The test checks UI responsiveness, scene export, shutdown and mixer reuse.

To exercise both endpoints, also pass
`--dart-define=HAISHINKIT_MEDIAMTX=<absolute path to MediaMTX 1.22.1>`.
This starts a loopback-only server, publishes the sample MP4 through
`MediaMixer`, and checks for decoded pixels in a second `StreamSession`.
The test stops its server on exit.
Add `--dart-define=HAISHINKIT_TEST_SRT=true` to run the same relay test
over SRT with `srt.dll` or `libsrt.so` on the library search path.

For the RTMP relay test, add `--dart-define=HAISHINKIT_TEST_HLG=av1`
with a Main10-capable AV1 provider. This checks the decoded bit depth
before SDR conversion. The sample clip is SDR, so this checks the pipeline
without validating HDR camera capture or display brightness.

See [WHIP, WHEP and RTMPS](protocol.md) and [audio loopback](audio.md)
for optional tests. To open camera index 0 locally, run `devices_test.dart`
with `--dart-define=HAISHINKIT_CAMERA=0`. The test checks frame delivery
without recording or transmitting the camera stream.

To test the engine texture, copy `texture_smoke.dart` into a desktop app
as `lib/texture_smoke.dart`, add this checkout as a path dependency, and
build with `flutter build linux --release -t lib/texture_smoke.dart`
(use `windows` on Windows). Run the executable with a display. It checks
the 320×240 texture size and reads back the text overlay before exiting.

## 🎬 Desktop scope

Create the mixer before the publishing session. The newest live mixer
matching the session's dynamic range supplies its output. Use a single mixer
per composition and stop publishing before resizing. Windows maps the
default 80 kbps AAC request to 96 kbps for Media Foundation.

`VideoMixerSettings.mainTrack` selects the background camera. Passthrough
suppresses screen overlays and uses the selected camera at the mixer's
output dimensions. `AudioMixerSettings.mainTrack` selects the audible
microphone track unless `multiTrackAudioMixingEnabled` is set at creation.
Track IDs range from 0 through 255. The Dart audio source selects the
default microphone. Multiple track IDs do not select different devices.
Windows resolves the default multimedia input. Linux uses `wpctl` for
PipeWire and `PULSE_SOURCE` or `pactl` for PulseAudio. If the default
cannot be resolved and several inputs exist, attachment fails instead
of choosing the first device.

Desktop previews use D3D11 on Windows and OpenGL on Linux with a CPU
fallback. Frames are copied to the texture at up to 30 fps. HLG uses
10-bit P010 composition and requires RTMP(S) with a compatible HEVC or
AV1 encoder. Flutter previews are tone mapped to SDR. The native texture
reuses its staging buffer. The current CPU compositor still requires a GPU
upload. On Windows, pass `--dart-define=HAISHINKIT_HDR_MONITOR=true`
to show a separate HDR10 monitor window for P010 frames on an HDR-enabled
10-bit display. The embedded preview remains SDR, including on Linux.

Scene archives support one scene with nested containers, text, images,
camera tracks and embedded video. Ordinary exports use the version 1
format shared with Swift 2.3.3 and Kotlin 0.21.2. Scenes with rights
metadata retain the .NET 0.2.0 format, which those mobile SDKs cannot
read. An imported scene uses only its explicit camera nodes. Limits are
16 levels, 255 child nodes, 32 MiB for archives and embedded media,
4 MiB for scene JSON and 16,777,216 resolved text and image pixels on
import. Children inherit visibility
and can extend beyond their parent's bounds. Video corner masks and
aspect-fill cropping apply to each video object's own box.
