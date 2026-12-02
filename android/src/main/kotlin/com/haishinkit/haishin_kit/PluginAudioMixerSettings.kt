package com.haishinkit.haishin_kit

import com.haishinkit.media.AudioMixerSettings
import kotlinx.serialization.Serializable

/** Converts Dart's automatic audio format values to the native mixer's fixed format. */
@Serializable
internal data class PluginAudioMixerSettings(
    val channels: Int = 0,
    val isMuted: Boolean = false,
    val sampleRate: Double = 0.0,
) {
    fun toNative(current: AudioMixerSettings): AudioMixerSettings {
        require(sampleRate.isFinite() && sampleRate >= 0 && sampleRate <= Int.MAX_VALUE && sampleRate % 1.0 == 0.0) {
            "sampleRate must be zero (automatic) or a supported integer rate in Hz"
        }
        return current.copy(
            isMuted = isMuted,
            channels = if (channels == 0) current.channels else channels,
            sampleRate = if (sampleRate == 0.0) current.sampleRate else sampleRate.toInt(),
        )
    }
}
