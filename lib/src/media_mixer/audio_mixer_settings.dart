import 'package:flutter/foundation.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'audio_mixer_settings.freezed.dart';

part 'audio_mixer_settings.g.dart';

/// Settings for mixing captured audio.
///
/// On Android, zero [channels] or [sampleRate] retains the native mixer's current
/// output format (initially stereo at 48,000 Hz). An explicit format must be set
/// before capture starts or a streaming output is registered. Supported channel
/// counts are 1 and 2; supported rates in Hz are 8000, 12000, 16000, 22050, 24000,
/// 32000, 44100, 48000, and 96000. Muting can be changed while capture is running.
@freezed
abstract class AudioMixerSettings with _$AudioMixerSettings {
  const factory AudioMixerSettings(
      {@Default(0) int channels,
      @Default(false) bool isMuted,
      @Default(0) int mainTrack,
      @Default(2) int maximumNumberOfChannels,
      @Default(0.0) double sampleRate}) = _AudioMixerSettings;

  factory AudioMixerSettings.fromJson(Map<String, dynamic> json) =>
      _$AudioMixerSettingsFromJson(json);
}
