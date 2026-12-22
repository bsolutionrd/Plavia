package com.music.plavia.wear.data

import android.content.Context
import com.google.android.gms.tasks.Tasks
import com.google.android.gms.wearable.Wearable
import com.music.plavia.wear.playback.PhoneStreamDataSource
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.util.concurrent.TimeUnit
import com.music.plavia.wear.WearProtocol as P

data class CatalogPlaylist(
    val id: String,
    val title: String,
    val count: Int,
)

data class CatalogTrack(
    val id: String,
    val title: String,
    val artist: String,
    val album: String,
    val durationMs: Long,
)

data class CatalogSummaries(
    val playlists: List<CatalogPlaylist>,
    val liked: CatalogPlaylist,
    val downloads: CatalogPlaylist,
)

/** Catalog and download channels to the phone. Blocking: call from IO. */
object PhoneCatalog {

    fun summaries(context: Context): CatalogSummaries {
        val json = JSONObject(ask(context, P.CATALOG_SUMMARIES))
        val playlists = json.optJSONArray("playlists")
        val list = buildList {
            if (playlists != null) {
                for (i in 0 until playlists.length()) {
                    add(playlist(playlists.getJSONObject(i)))
                }
            }
        }
        return CatalogSummaries(
            playlists = list,
            liked = playlist(json.optJSONObject("liked") ?: JSONObject().put("id", P.COLLECTION_LIKED).put("title", "Liked")),
            downloads = playlist(json.optJSONObject("downloads") ?: JSONObject().put("id", P.COLLECTION_DOWNLOADS).put("title", "On your phone")),
        )
    }

    fun tracks(context: Context, collectionId: String): Pair<String, List<CatalogTrack>> {
        val json = JSONObject(ask(context, "${P.CATALOG_TRACKS}\n$collectionId"))
        val arr = json.optJSONArray("tracks")
        val tracks = buildList {
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    val o = arr.getJSONObject(i)
                    add(
                        CatalogTrack(
                            id = o.optString("id"),
                            title = o.optString("title"),
                            artist = o.optString("artist"),
                            album = o.optString("album"),
                            durationMs = o.optLong("durationMs"),
                        ),
                    )
                }
            }
        }
        return json.optString("title") to tracks
    }

    /**
     * Pulls one track onto [part]. Returns metadata + art, or throws with the
     * phone's reason.
     */
    fun download(
        context: Context,
        track: CatalogTrack,
        part: File,
        onProgress: (received: Long, total: Long) -> Unit,
        cancelled: () -> Boolean,
    ): DownloadedFile {
        val node = PhoneStreamDataSource.phoneNode(context) ?: error("phone not connected")
        val channels = Wearable.getChannelClient(context)
        val channel = Tasks.await(channels.openChannel(node, P.PATH_DOWNLOAD), 20, TimeUnit.SECONDS)
        try {
            DataOutputStream(Tasks.await(channels.getOutputStream(channel), 20, TimeUnit.SECONDS)).apply {
                writeUTF(track.id)
                writeUTF(track.title)
                writeUTF(track.artist)
                writeUTF(track.album)
                writeLong(track.durationMs)
                flush()
            }
            val input = DataInputStream(
                BufferedInputStream(Tasks.await(channels.getInputStream(channel), 30, TimeUnit.SECONDS), 64 * 1024),
            )
            val status = input.readUnsignedByte()
            if (status != P.STREAM_OK) {
                error(runCatching { input.readUTF() }.getOrDefault("could not download this track"))
            }
            val meta = JSONObject(input.readUTF())
            val artLen = input.readInt()
            val art = if (artLen > 0) ByteArray(artLen).also { readFully(input, it) } else null
            val total = input.readLong()
            part.parentFile?.mkdirs()
            part.outputStream().use { out ->
                val buffer = ByteArray(32 * 1024)
                var received = 0L
                while (true) {
                    if (cancelled()) error("cancelled")
                    val read = input.read(buffer)
                    if (read < 0) break
                    if (read > 0) {
                        out.write(buffer, 0, read)
                        received += read
                        onProgress(received, total)
                    }
                }
                if (received == 0L) error("empty audio")
            }
            return DownloadedFile(
                title = meta.optString("title", track.title),
                artist = meta.optString("artist", track.artist),
                album = meta.optString("album", track.album),
                durationMs = meta.optLong("durationMs", track.durationMs),
                ext = meta.optString("ext", "bin").ifBlank { "bin" },
                art = art,
            )
        } finally {
            runCatching { Tasks.await(channels.close(channel), 5, TimeUnit.SECONDS) }
        }
    }

    private fun ask(context: Context, request: String): String {
        val node = PhoneStreamDataSource.phoneNode(context) ?: error("phone not connected")
        val channels = Wearable.getChannelClient(context)
        val channel = Tasks.await(channels.openChannel(node, P.PATH_CATALOG), 20, TimeUnit.SECONDS)
        try {
            DataOutputStream(Tasks.await(channels.getOutputStream(channel), 20, TimeUnit.SECONDS)).apply {
                writeUTF(request)
                flush()
            }
            val input = DataInputStream(Tasks.await(channels.getInputStream(channel), 45, TimeUnit.SECONDS))
            val status = input.readUnsignedByte()
            if (status != P.STREAM_OK) error("catalog failed")
            val size = input.readInt()
            if (size < 0 || size > 8_000_000) error("catalog failed")
            val bytes = ByteArray(size)
            var filled = 0
            while (filled < size) {
                val read = input.read(bytes, filled, size - filled)
                if (read < 0) error("catalog truncated")
                filled += read
            }
            return String(bytes, Charsets.UTF_8)
        } finally {
            runCatching { Tasks.await(channels.close(channel), 5, TimeUnit.SECONDS) }
        }
    }

    private fun playlist(o: JSONObject) = CatalogPlaylist(
        id = o.optString("id"),
        title = o.optString("title"),
        count = o.optInt("count", -1),
    )

    private fun readFully(input: DataInputStream, dest: ByteArray) {
        var filled = 0
        while (filled < dest.size) {
            val read = input.read(dest, filled, dest.size - filled)
            if (read < 0) error("cover truncated")
            filled += read
        }
    }

    data class DownloadedFile(
        val title: String,
        val artist: String,
        val album: String,
        val durationMs: Long,
        val ext: String,
        val art: ByteArray?,
    )
}
