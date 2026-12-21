package com.music.plavia.data

import java.util.Locale

/**
 * The quality line under the seek bar, built only from numbers that were
 * actually reported.
 *
 * A FLAC addon is trusted first — its `/stream` answer is [NerdStats.Snapshot.claimed] —
 * and a missing rate or depth falls through to what the decoder measured,
 * which already includes the FLAC STREAMINFO block. Anything else uses the
 * decoder's `Format` alone: a claim that outlived the stream it described
 * (a FLAC that failed over onto Opus) must not keep naming the file that
 * stopped playing.
 *
 * A missing figure is left out. Zero, blank and unknown are missing, so the
 * line never reads "0 kHz" or "null".
 */
data class PlayingQuality(
    val codec: String?,
    val sampleRateHz: Int?,
    val bitDepth: Int?,
    val bitrateKbps: Int?,
    val channels: Int?,
    val tier: QualityTier,
    val sourceName: String?,
) {
    /** "44.1 kHz", "96 kHz", "48.0 kHz". Null when the rate is unknown or would print as zero. */
    fun rateLabel(): String? {
        val hz = sampleRateHz ?: return null
        if (hz <= 0) return null
        NerdStats.megahertzLabel(hz)?.let { return it }
        val khz = hz / 1000.0
        if (khz < 0.05) return null
        val number = if (tier == QualityTier.LOSSY) {
            "%.1f".format(Locale.ROOT, khz)
        } else {
            "%.1f".format(Locale.ROOT, khz).removeSuffix(".0")
        }
        if (number == "0" || number == "0.0") return null
        return "$number kHz"
    }

    fun line(words: QualityWords, bitLabel: String? = null, channelLabel: String? = null): String {
        val parts = buildList {
            codec?.takeIf { it.isNotBlank() }?.let(::add)
            rateLabel()?.let(::add)
            if (tier == QualityTier.LOSSY) {
                bitrateKbps?.takeIf { it > 0 }?.let { add("$it kbps") }
                channelLabel?.takeIf { it.isNotBlank() }?.let(::add)
            } else {
                bitLabel?.takeIf { it.isNotBlank() }?.let(::add)
                add(if (tier == QualityTier.HI_RES) words.hiRes else words.lossless)
            }
        }
        return parts.joinToString(" · ")
    }
}

enum class QualityTier { LOSSLESS, HI_RES, LOSSY }

/** The words of the line that change with the language. The numbers do not. */
class QualityWords(
    val lossless: String,
    val hiRes: String,
    val mono: String,
    val stereo: String,
    val surround51: String,
    val multichannel: String,
) {
    fun channels(count: Int): String = when (count) {
        1 -> mono
        2 -> stereo
        6 -> surround51
        else -> multichannel
    }
}

fun NerdStats.Snapshot.playingQuality(): PlayingQuality? {
    val mime = mimeType?.takeIf { it.isNotBlank() } ?: return null
    val lossless = NerdStats.isLosslessMime(mime)
    val claim = claimed?.takeIf { lossless && it.isLossless == true }
    val codec = claim?.codec?.let(::codecName) ?: NerdStats.codecLabel(mime) ?: container
    val rate = claim?.sampleRateHz.positive() ?: sampleRateHz.positive()
    val depth = if (lossless) claim?.bitDepth.positive() ?: bitDepth.positive() else null
    val bitrate = if (lossless) {
        claim?.takeUnless { it.kbpsInferred }?.kbps.positive()
    } else {
        bitrateKbps.positive()
    }
    val count = channels.positive()
    if (!lossless && codec == null && rate == null && bitrate == null && count == null) return null
    val tier = when {
        !lossless -> QualityTier.LOSSY
        (rate != null && rate > 48_000) || (depth != null && depth >= 24) -> QualityTier.HI_RES
        else -> QualityTier.LOSSLESS
    }
    return PlayingQuality(
        codec = codec,
        sampleRateHz = rate,
        bitDepth = depth,
        bitrateKbps = bitrate,
        channels = count,
        tier = tier,
        sourceName = sourceName?.takeIf { it.isNotBlank() && !it.equals("Unknown", ignoreCase = true) },
    )
}

/** A codec's usual name, from a mime type or from the short name an addon sent. */
internal fun codecName(raw: String): String? {
    val key = raw.substringAfterLast('/').substringBefore(';').trim().lowercase(Locale.ROOT)
    if (key.isEmpty()) return null
    return when (key) {
        "flac" -> "FLAC"
        "alac" -> "ALAC"
        "opus" -> "Opus"
        "aac", "mp4a", "mp4a-latm" -> "AAC"
        "mp3", "mpeg" -> "MP3"
        "vorbis" -> "Vorbis"
        "wav", "raw", "pcm" -> "PCM"
        "eac3-joc", "ec3-joc" -> "E-AC-3 JOC"
        "eac3", "ec-3", "ec3" -> "E-AC-3"
        else -> key.takeIf { it.all { ch -> ch.isLetterOrDigit() || ch == '-' || ch == '.' } }?.uppercase(Locale.ROOT)
    }
}

private fun Int?.positive(): Int? = this?.takeIf { it > 0 }
