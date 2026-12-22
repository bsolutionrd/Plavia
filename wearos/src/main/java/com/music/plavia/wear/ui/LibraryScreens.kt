package com.music.plavia.wear.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.items
import androidx.wear.compose.foundation.lazy.rememberScalingLazyListState
import androidx.wear.compose.material3.ScreenScaffold
import androidx.wear.compose.material3.Text
import com.music.plavia.wear.R
import com.music.plavia.wear.data.CatalogPlaylist
import com.music.plavia.wear.data.CatalogSummaries
import com.music.plavia.wear.data.CatalogTrack
import com.music.plavia.wear.data.OfflineDownloads
import com.music.plavia.wear.data.OfflinePlaylist
import com.music.plavia.wear.data.OfflineStore
import com.music.plavia.wear.data.OfflineTrack
import com.music.plavia.wear.data.PhoneCatalog
import com.music.plavia.wear.playback.OfflinePlayer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@Composable
fun LibraryHomeScreen(
    connected: Boolean,
    onOpenCollection: (id: String, title: String) -> Unit,
) {
    val context = LocalContext.current
    var summaries by remember { mutableStateOf<CatalogSummaries?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(connected) {
        if (!connected) {
            error = context.getString(R.string.no_phone_title)
            return@LaunchedEffect
        }
        error = null
        summaries = null
        val result = withContext(Dispatchers.IO) { runCatching { PhoneCatalog.summaries(context) } }
        summaries = result.getOrNull()
        error = result.exceptionOrNull()?.message
    }
    val state = rememberScalingLazyListState(initialCenterItemIndex = 1)
    val favoritesTitle = stringResource(R.string.favorites)
    val phoneTitle = stringResource(R.string.on_your_phone)
    ScreenScaffold(scrollState = state) { padding ->
        ScalingLazyColumn(
            state = state,
            contentPadding = padding,
            verticalArrangement = Arrangement.spacedBy(4.dp),
            modifier = Modifier.background(Color.Black),
        ) {
            item { Header(stringResource(R.string.library)) }
            when {
                !connected -> item { Hint(stringResource(R.string.library_needs_phone)) }
                error != null && summaries == null -> item { Hint(error ?: stringResource(R.string.loading)) }
                summaries == null -> item { Hint(stringResource(R.string.loading)) }
                else -> {
                    val data = summaries!!
                    item { Header(stringResource(R.string.playlists)) }
                    if (data.playlists.isEmpty()) item { Hint(stringResource(R.string.no_playlists)) }
                    items(data.playlists, key = { it.id }) { playlist ->
                        CollectionCell(playlist) { onOpenCollection(playlist.id, playlist.title) }
                    }
                    item { Header(favoritesTitle) }
                    item {
                        CollectionCell(data.liked.copy(title = favoritesTitle)) {
                            onOpenCollection(data.liked.id, favoritesTitle)
                        }
                    }
                    item { Header(phoneTitle) }
                    item {
                        CollectionCell(data.downloads.copy(title = phoneTitle)) {
                            onOpenCollection(data.downloads.id, phoneTitle)
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun CatalogTracksScreen(
    collectionId: String,
    title: String,
    downloads: OfflineDownloads,
    onPlayLocal: (List<OfflineTrack>, String) -> Unit,
) {
    val context = LocalContext.current
    var tracks by remember { mutableStateOf<List<CatalogTrack>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    val progress by downloads.progress.collectAsStateWithLifecycle()
    val revision by downloads.revision.collectAsStateWithLifecycle()
    LaunchedEffect(collectionId) {
        val result = withContext(Dispatchers.IO) { runCatching { PhoneCatalog.tracks(context, collectionId) } }
        tracks = result.getOrNull()?.second
        error = result.exceptionOrNull()?.message
    }
    val state = rememberScalingLazyListState(initialCenterItemIndex = 1)
    ScreenScaffold(scrollState = state) { padding ->
        ScalingLazyColumn(
            state = state,
            contentPadding = padding,
            verticalArrangement = Arrangement.spacedBy(4.dp),
            modifier = Modifier.background(Color.Black),
        ) {
            item { Header(title) }
            item {
                ActionCell(stringResource(R.string.download_playlist)) {
                    tracks?.let { downloads.enqueue(it, collectionId, title) }
                }
            }
            if (progress.running) {
                item {
                    Hint(
                        stringResource(
                            R.string.download_progress,
                            progress.done + 1,
                            progress.total.coerceAtLeast(1),
                            (progress.fraction * 100).toInt(),
                        ),
                    )
                }
                item { ActionCell(stringResource(R.string.cancel)) { downloads.cancel() } }
            } else if (progress.failed.isNotEmpty()) {
                item { Hint(stringResource(R.string.download_failed, progress.failed.size)) }
                item { ActionCell(stringResource(R.string.retry)) { downloads.retry() } }
            }
            when {
                error != null && tracks == null -> item { Hint(error ?: "") }
                tracks == null -> item { Hint(stringResource(R.string.loading)) }
                tracks!!.isEmpty() -> item { Hint(stringResource(R.string.queue_empty)) }
                else -> items(tracks!!, key = { it.id }) { track ->
                    val local = remember(revision, track.id) { downloads.store.track(track.id) }
                    TrackCell(
                        title = track.title,
                        artist = track.artist,
                        trailing = if (local != null) stringResource(R.string.on_watch) else stringResource(R.string.download),
                        onClick = {
                            if (local != null) {
                                val playable = tracks!!.mapNotNull { downloads.store.track(it.id) }
                                onPlayLocal(playable.ifEmpty { listOf(local) }, track.id)
                            } else {
                                downloads.enqueue(listOf(track))
                            }
                        },
                    )
                }
            }
        }
    }
}

@Composable
fun DownloadsScreen(
    downloads: OfflineDownloads,
    onOpenPlaylist: (OfflinePlaylist) -> Unit,
    onPlay: (List<OfflineTrack>, String) -> Unit,
) {
    val revision by downloads.revision.collectAsStateWithLifecycle()
    val progress by downloads.progress.collectAsStateWithLifecycle()
    val store = downloads.store
    val playlists = remember(revision) { store.playlists() }
    val tracks = remember(revision) { store.tracks() }
    val used = remember(revision) { store.bytesUsed() }
    val state = rememberScalingLazyListState(initialCenterItemIndex = 1)
    ScreenScaffold(scrollState = state) { padding ->
        ScalingLazyColumn(
            state = state,
            contentPadding = padding,
            verticalArrangement = Arrangement.spacedBy(4.dp),
            modifier = Modifier.background(Color.Black),
        ) {
            item { Header(stringResource(R.string.downloads)) }
            item { Hint(stringResource(R.string.storage_used, formatBytes(used))) }
            if (progress.running) {
                item {
                    Hint(
                        stringResource(
                            R.string.download_progress,
                            progress.done + 1,
                            progress.total.coerceAtLeast(1),
                            (progress.fraction * 100).toInt(),
                        ),
                    )
                }
                item { ActionCell(stringResource(R.string.cancel)) { downloads.cancel() } }
            }
            if (playlists.isNotEmpty()) {
                item { Header(stringResource(R.string.playlists)) }
                items(playlists, key = { "p-${it.id}" }) { playlist ->
                    TrackCell(
                        title = playlist.title,
                        artist = stringResource(R.string.song_count, playlist.trackIds.size),
                        trailing = stringResource(R.string.delete),
                        onClick = { onOpenPlaylist(playlist) },
                        onTrailing = { downloads.deletePlaylist(playlist.id) },
                    )
                }
            }
            item { Header(stringResource(R.string.songs)) }
            if (tracks.isEmpty()) {
                item { Hint(stringResource(R.string.no_downloads)) }
            } else {
                items(tracks, key = { it.id }) { track ->
                    TrackCell(
                        title = track.title,
                        artist = track.artist,
                        trailing = stringResource(R.string.delete),
                        onClick = { onPlay(tracks, track.id) },
                        onTrailing = { downloads.deleteTrack(track.id) },
                    )
                }
            }
        }
    }
}

@Composable
fun OfflinePlaylistScreen(
    playlist: OfflinePlaylist,
    store: OfflineStore,
    downloads: OfflineDownloads,
    onPlay: (List<OfflineTrack>, String) -> Unit,
) {
    val revision by downloads.revision.collectAsStateWithLifecycle()
    val tracks = remember(revision, playlist.id) { playlist.trackIds.mapNotNull(store::track) }
    val state = rememberScalingLazyListState(initialCenterItemIndex = 1)
    ScreenScaffold(scrollState = state) { padding ->
        ScalingLazyColumn(
            state = state,
            contentPadding = padding,
            verticalArrangement = Arrangement.spacedBy(4.dp),
            modifier = Modifier.background(Color.Black),
        ) {
            item { Header(playlist.title) }
            item { ActionCell(stringResource(R.string.play)) { tracks.firstOrNull()?.let { onPlay(tracks, it.id) } } }
            item { ActionCell(stringResource(R.string.delete_playlist)) { downloads.deletePlaylist(playlist.id) } }
            items(tracks, key = { it.id }) { track ->
                TrackCell(
                    title = track.title,
                    artist = track.artist,
                    trailing = stringResource(R.string.delete),
                    onClick = { onPlay(tracks, track.id) },
                    onTrailing = { downloads.deleteTrack(track.id) },
                )
            }
        }
    }
}

@Composable
private fun CollectionCell(playlist: CatalogPlaylist, onClick: () -> Unit) {
    val count = if (playlist.count >= 0) stringResource(R.string.song_count, playlist.count) else playlist.title
    TrackCell(title = playlist.title, artist = count, trailing = null, onClick = onClick)
}

@Composable
private fun ActionCell(text: String, onClick: () -> Unit) {
    Cell(onClick = onClick) {
        Text(text, style = WearType.row, color = Color.White, modifier = Modifier.fillMaxWidth())
    }
}

@Composable
private fun TrackCell(
    title: String,
    artist: String,
    trailing: String?,
    onClick: () -> Unit,
    onTrailing: (() -> Unit)? = null,
) {
    Cell(onClick = onClick) {
        Column(Modifier.weight(1f)) {
            Text(title, style = WearType.row, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(artist, style = WearType.rowSub, color = Secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (trailing != null) {
            Spacer(Modifier.width(6.dp))
            if (onTrailing != null) {
                androidx.wear.compose.material3.TextButton(onClick = onTrailing) {
                    Text(trailing, style = WearType.caption, color = AccentRed)
                }
            } else {
                Text(trailing, style = WearType.caption, color = Secondary)
            }
        }
    }
}

private fun formatBytes(bytes: Long): String {
    if (bytes < 1024) return "$bytes B"
    val kb = bytes / 1024.0
    if (kb < 1024) return "%.0f KB".format(kb)
    return "%.1f MB".format(kb / 1024.0)
}
