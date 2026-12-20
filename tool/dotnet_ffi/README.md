# 📡 Dart to HaishinKit for .NET

This standalone experiment passes one encoded VP8 frame from Dart to
[HaishinKit.Streaming.Rtmp 0.1.0-preview.1](https://www.nuget.org/packages/HaishinKit.Streaming.Rtmp/0.1.0-preview.1)
through a .NET Native AOT shared library. It does not register a Flutter plugin.

## 🧪 Run on the target machine

Use Dart 3.12+, the .NET 10 SDK and the
[Native AOT build tools](https://learn.microsoft.com/en-us/dotnet/core/deploying/native-aot/#prerequisites)
for the host. In the directory containing `probe.dart`, run the command for
the architecture of your Dart process.

| Host | Command |
| --- | --- |
| Windows x64 | `dotnet publish native -c Release -r win-x64 -o build` |
| Linux x64 (glibc) | `dotnet publish native -c Release -r linux-x64 -o build` |
| macOS arm64 | `dotnet publish native -c Release -r osx-arm64 -o build` |

Run `dart probe.dart` in the same directory. No Flutter SDK, Dart packages,
external streaming server, credentials or capture devices are required.

## 🔎 Expected result

Each run creates two successive pairs of sessions on ephemeral IPv4 loopback
ports. Expect two lines like this and exit code zero.

```text
PASS  connecting -> open -> closing -> closed  |  VP8 83 bytes matched
```

The .NET listener compares the compressed bytes at the decoder input. Dart
checks the publisher's state notifications. This does not test decoding,
audio, hardware codecs, Flutter textures or packaging with a Flutter app.
