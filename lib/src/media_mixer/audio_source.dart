/// Selects the default audio input for capture.
class AudioSource {
  /// Requests a microphone capture rate on Android, in Hz.
  /// On Windows and Linux, omit this to follow the mixer output rate.
  /// An explicit value must match the mixer rate at attachment time.
  final int? sampleRate;

  AudioSource({this.sampleRate});

  Map<String, dynamic> toMap() {
    return {if (sampleRate != null) 'sampleRate': sampleRate};
  }
}
