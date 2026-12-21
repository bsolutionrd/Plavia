package com.music.plavia.data

import com.music.plavia.data.sources.StreamFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

class PlayingQualityTest {

    private val words = QualityWords(
        lossless = "Lossless",
        hiRes = "Hi-Res",
        mono = "Mono",
        stereo = "Stereo",
        surround51 = "5.1",
        multichannel = "Multichannel",
    )

    private fun PlayingQuality.shown(): String = line(
        words,
        bitLabel = bitDepth?.takeIf { it > 0 }?.let { "$it bit" },
        channelLabel = channels?.takeIf { it > 0 }?.let { words.channels(it) },
    )

    @Test
    fun flacCdUsesTheAddonFigures() {
        val line = snapshot(
            mime = "audio/flac",
            claimed = StreamFormat(codec = "flac", sampleRateHz = 44_100, bitDepth = 16, kbps = 900),
        ).playingQuality()!!.shown()
        assertEquals("FLAC · 44.1 kHz · 16 bit · Lossless", line)
        assertFalse(line.contains("900"))
    }

    @Test
    fun hiResDropsATrailingZeroAndUsesHiRes() {
        val quality = snapshot(
            mime = "audio/flac",
            claimed = StreamFormat(codec = "flac", sampleRateHz = 96_000, bitDepth = 24),
        ).playingQuality()!!
        assertEquals(QualityTier.HI_RES, quality.tier)
        assertEquals("FLAC · 96 kHz · 24 bit · Hi-Res", quality.shown())
    }

    @Test
    fun twentyFourBitAtCdRateIsHiRes() {
        val quality = snapshot(
            mime = "audio/flac",
            claimed = StreamFormat(codec = "flac", sampleRateHz = 44_100, bitDepth = 24),
        ).playingQuality()!!
        assertEquals(QualityTier.HI_RES, quality.tier)
    }

    @Test
    fun streamInfoFillsWhatTheAddonLeftOut() {
        val line = snapshot(
            mime = "audio/flac",
            rate = 44_100,
            depth = 16,
            claimed = StreamFormat(codec = "flac"),
        ).playingQuality()!!.shown()
        assertEquals("FLAC · 44.1 kHz · 16 bit · Lossless", line)
    }

    @Test
    fun opusUsesTheDecoderAndOneDecimal() {
        val line = snapshot(
            mime = "audio/opus",
            rate = 48_000,
            bitrate = 147,
            channels = 2,
            claimed = StreamFormat(codec = "flac", sampleRateHz = 96_000, bitDepth = 24),
        ).playingQuality()!!.shown()
        assertEquals("Opus · 48.0 kHz · 147 kbps · Stereo", line)
    }

    @Test
    fun aMissingFigureIsLeftOut() {
        val line = snapshot(
            mime = "audio/opus",
            rate = 48_000,
            channels = 1,
        ).playingQuality()!!.shown()
        assertEquals("Opus · 48.0 kHz · Mono", line)
        assertFalse(line.contains("kbps"))
        assertFalse(line.contains("null"))
        assertFalse(Regex("""(^| · )0(\.0)? kHz""").containsMatchIn(line))
    }

    @Test
    fun zeroRateIsNotPrinted() {
        val quality = snapshot(mime = "audio/aac", rate = 0, bitrate = 256, channels = 6).playingQuality()!!
        assertNull(quality.rateLabel())
        assertEquals("AAC · 256 kbps · 5.1", quality.shown())
    }

    @Test
    fun moreThanSixChannelsIsMultichannel() {
        val line = snapshot(mime = "audio/opus", channels = 8, bitrate = 320).playingQuality()!!.shown()
        assertEquals("Opus · 320 kbps · Multichannel", line)
    }

    @Test
    fun nothingMeasuredProducesNoLine() {
        assertNull(NerdStats.Snapshot(mimeType = null, bitrateKbps = null, sampleRateHz = null, channels = null).playingQuality())
    }

    private fun snapshot(
        mime: String,
        rate: Int? = null,
        depth: Int? = null,
        bitrate: Int? = null,
        channels: Int? = null,
        claimed: StreamFormat? = null,
        source: String? = null,
    ) = NerdStats.Snapshot(
        mimeType = mime,
        bitrateKbps = bitrate,
        sampleRateHz = rate,
        channels = channels,
        bitDepth = depth,
        claimed = claimed,
        sourceName = source,
    )
}
