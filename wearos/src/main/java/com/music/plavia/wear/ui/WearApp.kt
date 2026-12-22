package com.music.plavia.wear.ui

import android.graphics.BitmapFactory
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.wear.compose.material3.AppScaffold
import androidx.wear.compose.material3.CircularProgressIndicator
import androidx.wear.compose.material3.Icon
import androidx.wear.compose.material3.ScreenScaffold
import androidx.wear.compose.material3.Text
import androidx.wear.compose.material3.TimeText
import androidx.wear.compose.navigation.SwipeDismissableNavHost
import androidx.wear.compose.navigation.composable
import androidx.wear.compose.navigation.rememberSwipeDismissableNavController
import com.music.plavia.wear.R
import com.music.plavia.wear.WearViewModel
import com.music.plavia.wear.data.Link
import com.music.plavia.wear.data.PhoneLink
import com.music.plavia.wear.data.Queue
import com.music.plavia.wear.data.QueueRow
import com.music.plavia.wear.playback.OfflinePlayer

private const val PLAYER = "player"
private const val QUEUE = "queue"
private const val MORE = "more"
private const val OUTPUT = "output"
private const val LIBRARY = "library"
private const val DOWNLOADS = "downloads"
private const val CATALOG = "catalog/{id}/{title}"
private const val OFFLINE_PLAYLIST = "offline/{id}"

/** Player at the root; library, downloads, Up Next and More swipe away back to it. */
@Composable
fun WearApp(model: WearViewModel) {
    val link = model.link
    val nav = rememberSwipeDismissableNavController()
    val ambient = LocalAmbient.current
    val offlineActive by OfflinePlayer.active.collectAsStateWithLifecycle()
    val remoteNp by link.nowPlaying.collectAsStateWithLifecycle()
    val localNp by OfflinePlayer.nowPlaying.collectAsStateWithLifecycle()
    val np = if (offlineActive) localNp else remoteNp
    val showAmbient = ambient.active && np != null
    // At the root so a pause or track change buzzes on the queue and More
    // screens too, not only while the player is the visible page.
    np?.let { PlaybackHapticsEffect(np = it) }
    // No pill behind the clock: the mesh runs right up to the bezel.
    AppScaffold(timeText = { TimeText(backgroundColor = Color.Transparent) }) {
        Box(Modifier.fillMaxSize().graphicsLayer { alpha = if (showAmbient) 0f else 1f }) {
        SwipeDismissableNavHost(navController = nav, startDestination = PLAYER) {
            composable(PLAYER) {
                PlayerRoute(
                    model = model,
                    openQueue = { nav.navigate(QUEUE) },
                    openMore = { nav.navigate(MORE) },
                    openLibrary = { nav.navigate(LIBRARY) },
                    openDownloads = { nav.navigate(DOWNLOADS) },
                )
            }
            composable(QUEUE) {
                if (offlineActive) {
                    val tracks by OfflinePlayer.tracks.collectAsStateWithLifecycle()
                    val playingId = localNp?.mediaId
                    QueueScreen(
                        queue = Queue(
                            rows = tracks.mapIndexed { index, track ->
                                QueueRow(index, track.title, track.artist, null)
                            },
                            currentIndex = tracks.indexOfFirst { it.id == playingId }.coerceAtLeast(0),
                            mediaId = playingId.orEmpty(),
                        ),
                        playingId = playingId,
                        onRequest = {},
                        onPlay = { index ->
                            OfflinePlayer.skipTo(index)
                            nav.popBackStack()
                        },
                    )
                } else {
                    val queue by link.queue.collectAsStateWithLifecycle()
                    QueueScreen(
                        queue = queue,
                        playingId = np?.mediaId,
                        onRequest = link::requestQueue,
                        onPlay = { index ->
                            link.skipTo(index)
                            nav.popBackStack()
                        },
                    )
                }
            }
            composable(MORE) {
                MoreScreen(
                    np = np,
                    link = link,
                    onOpenOutput = { nav.navigate(OUTPUT) },
                    onOpenLibrary = { nav.navigate(LIBRARY) },
                    onOpenDownloads = { nav.navigate(DOWNLOADS) },
                    offline = offlineActive,
                    onShuffle = if (offlineActive) OfflinePlayer::toggleShuffle else link::toggleShuffle,
                    onRepeat = if (offlineActive) OfflinePlayer::cycleRepeat else link::cycleRepeat,
                    onLike = link::toggleLike,
                )
            }
            composable(OUTPUT) {
                OutputScreen(link = link, onDone = { nav.popBackStack(PLAYER, inclusive = false) })
            }
            composable(LIBRARY) {
                val state by link.link.collectAsStateWithLifecycle()
                LibraryHomeScreen(
                    connected = state == Link.Connected,
                    onOpenCollection = { id, title ->
                        nav.navigate("catalog/${Uri.encode(id)}/${Uri.encode(title)}")
                    },
                )
            }
            composable(CATALOG) { entry ->
                val id = Uri.decode(entry.arguments?.getString("id").orEmpty())
                val title = Uri.decode(entry.arguments?.getString("title").orEmpty())
                val context = LocalContext.current
                CatalogTracksScreen(
                    collectionId = id,
                    title = title,
                    downloads = model.downloads,
                    onPlayLocal = { tracks, start ->
                        OfflinePlayer.play(context, tracks, start)
                        nav.navigate(PLAYER) { popUpTo(PLAYER) { inclusive = true } }
                    },
                )
            }
            composable(DOWNLOADS) {
                val context = LocalContext.current
                DownloadsScreen(
                    downloads = model.downloads,
                    onOpenPlaylist = { playlist -> nav.navigate("offline/${Uri.encode(playlist.id)}") },
                    onPlay = { tracks, start ->
                        OfflinePlayer.play(context, tracks, start)
                        nav.navigate(PLAYER) { popUpTo(PLAYER) { inclusive = true } }
                    },
                )
            }
            composable(OFFLINE_PLAYLIST) { entry ->
                val id = Uri.decode(entry.arguments?.getString("id").orEmpty())
                val playlist = model.store.playlist(id)
                val context = LocalContext.current
                if (playlist != null) {
                    OfflinePlaylistScreen(
                        playlist = playlist,
                        store = model.store,
                        downloads = model.downloads,
                        onPlay = { tracks, start ->
                            OfflinePlayer.play(context, tracks, start)
                            nav.navigate(PLAYER) { popUpTo(PLAYER) { inclusive = true } }
                        },
                    )
                }
            }
        }
        }
        np?.takeIf { showAmbient }?.let { AmbientPlayer(it, ambient) }
    }
}

@Composable
private fun PlayerRoute(
    model: WearViewModel,
    openQueue: () -> Unit,
    openMore: () -> Unit,
    openLibrary: () -> Unit,
    openDownloads: () -> Unit,
) {
    val link = model.link
    val state by link.link.collectAsStateWithLifecycle()
    val heard by link.heard.collectAsStateWithLifecycle()
    val remoteNp by link.nowPlaying.collectAsStateWithLifecycle()
    val localNp by OfflinePlayer.nowPlaying.collectAsStateWithLifecycle()
    val offlineActive by OfflinePlayer.active.collectAsStateWithLifecycle()
    val remoteArt by link.artwork.collectAsStateWithLifecycle()
    val remoteVolume by link.volume.collectAsStateWithLifecycle()
    val localVolume by OfflinePlayer.volume.collectAsStateWithLifecycle()
    val revision by model.downloads.revision.collectAsStateWithLifecycle()
    val hasOffline = remember(revision) { model.store.hasAny() }
    val localArt = remember(localNp?.mediaId, revision) {
        val track = localNp?.mediaId?.let(model.store::track) ?: return@remember null
        model.store.artFile(track)?.let { BitmapFactory.decodeFile(it.path)?.asImageBitmap() }
    }
    val np = if (offlineActive) localNp else remoteNp
    val artwork = if (offlineActive) localArt else remoteArt
    val volume = if (offlineActive) localVolume else remoteVolume
    val actions = remember(link, offlineActive) {
        if (offlineActive) {
            PlayerActions(
                togglePlay = OfflinePlayer::togglePlay,
                next = OfflinePlayer::next,
                previous = OfflinePlayer::previous,
                toggleLike = {},
                volume = OfflinePlayer::adjustVolume,
                seekTo = OfflinePlayer::seekTo,
                openQueue = openQueue,
                openMore = openMore,
            )
        } else {
            PlayerActions(
                togglePlay = link::togglePlay,
                next = link::next,
                previous = link::previous,
                toggleLike = link::toggleLike,
                volume = link::adjustVolume,
                seekTo = link::seekTo,
                openQueue = openQueue,
                openMore = openMore,
            )
        }
    }

    ScreenScaffold {
        val playing = np
        when {
            playing != null -> NowPlayingScreen(
                np = playing,
                artwork = artwork,
                volume = volume,
                actions = actions,
                offline = offlineActive,
            )
            state == Link.NoPhone && hasOffline -> OfflineReady(
                onDownloads = openDownloads,
                onRetry = link::retry,
            )
            state == Link.NoPhone -> NoPhone(onRetry = link::retry, onDownloads = openDownloads)
            !heard -> Connecting()
            else -> NothingPlaying(
                onResume = link::togglePlay,
                onLibrary = openLibrary,
                onDownloads = openDownloads,
            )
        }
    }
}

@Composable
private fun Connecting() {
    Box(Modifier.fillMaxSize().background(Color.Black), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            CircularProgressIndicator(modifier = Modifier.size(32.dp))
            Spacer(Modifier.height(10.dp))
            Text(stringResource(R.string.connecting), style = WearType.subtitle, color = Secondary)
        }
    }
}

@Composable
private fun NoPhone(onRetry: () -> Unit, onDownloads: () -> Unit) {
    Message(
        title = stringResource(R.string.no_phone_title),
        body = stringResource(R.string.no_phone_body),
        action = stringResource(R.string.retry),
        onAction = onRetry,
        mesh = false,
        secondary = stringResource(R.string.downloads),
        onSecondary = onDownloads,
    )
}

@Composable
private fun OfflineReady(onDownloads: () -> Unit, onRetry: () -> Unit) {
    Message(
        title = stringResource(R.string.downloads),
        body = stringResource(R.string.offline_ready),
        action = stringResource(R.string.downloads),
        onAction = onDownloads,
        mesh = true,
        secondary = stringResource(R.string.retry),
        onSecondary = onRetry,
    )
}

@Composable
private fun NothingPlaying(onResume: () -> Unit, onLibrary: () -> Unit, onDownloads: () -> Unit) {
    Message(
        title = stringResource(R.string.nothing_playing),
        body = stringResource(R.string.nothing_playing_body),
        action = stringResource(R.string.resume),
        onAction = onResume,
        mesh = true,
        secondary = stringResource(R.string.library),
        onSecondary = onLibrary,
        tertiary = stringResource(R.string.downloads),
        onTertiary = onDownloads,
    )
}

@Composable
private fun Message(
    title: String,
    body: String,
    action: String,
    onAction: () -> Unit,
    mesh: Boolean,
    secondary: String? = null,
    onSecondary: (() -> Unit)? = null,
    tertiary: String? = null,
    onTertiary: (() -> Unit)? = null,
) {
    Box(Modifier.fillMaxSize().background(Color.Black), contentAlignment = Alignment.Center) {
        if (mesh) MeshBackground(emptyList())
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 26.dp),
        ) {
            if (!mesh) {
                Icon(
                    painter = painterResource(R.drawable.ic_phone),
                    contentDescription = null,
                    tint = Secondary,
                    modifier = Modifier.size(26.dp),
                )
                Spacer(Modifier.height(6.dp))
            }
            Text(title, style = WearType.title, color = Color.White, textAlign = TextAlign.Center)
            Spacer(Modifier.height(4.dp))
            Text(body, style = WearType.rowSub, color = Color.White.copy(alpha = 0.7f), textAlign = TextAlign.Center)
            Spacer(Modifier.height(12.dp))
            Pill(text = action, onClick = onAction)
            if (secondary != null && onSecondary != null) {
                Spacer(Modifier.height(8.dp))
                Pill(text = secondary, onClick = onSecondary)
            }
            if (tertiary != null && onTertiary != null) {
                Spacer(Modifier.height(8.dp))
                Pill(text = tertiary, onClick = onTertiary)
            }
        }
    }
}

@Composable
private fun Pill(text: String, onClick: () -> Unit) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    Box(
        Modifier
            .graphicsLayer {
                scaleX = if (pressed) 0.95f else 1f
                scaleY = if (pressed) 0.95f else 1f
            }
            .clip(CircleShape)
            .background(Color.White)
            .clickable(interactionSource = interaction, indication = null, role = Role.Button, onClick = onClick)
            .padding(horizontal = 22.dp, vertical = 9.dp),
    ) {
        Text(text, style = WearType.button, color = Color.Black)
    }
}
