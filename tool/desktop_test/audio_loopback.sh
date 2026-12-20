#!/bin/sh
# Run from the project root with MEDIAMTX and HAISHINKIT_LIBRARY set.
# Requires PulseAudio, pactl and pacat. Never load hardware discovery modules.
set -eu
: "${MEDIAMTX:?set MEDIAMTX to the MediaMTX executable}"
: "${HAISHINKIT_LIBRARY:?set HAISHINKIT_LIBRARY to HaishinKitFFI.so}"
# A running desktop daemon can already own org.PulseAudio1 on the session bus.
if [ "${HK_PRIVATE_BUS:-}" != 1 ] && command -v dbus-run-session >/dev/null 2>&1; then
  exec dbus-run-session -- env HK_PRIVATE_BUS=1 sh "$0"
fi
umask 077
dir=$(mktemp -d)
export PULSE_SERVER="unix:$dir/socket" PULSE_RUNTIME_PATH="$dir/runtime"
export PULSE_STATE_PATH="$dir/state" PULSE_COOKIE="$dir/cookie"
unset PULSE_SOURCE
export PULSE_SINK=speaker PIPEWIRE_REMOTE="$dir/no-pipewire"
export PULSE_CLIENTCONFIG="$dir/client.conf"
printf 'autospawn = no\nenable-shm = no\n' > "$PULSE_CLIENTCONFIG"
mkdir "$dir/runtime" "$dir/state"
head -c 256 /dev/urandom > "$PULSE_COOKIE"
XDG_CONFIG_HOME="$dir/config" pulseaudio -n --daemonize=no \
  --exit-idle-time=-1 --use-pid-file=no \
  --load="module-native-protocol-unix socket=$dir/socket auth-cookie=$PULSE_COOKIE" \
  --load="module-null-sink sink_name=speaker rate=48000 channels=2" \
  --load="module-null-sink sink_name=tone rate=48000 channels=2" \
  --load="module-remap-source master=speaker.monitor source_name=decoy" \
  --load="module-remap-source master=tone.monitor source_name=virtual_mic" &
pid=$!
cleanup() {
  kill "$pid" 2>/dev/null || :
  wait "$pid" || :
  rm -rf -- "$dir"
}
trap cleanup EXIT
for i in 1 2 3 4 5; do
  if pactl list short sources 2>/dev/null | grep -q virtual_mic; then break; fi
  sleep 1
done
pactl list short sources
# Only the private daemon at this exact socket receives this command.
pactl --server="$PULSE_SERVER" set-default-source virtual_mic
if [ "${HAISHINKIT_TEST_PULSE_SOURCE:-false}" = true ]; then
  pactl --server="$PULSE_SERVER" set-default-source decoy
  export PULSE_SOURCE=virtual_mic
fi
flutter test --no-pub -r expanded \
  --dart-define="HAISHINKIT_MEDIAMTX=$MEDIAMTX" \
  --dart-define="HAISHINKIT_LIBRARY=$HAISHINKIT_LIBRARY" \
  --dart-define="HAISHINKIT_TEST_MULTI_AUDIO=${HAISHINKIT_TEST_MULTI_AUDIO:-false}" \
  --dart-define="HAISHINKIT_VIRTUAL_PULSE=$PULSE_SERVER" \
  tool/desktop_test/audio_test.dart
