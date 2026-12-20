# 🔊 Linux virtual audio integration test

Run from the repository root after the [desktop build](README.md). Use
MediaMTX 1.22.1, PulseAudio with its native protocol, null sink and remap
source modules, `pactl`, `pacat`, OpenH264 with the HaishinKit bridge and
FDK AAC. Make their binaries and libraries available on the process search
path. This test runs separately from the default Flutter test suite.

```sh
MEDIAMTX=/absolute/path/to/mediamtx \
HAISHINKIT_LIBRARY="$PWD/build/desktop/HaishinKitFFI.so" \
sh tool/desktop_test/audio_loopback.sh
```

The script starts a private PulseAudio daemon with no hardware discovery,
a temporary Unix socket, an isolated cookie and two null sinks. The test
checks the exact virtual device list before attaching the microphone. It
does not change the desktop sound server or record real audio.

The first virtual microphone is a decoy. Only the second receives the
tone. The script selects it as the private daemon's default. To test
the process override instead, set `HAISHINKIT_TEST_PULSE_SOURCE=true`.
In that mode the daemon defaults to the decoy and the test process
selects the second input with `PULSE_SOURCE`.

The test attaches the microphone at 44.1 kHz and switches the mixer
to 48 kHz before starting. It feeds a synthetic 1 kHz tone at 48 kHz stereo into one sink,
captures its monitor through a remapped microphone, and publishes over
loopback RTMP. A second session plays the AAC track into the other sink.
The test verifies the tone from track 3, switches to an empty track
and back, then checks mute and unmute during publishing. Run the script
again with `HAISHINKIT_TEST_MULTI_AUDIO=true` to verify that a non-primary
track is audible with multitrack mixing enabled.
It does not measure hardware latency or physical speaker output.
