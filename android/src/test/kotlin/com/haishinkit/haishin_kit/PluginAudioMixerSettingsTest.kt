package com.haishinkit.haishin_kit

import com.haishinkit.media.AudioMixerSettings
import kotlinx.serialization.json.Json
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

internal class PluginAudioMixerSettingsTest {
    private val json = Json { ignoreUnknownKeys = true }

    @Test
    fun dartDefaultsRetainNativeFormat() {
        val settings = json.decodeFromString<PluginAudioMixerSettings>(
            """{"channels":0,"isMuted":false,"mainTrack":0,"maximumNumberOfChannels":2,"sampleRate":0.0}"""
        )
        val current = AudioMixerSettings(sampleRate = 44100, channels = 1)
        assertEquals(current, settings.toNative(current))
    }

    @Test
    fun explicitDartFormatAndMuteAreApplied() {
        val settings = json.decodeFromString<PluginAudioMixerSettings>(
            """{"channels":1,"sampleRate":44100.0,"isMuted":true}"""
        ).toNative(AudioMixerSettings())
        assertEquals(44100, settings.sampleRate)
        assertEquals(1, settings.channels)
        assertTrue(settings.isMuted)
    }

    @Test
    fun muteOnlyUpdateRetainsConfiguredFormat() {
        val current = AudioMixerSettings(sampleRate = 96000, channels = 1)
        val settings = PluginAudioMixerSettings(isMuted = true).toNative(current)
        assertEquals(current.copy(isMuted = true), settings)
    }

    @Test
    fun invalidFormatsAreRejectedInsteadOfTruncated() {
        for (rate in listOf(-1.0, 44100.5, 12345.0, Double.NaN, Double.POSITIVE_INFINITY, 3e9)) {
            assertFailsWith<IllegalArgumentException> {
                PluginAudioMixerSettings(sampleRate = rate).toNative(AudioMixerSettings())
            }
        }
        assertFailsWith<IllegalArgumentException> {
            PluginAudioMixerSettings(channels = 3).toNative(AudioMixerSettings())
        }
    }
}
