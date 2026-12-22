package com.music.plavia.wear.data

import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

data class DownloadProgress(
    val running: Boolean = false,
    val done: Int = 0,
    val total: Int = 0,
    val fraction: Float = 0f,
    val title: String = "",
    val error: String? = null,
    val failed: List<String> = emptyList(),
)

/**
 * Watch-side queue: one track at a time from the phone, progress as `3/12`
 * and a fraction, cancel and retry.
 */
class OfflineDownloads(context: Context, val store: OfflineStore) {

    private val app = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val _progress = MutableStateFlow(DownloadProgress())
    val progress: StateFlow<DownloadProgress> = _progress.asStateFlow()

    private val _revision = MutableStateFlow(0)
    val revision: StateFlow<Int> = _revision.asStateFlow()

    @Volatile private var cancelled = false
    private var job: Job? = null
    private var lastFailed: List<CatalogTrack> = emptyList()
    private var lastPlaylistId: String? = null
    private var lastPlaylistTitle: String? = null

    fun enqueue(tracks: List<CatalogTrack>, playlistId: String? = null, playlistTitle: String? = null) {
        if (tracks.isEmpty()) return
        cancelled = false
        lastPlaylistId = playlistId
        lastPlaylistTitle = playlistTitle
        job?.cancel()
        job = scope.launch { run(tracks, playlistId, playlistTitle) }
    }

    fun cancel() {
        cancelled = true
        job?.cancel()
        _progress.value = _progress.value.copy(running = false, error = "cancelled")
    }

    fun retry() {
        if (lastFailed.isNotEmpty()) enqueue(lastFailed, lastPlaylistId, lastPlaylistTitle)
    }

    fun deleteTrack(id: String) {
        store.deleteTrack(id)
        bump()
    }

    fun deletePlaylist(id: String) {
        store.deletePlaylist(id)
        bump()
    }

    private suspend fun run(tracks: List<CatalogTrack>, playlistId: String?, playlistTitle: String?) {
        val pending = tracks.filter { store.track(it.id) == null }
        if (playlistId != null) {
            store.rememberPlaylist(playlistId, playlistTitle ?: playlistId, tracks.map { it.id })
        }
        val failed = mutableListOf<CatalogTrack>()
        val failedTitles = mutableListOf<String>()
        _progress.value = DownloadProgress(running = true, total = pending.size, title = playlistTitle.orEmpty())
        pending.forEachIndexed { index, track ->
            if (cancelled) return
            _progress.value = _progress.value.copy(done = index, title = track.title, fraction = 0f, error = null)
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val tmpExt = "part"
                    val part = store.tempAudio(track.id, tmpExt)
                    val file = PhoneCatalog.download(app, track, part, { received, total ->
                        val fraction = if (total > 0) (received.toFloat() / total).coerceIn(0f, 1f) else 0f
                        _progress.value = _progress.value.copy(fraction = fraction)
                    }, { cancelled })
                    store.commitTrack(
                        id = track.id,
                        title = file.title,
                        artist = file.artist,
                        album = file.album,
                        durationMs = file.durationMs,
                        ext = file.ext,
                        part = part,
                        artJpeg = file.art,
                        playlistId = playlistId,
                        playlistTitle = playlistTitle,
                    )
                    bump()
                }
            }
            if (result.isFailure && !cancelled) {
                failed += track
                failedTitles += track.title.ifBlank { track.id }
            }
        }
        if (playlistId != null) {
            store.rememberPlaylist(playlistId, playlistTitle ?: playlistId, tracks.map { it.id })
            bump()
        }
        lastFailed = failed
        _progress.value = DownloadProgress(
            running = false,
            done = pending.size - failed.size,
            total = pending.size,
            fraction = 1f,
            failed = failedTitles,
            error = failedTitles.firstOrNull(),
        )
    }

    private fun bump() {
        _revision.value = _revision.value + 1
    }
}
