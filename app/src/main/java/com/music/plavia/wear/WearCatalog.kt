package com.music.plavia.wear

import android.content.Context
import android.net.Uri
import android.util.Log
import androidx.media3.common.C
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import com.music.plavia.data.OfflinePlaylists
import com.music.plavia.data.YtMusicRepository
import com.music.plavia.data.model.Song
import com.music.plavia.data.spotify.LocalPlaylistStore
import com.music.plavia.download.Downloads
import com.music.plavia.playback.AudioCache
import com.music.plavia.playback.toMediaItem
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.InputStream
import java.util.concurrent.ConcurrentHashMap
import com.music.plavia.wear.WearProtocol as P

/**
 * The phone's library, as the watch asks for it, and one track's bytes for
 * the watch to keep.
 *
 * Catalog answers are JSON over [P.PATH_CATALOG]. A download prefers a
 * progressive file already on the phone; otherwise it reads through the same
 * resolver and cache the watch speaker uses, refusing a manifest the watch
 * cannot play from a local file.
 */
internal object WearCatalog {

    private const val TAG = "BitChordWear"

    /** Last catalog tracks, so a download can recover a cover and a URI. */
    private val known = ConcurrentHashMap<String, Song>()

    suspend fun answer(context: Context, request: String): String {
        val lines = request.split('\n', limit = 2)
        return when (lines[0].trim()) {
            P.CATALOG_SUMMARIES -> summaries(context).toString()
            P.CATALOG_TRACKS -> tracks(context, lines.getOrNull(1).orEmpty().trim()).toString()
            else -> JSONObject().put("error", "unknown request").toString()
        }
    }

    private suspend fun summaries(context: Context): JSONObject {
        val playlists = JSONArray()
        LocalPlaylistStore.playlists.value.forEach { playlist ->
            playlists.put(playlistJson(playlist.browseId, playlist.title, playlist.songs.size, playlist.songs.firstOrNull()?.thumbnailUrl))
        }
        OfflinePlaylists.playlists.value.filterNot { it.isLiked }.forEach { playlist ->
            playlists.put(playlistJson(playlist.browseId, playlist.title, playlist.songs.size, playlist.songs.firstOrNull()?.thumbnailUrl))
        }
        YtMusicRepository.libraryPlaylists().getOrNull().orEmpty()
            .filter { item ->
                val id = item.browseId
                !id.isNullOrBlank() && id != YtMusicRepository.LIKED_MUSIC && id != "VLLM"
            }
            .forEach { item ->
                playlists.put(playlistJson(item.browseId.orEmpty(), item.title, countFromSubtitle(item.subtitle), item.thumbnailUrl))
            }

        val likedCount = runCatching { likedSongs().size }.getOrDefault(
            OfflinePlaylists.playlists.value.firstOrNull { it.isLiked }?.songs?.size ?: 0,
        )
        val downloadCount = Downloads.getDownloadedSongs(context).size
        return JSONObject()
            .put("playlists", playlists)
            .put("liked", playlistJson(P.COLLECTION_LIKED, "Liked", likedCount, null))
            .put("downloads", playlistJson(P.COLLECTION_DOWNLOADS, "On your phone", downloadCount, null))
    }

    private suspend fun tracks(context: Context, collectionId: String): JSONObject {
        val songs = songsOf(context, collectionId)
        songs.forEach { known[it.videoId] = it }
        val title = when (collectionId) {
            P.COLLECTION_LIKED -> "Liked"
            P.COLLECTION_DOWNLOADS -> "On your phone"
            else -> collectionTitle(collectionId)
        }
        val tracks = JSONArray()
        songs.forEach { song ->
            tracks.put(
                JSONObject()
                    .put("id", song.videoId)
                    .put("title", song.title)
                    .put("artist", song.artist)
                    .put("album", song.albumName.orEmpty())
                    .put("durationMs", durationMs(song.durationText)),
            )
        }
        return JSONObject().put("id", collectionId).put("title", title).put("tracks", tracks)
    }

    suspend fun songFor(context: Context, trackId: String, title: String, artist: String, album: String): Song {
        known[trackId]?.let { return it }
        Downloads.getDownloadedSongs(context).firstOrNull { it.videoId == trackId }?.let {
            known[trackId] = it
            return it
        }
        LocalPlaylistStore.playlists.value.forEach { playlist ->
            playlist.songs.firstOrNull { it.videoId == trackId }?.let {
                known[trackId] = it
                return it
            }
        }
        OfflinePlaylists.playlists.value.forEach { playlist ->
            playlist.songs.firstOrNull { it.videoId == trackId }?.let {
                known[trackId] = it
                return it
            }
        }
        return Song(videoId = trackId, title = title.ifBlank { trackId }, artist = artist, thumbnailUrl = null, albumName = album.ifBlank { null })
    }

    /**
     * Bytes the watch can keep. [factory] is the playback service's chain;
     * local files skip it. Returns a progressive stream, or a reason the
     * watch should record against this one track.
     */
    suspend fun openAudio(
        context: Context,
        song: Song,
        factory: DataSource.Factory?,
    ): AudioOpen {
        val local = song.localUri ?: Downloads.verifiedSavedUri(song.videoId)
        if (local != null) {
            val opened = openLocal(context, local)
            if (opened != null) return opened
        }
        val factory = factory ?: return AudioOpen.Failed("phone player is not ready")
        val item = song.toMediaItem()
        val raw = item.localConfiguration?.uri ?: return AudioOpen.Failed("could not resolve this track")
        val uri = raw.buildUpon().let { builder ->
            if (raw.scheme == "bitchord" && raw.authority == "source") {
                builder.appendQueryParameter(AudioCache.WATCH_READ_PARAM, "1")
            }
            builder.build()
        }
        if (uri.scheme == "file" || uri.scheme == "content") {
            openLocal(context, uri.toString())?.let { return it }
        }
        val source = factory.createDataSource()
        return try {
            val length = source.open(DataSpec.Builder().setUri(uri).setPosition(0).build())
            val peek = ByteArray(64)
            var filled = 0
            while (filled < peek.size) {
                val read = source.read(peek, filled, peek.size - filled)
                if (read == C.RESULT_END_OF_INPUT) break
                if (read > 0) filled += read
            }
            if (looksLikeManifest(peek, filled)) {
                source.close()
                AudioOpen.Failed("this track is only available as DASH or HLS")
            } else {
                AudioOpen.Stream(source, length, peek.copyOf(filled), filled, extensionOf(uri, peek, filled))
            }
        } catch (e: Exception) {
            runCatching { source.close() }
            Log.w(TAG, "download resolve ${song.videoId}: ${e.message}")
            AudioOpen.Failed(e.message ?: "could not read this track")
        }
    }

    private fun openLocal(context: Context, uriString: String): AudioOpen? {
        val uri = Uri.parse(uriString)
        val name = uri.lastPathSegment.orEmpty()
        if (name.endsWith(".m3u8", ignoreCase = true) || name.endsWith(".mpd", ignoreCase = true)) {
            return AudioOpen.Failed("this download is a DASH or HLS package")
        }
        val stream = runCatching {
            when (uri.scheme) {
                "file" -> File(uri.path ?: return null).inputStream()
                "content" -> context.contentResolver.openInputStream(uri)
                else -> null
            }
        }.getOrNull() ?: return null
        val length = when (uri.scheme) {
            "file" -> File(uri.path ?: "").length()
            else -> -1L
        }
        val peek = ByteArray(64)
        val filled = stream.read(peek).coerceAtLeast(0)
        if (looksLikeManifest(peek, filled)) {
            stream.close()
            return AudioOpen.Failed("this download is a DASH or HLS package")
        }
        return AudioOpen.Local(stream, length, peek.copyOf(filled), filled, extensionOf(uri, peek, filled))
    }

    private suspend fun songsOf(context: Context, collectionId: String): List<Song> = when {
        collectionId == P.COLLECTION_LIKED -> likedSongs()
        collectionId == P.COLLECTION_DOWNLOADS -> Downloads.getDownloadedSongs(context)
        collectionId.startsWith(OfflinePlaylists.PREFIX) ->
            OfflinePlaylists.playlists.value.firstOrNull { it.browseId == collectionId }?.songs.orEmpty()
        collectionId.startsWith("local:playlist:") ->
            LocalPlaylistStore.getPlaylist(collectionId)?.songs.orEmpty()
        collectionId.isBlank() -> emptyList()
        else -> YtMusicRepository.allSongs(collectionId).getOrDefault(emptyList())
    }

    private suspend fun likedSongs(): List<Song> {
        val remote = YtMusicRepository.allSongs(YtMusicRepository.LIKED_MUSIC).getOrNull()
        if (!remote.isNullOrEmpty()) return remote
        return OfflinePlaylists.playlists.value.firstOrNull { it.isLiked }?.songs.orEmpty()
    }

    private fun collectionTitle(id: String): String {
        LocalPlaylistStore.getPlaylist(id)?.let { return it.title }
        OfflinePlaylists.playlists.value.firstOrNull { it.browseId == id }?.let { return it.title }
        return id
    }

    private fun playlistJson(id: String, title: String, count: Int, thumb: String?) = JSONObject()
        .put("id", id)
        .put("title", title)
        .put("count", count)
        .put("thumb", thumb.orEmpty())

    private fun countFromSubtitle(subtitle: String): Int {
        val digits = Regex("""(\d+)""").find(subtitle)?.groupValues?.getOrNull(1)
        return digits?.toIntOrNull() ?: -1
    }

    fun durationMs(text: String?): Long {
        if (text.isNullOrBlank()) return 0L
        val parts = text.split(':').mapNotNull { it.toIntOrNull() }
        val seconds = when (parts.size) {
            3 -> parts[0] * 3600 + parts[1] * 60 + parts[2]
            2 -> parts[0] * 60 + parts[1]
            1 -> parts[0]
            else -> return 0L
        }
        return seconds * 1000L
    }

    private fun looksLikeManifest(peek: ByteArray, filled: Int): Boolean {
        if (filled <= 0) return false
        val head = peek.decodeToString(0, filled).trimStart()
        return head.startsWith("#EXTM3U") || head.startsWith("<?xml") || head.contains("<MPD")
    }

    private fun extensionOf(uri: Uri, peek: ByteArray, filled: Int): String {
        val name = uri.lastPathSegment.orEmpty().substringAfterLast('.', "")
        if (name.length in 2..4 && name.all { it.isLetterOrDigit() }) return name.lowercase()
        if (filled >= 4 && peek[0] == 'f'.code.toByte() && peek[1] == 'L'.code.toByte()) return "flac"
        if (filled >= 3 && peek[0] == 'I'.code.toByte() && peek[1] == 'D'.code.toByte() && peek[2] == '3'.code.toByte()) return "mp3"
        if (filled >= 8 && peek.copyOfRange(4, 8).decodeToString() == "ftyp") return "m4a"
        if (filled >= 4 && peek[0] == 0x1A.toByte() && peek[1] == 0x45.toByte()) return "webm"
        return "bin"
    }

    sealed interface AudioOpen {
        val prefix: ByteArray
        val prefixSize: Int
        val length: Long
        val extension: String

        fun close()

        class Failed(val reason: String) : AudioOpen {
            override val prefix = ByteArray(0)
            override val prefixSize = 0
            override val length = -1L
            override val extension = "bin"
            override fun close() = Unit
        }

        class Stream(
            private val source: DataSource,
            override val length: Long,
            override val prefix: ByteArray,
            override val prefixSize: Int,
            override val extension: String,
        ) : AudioOpen {
            fun read(buffer: ByteArray): Int = source.read(buffer, 0, buffer.size)
            override fun close() {
                runCatching { source.close() }
            }
        }

        class Local(
            private val input: InputStream,
            override val length: Long,
            override val prefix: ByteArray,
            override val prefixSize: Int,
            override val extension: String,
        ) : AudioOpen {
            fun read(buffer: ByteArray): Int = input.read(buffer)
            override fun close() {
                runCatching { input.close() }
            }
        }
    }
}
