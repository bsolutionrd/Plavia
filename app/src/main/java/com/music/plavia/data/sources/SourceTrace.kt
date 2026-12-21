package com.music.plavia.data.sources

import android.util.Log
import com.music.plavia.BuildConfig
import com.music.plavia.data.model.Song
import com.music.plavia.data.settings.AppSettings
import com.music.plavia.data.settings.permits
import com.music.plavia.data.sources.addon.AddonAuth
import com.music.plavia.data.sources.addon.AddonException
import com.music.plavia.data.sources.addon.AddonNotFound
import com.music.plavia.data.sources.addon.AddonUnavailable
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.util.concurrent.TimeUnit

/**
 * What each source did for one song. Debug builds only, and it never decides
 * a match: the resolver keeps the same answers with these lines removed.
 *
 * Base URLs are logged without userinfo, query or fragment, so a token in an
 * addon address never reaches logcat.
 */
internal object SourceTrace {
    private const val TAG = "PlaviaSources"

    fun roster(title: String, asked: List<MusicSource>) {
        if (!BuildConfig.DEBUG) return
        // A missing process (a unit test) must not change who wins the match.
        runCatching { rosterUnsafe(title, asked) }
    }

    private fun rosterUnsafe(title: String, asked: List<MusicSource>) {
        Log.d(TAG, "—— $title ——")
        val askedIds = asked.map { it.configId }.toSet()
        val ceiling = AppSettings.effectiveAudioQuality
        val unverified = AddonAuth.standingRefusal() != null
        for (config in SourceRegistry.configs.value.sortedBy { it.kind.rank }) {
            val why = when {
                config.id in askedIds -> null
                !config.enabled -> "desactivada"
                config.awaitsLosslessOutput -> "sin salida lossless"
                unverified && config.kind == SourceKind.ADDON && config.bitchordAuth == true ->
                    "verificación rechazada"
                !ceiling.permits(config.kind) -> "techo de calidad $ceiling"
                else -> "fuera de esta pasada"
            }
            val where = publicBase(config.baseUrl)
            if (why == null) {
                Log.d(TAG, "en la pasada ${config.displayName} $where")
            } else {
                Log.d(TAG, "saltada ${config.displayName} $where: $why")
            }
        }
    }

    fun searched(
        source: MusicSource,
        query: String,
        target: TrackMatcher.Target,
        candidates: List<Song>,
        startedNanos: Long,
    ) {
        if (!BuildConfig.DEBUG) return
        runCatching { searchedUnsafe(source, query, target, candidates, startedNanos) }
    }

    private fun searchedUnsafe(
        source: MusicSource,
        query: String,
        target: TrackMatcher.Target,
        candidates: List<Song>,
        startedNanos: Long,
    ) {
        val ms = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startedNanos)
        val where = publicBase(SourceRegistry.config(source.configId)?.baseUrl.orEmpty())
        Log.d(
            TAG,
            "consultada ${source.displayName} $where query=\"$query\" ${ms}ms resultados=${candidates.size}",
        )
        candidates
            .map { it to TrackMatcher.score(it, target) }
            .sortedByDescending { it.second ?: Int.MIN_VALUE }
            .take(3)
            .forEach { (song, points) ->
                val why = if (points != null) "aceptado $points" else TrackMatcher.rejection(song, target)
                Log.d(
                    TAG,
                    "  \"${song.title}\" / ${song.artist} ${song.durationText ?: "?"} → $why",
                )
            }
    }

    fun failed(source: MusicSource, error: Exception, startedNanos: Long) {
        if (!BuildConfig.DEBUG) return
        runCatching { failedUnsafe(source, error, startedNanos) }
    }

    private fun failedUnsafe(source: MusicSource, error: Exception, startedNanos: Long) {
        val ms = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startedNanos)
        val where = publicBase(SourceRegistry.config(source.configId)?.baseUrl.orEmpty())
        Log.d(TAG, "falló ${source.displayName} $where ${ms}ms: ${causeOf(error)}")
    }

    fun won(title: String, winner: String?, asked: List<String>) {
        if (!BuildConfig.DEBUG) return
        Log.d(TAG, "ganó ${winner ?: "ninguna (YouTube si sigue en la cola)"} para \"$title\" entre ${asked.joinToString()}")
    }

    private fun causeOf(error: Exception): String = when (error) {
        is AddonNotFound -> "no está en el catálogo"
        is SocketTimeoutException -> "timeout"
        is UnknownHostException, is ConnectException -> "sin red"
        is AddonUnavailable -> "no disponible: ${redact(error.message)}"
        is AddonException -> "error HTTP: ${redact(error.message)}"
        else -> "${error.javaClass.simpleName}: ${redact(error.message)}"
    }

    private fun redact(message: String?): String =
        message.orEmpty().replace(Regex("https?://\\S+"), "[url]").take(180)

    /** Scheme, host, port and path. No user, password, query or fragment. */
    private fun publicBase(raw: String): String {
        if (raw.isBlank()) return "(sin url)"
        val parsed = raw.trim().toHttpUrlOrNull() ?: return "(url no http)"
        val port = if (parsed.port == parsed.scheme.let { if (it == "https") 443 else 80 }) "" else ":${parsed.port}"
        // A long path segment is the sealed addon config. The host is enough.
        val path = parsed.encodedPath.split("/").joinToString("/") { segment ->
            if (segment.length > 24) "…" else segment
        }
        return "${parsed.scheme}://${parsed.host}$port$path"
    }
}
