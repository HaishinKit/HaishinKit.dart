# 🔁 Local WHIP/WHEP and RTMPS tests

Use the [desktop build instructions](README.md) and MediaMTX 1.22.1.
The tests bind the relay to IPv4 loopback, publish a text overlay with
H.264, and check for a nonblank 320×240 frame from a second session.
No capture device or external service is needed.

## 📡 WHIP and WHEP

Make libdatachannel 0.25.0 with media support and libopus available to
the process. On Windows the expected names are `datachannel.dll` and
`libopus.dll`. On Linux use `libdatachannel.so` and `libopus.so`.
Pass `--dart-define=HAISHINKIT_TEST_WEBRTC=true` along with the absolute
`HAISHINKIT_MEDIAMTX` and `HAISHINKIT_LIBRARY` paths from the desktop tests.
This exercises HTTP signaling and local WebRTC media.

To include VP8 and VP9, add `--dart-define=HAISHINKIT_TEST_VPX=true`
and provide the matching HaishinKit VPX bridge and libvpx. The libvpx
encoder requires a two-second keyframe interval. The WHEP player selects
the same codec as the publisher via `setVideoCodec` before connecting.

## 🔐 RTMPS

Set `HAISHINKIT_TEST_CERT` and `HAISHINKIT_TEST_KEY` to the absolute
paths of a trusted test certificate for 127.0.0.1 and its PEM key.
For example, on Linux run both tests from the project root with temporary
trust scoped to the test process. Set `MEDIAMTX` to the absolute executable
path before running.

```sh
(
  set -eu
  tmp=$(mktemp -d)
  trap 'rm -f "$tmp/test.crt" "$tmp/test.key" && rmdir "$tmp"' EXIT
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
    -subj /CN=localhost -addext subjectAltName=IP:127.0.0.1 \
    -keyout "$tmp/test.key" -out "$tmp/test.crt"
  SSL_CERT_FILE="$tmp/test.crt" flutter test --no-pub \
    --dart-define="HAISHINKIT_LIBRARY=$PWD/build/desktop/HaishinKitFFI.so" \
    --dart-define="HAISHINKIT_MEDIAMTX=$MEDIAMTX" \
    --dart-define=HAISHINKIT_TEST_WEBRTC=true \
    --dart-define="HAISHINKIT_TEST_CERT=$tmp/test.crt" \
    --dart-define="HAISHINKIT_TEST_KEY=$tmp/test.key" \
    tool/desktop_test/protocol_test.dart
)
```

For a negative test, use a self-signed certificate outside the system
trust store and add `--dart-define=HAISHINKIT_TEST_UNTRUSTED_CERT=true`
without setting `SSL_CERT_FILE`. This checks that a Dart TLS client
trusting only the supplied certificate can reach the RTMP handshake,
then verifies the native session rejects the untrusted endpoint.
The negative test does not exercise successful native RTMPS playback.
