package com.music.plavia.wear.data

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

data class OfflineTrack(
    val id: String,
    val title: String,
    val artist: String,
    val album: String,
    val durationMs: Long,
    val fileName: String,
    val artName: String?,
    val bytes: Long,
)

data class OfflinePlaylist(
    val id: String,
    val title: String,
    val trackIds: List<String>,
)

/**
 * Songs the watch keeps for itself: audio and covers under
 * `filesDir/offline_music/`, and one JSON index written atomically.
 */
class OfflineStore(context: Context) {

    private val root = File(context.filesDir, "offline_music").also { it.mkdirs() }
    private val tracksDir = File(root, "tracks").also { it.mkdirs() }
    private val artDir = File(root, "art").also { it.mkdirs() }
    private val indexFile = File(root, "index.json")
    private val lock = Any()

    fun tracks(): List<OfflineTrack> = synchronized(lock) { read().tracks.values.sortedBy { it.title.lowercase() } }

    fun track(id: String): OfflineTrack? = synchronized(lock) { read().tracks[id] }

    fun playlists(): List<OfflinePlaylist> = synchronized(lock) { read().playlists.values.sortedBy { it.title.lowercase() } }

    fun playlist(id: String): OfflinePlaylist? = synchronized(lock) { read().playlists[id] }

    fun audioFile(track: OfflineTrack): File = File(tracksDir, track.fileName)

    fun artFile(track: OfflineTrack): File? = track.artName?.let { File(artDir, it) }?.takeIf { it.isFile }

    fun bytesUsed(): Long = synchronized(lock) {
        (tracksDir.listFiles()?.sumOf { it.length() } ?: 0L) + (artDir.listFiles()?.sumOf { it.length() } ?: 0L)
    }

    fun hasAny(): Boolean = synchronized(lock) { read().tracks.isNotEmpty() }

    fun tempAudio(id: String, ext: String): File = File(tracksDir, "${safe(id)}.$ext.part")

    fun commitTrack(
        id: String,
        title: String,
        artist: String,
        album: String,
        durationMs: Long,
        ext: String,
        part: File,
        artJpeg: ByteArray?,
        playlistId: String?,
        playlistTitle: String?,
    ) = synchronized(lock) {
        val dest = File(tracksDir, "${safe(id)}.$ext")
        if (dest.exists()) dest.delete()
        if (!part.renameTo(dest)) {
            part.copyTo(dest, overwrite = true)
            part.delete()
        }
        var artName: String? = null
        if (artJpeg != null && artJpeg.isNotEmpty()) {
            artName = "${safe(id)}.jpg"
            File(artDir, artName).writeBytes(artJpeg)
        }
        val state = read()
        state.tracks[id] = OfflineTrack(id, title, artist, album, durationMs, dest.name, artName, dest.length())
        if (!playlistId.isNullOrBlank()) {
            val existing = state.playlists[playlistId]
            val ids = (existing?.trackIds.orEmpty() + id).distinct()
            state.playlists[playlistId] = OfflinePlaylist(playlistId, playlistTitle ?: existing?.title ?: playlistId, ids)
            state.playlistOwned.getOrPut(playlistId) { mutableSetOf() }.add(id)
        } else {
            state.standalone.add(id)
        }
        write(state)
    }

    fun rememberPlaylist(id: String, title: String, trackIds: List<String>) = synchronized(lock) {
        val state = read()
        val kept = trackIds.filter { it in state.tracks }
        if (kept.isEmpty()) return@synchronized
        state.playlists[id] = OfflinePlaylist(id, title, kept)
        state.playlistOwned.getOrPut(id) { mutableSetOf() }.addAll(kept)
        write(state)
    }

    fun deleteTrack(id: String) = synchronized(lock) {
        val state = read()
        val track = state.tracks.remove(id) ?: return@synchronized
        File(tracksDir, track.fileName).delete()
        track.artName?.let { File(artDir, it).delete() }
        state.standalone.remove(id)
        state.playlists.keys.toList().forEach { pid ->
            val playlist = state.playlists[pid] ?: return@forEach
            val ids = playlist.trackIds.filterNot { it == id }
            if (ids.isEmpty()) {
                state.playlists.remove(pid)
                state.playlistOwned.remove(pid)
            } else {
                state.playlists[pid] = playlist.copy(trackIds = ids)
                state.playlistOwned[pid]?.remove(id)
            }
        }
        write(state)
    }

    fun deletePlaylist(id: String) = synchronized(lock) {
        val state = read()
        val owned = state.playlistOwned.remove(id).orEmpty()
        state.playlists.remove(id)
        owned.forEach { trackId ->
            val stillUsed = trackId in state.standalone || state.playlists.values.any { trackId in it.trackIds }
            if (!stillUsed) {
                val track = state.tracks.remove(trackId) ?: return@forEach
                File(tracksDir, track.fileName).delete()
                track.artName?.let { File(artDir, it).delete() }
            }
        }
        write(state)
    }

    private class State(
        val tracks: MutableMap<String, OfflineTrack> = linkedMapOf(),
        val playlists: MutableMap<String, OfflinePlaylist> = linkedMapOf(),
        val standalone: MutableSet<String> = linkedSetOf(),
        val playlistOwned: MutableMap<String, MutableSet<String>> = linkedMapOf(),
    )

    private fun read(): State {
        val state = State()
        if (!indexFile.isFile) return state
        runCatching {
            val json = JSONObject(indexFile.readText())
            val tracks = json.optJSONObject("tracks") ?: JSONObject()
            tracks.keys().forEach { id ->
                val o = tracks.getJSONObject(id)
                state.tracks[id] = OfflineTrack(
                    id = id,
                    title = o.optString("title"),
                    artist = o.optString("artist"),
                    album = o.optString("album"),
                    durationMs = o.optLong("durationMs"),
                    fileName = o.optString("file"),
                    artName = o.optString("art").takeIf { it.isNotBlank() },
                    bytes = o.optLong("bytes"),
                )
            }
            val playlists = json.optJSONObject("playlists") ?: JSONObject()
            playlists.keys().forEach { id ->
                val o = playlists.getJSONObject(id)
                val ids = o.optJSONArray("trackIds") ?: JSONArray()
                state.playlists[id] = OfflinePlaylist(
                    id = id,
                    title = o.optString("title"),
                    trackIds = (0 until ids.length()).map { ids.getString(it) },
                )
            }
            val standalone = json.optJSONArray("standalone") ?: JSONArray()
            for (i in 0 until standalone.length()) state.standalone.add(standalone.getString(i))
            val owned = json.optJSONObject("playlistOwned") ?: JSONObject()
            owned.keys().forEach { pid ->
                val arr = owned.getJSONArray(pid)
                state.playlistOwned[pid] = (0 until arr.length()).mapTo(mutableSetOf()) { arr.getString(it) }
            }
        }
        return state
    }

    private fun write(state: State) {
        val tracks = JSONObject()
        state.tracks.forEach { (id, t) ->
            tracks.put(
                id,
                JSONObject()
                    .put("title", t.title)
                    .put("artist", t.artist)
                    .put("album", t.album)
                    .put("durationMs", t.durationMs)
                    .put("file", t.fileName)
                    .put("art", t.artName.orEmpty())
                    .put("bytes", t.bytes),
            )
        }
        val playlists = JSONObject()
        state.playlists.forEach { (id, p) ->
            playlists.put(id, JSONObject().put("title", p.title).put("trackIds", JSONArray(p.trackIds)))
        }
        val owned = JSONObject()
        state.playlistOwned.forEach { (id, set) -> owned.put(id, JSONArray(set.toList())) }
        val json = JSONObject()
            .put("tracks", tracks)
            .put("playlists", playlists)
            .put("standalone", JSONArray(state.standalone.toList()))
            .put("playlistOwned", owned)
        val tmp = File(root, "index.json.tmp")
        tmp.writeText(json.toString())
        if (indexFile.exists()) indexFile.delete()
        tmp.renameTo(indexFile)
    }

    private fun safe(id: String): String = id.replace(Regex("[^A-Za-z0-9._-]"), "_").ifBlank { "track" }
}
