package com.music.plavia.wear.playback

import android.content.ComponentName
import android.content.Context
import android.media.AudioManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.compose.ui.graphics.Color
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.android.gms.tasks.Tasks
import com.google.android.gms.wearable.Wearable
import com.google.common.util.concurrent.ListenableFuture
import com.music.plavia.wear.data.NowPlaying
import com.music.plavia.wear.data.NowPlayingListener
import com.music.plavia.wear.data.OfflineStore
import com.music.plavia.wear.data.OfflineTrack
import com.music.plavia.wear.data.PhoneLink
import com.music.plavia.wear.data.Volume
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.concurrent.TimeUnit
import kotlin.random.Random
import com.music.plavia.wear.WearProtocol as P

/**
 * Plays files already on the watch. Independent of the phone: no speaker
 * messages, no stream channel. [Speaker] and this share one ExoPlayer; starting
 * a local queue stops speaker mode so the two never both drive it.
 */
object OfflinePlayer {

    private val main = Handler(Looper.getMainLooper())

    private var app: Context? = null
    private var store: OfflineStore? = null
    private var player: ExoPlayer? = null
    private var binding: ListenableFuture<MediaController>? = null

    private var queue: List<OfflineTrack> = emptyList()
    private var order: List<Int> = emptyList()
    private var shuffle = false
    private var pending: (() -> Unit)? = null

    private val _active = MutableStateFlow(false)
    val active: StateFlow<Boolean> = _active.asStateFlow()

    private val _nowPlaying = MutableStateFlow<NowPlaying?>(null)
    val nowPlaying: StateFlow<NowPlaying?> = _nowPlaying.asStateFlow()

    private val _volume = MutableStateFlow<Volume?>(null)
    val volume: StateFlow<Volume?> = _volume.asStateFlow()

    private val _queue = MutableStateFlow<List<OfflineTrack>>(emptyList())
    val tracks: StateFlow<List<OfflineTrack>> = _queue.asStateFlow()

    fun attachStore(store: OfflineStore) {
        this.store = store
    }

    fun attach(context: Context, exoPlayer: ExoPlayer) {
        app = context.applicationContext
        player = exoPlayer
        exoPlayer.addListener(listener)
        pending?.invoke()
        pending = null
        publish()
    }

    fun detach(exoPlayer: ExoPlayer) {
        exoPlayer.removeListener(listener)
        if (player === exoPlayer) player = null
    }

    fun play(context: Context, tracks: List<OfflineTrack>, startId: String, shuffle: Boolean = false) {
        if (tracks.isEmpty()) return
        val c = context.applicationContext
        app = c
        this.shuffle = shuffle
        queue = tracks
        _queue.value = tracks
        leaveSpeaker(c)
        Speaker.relinquish()
        val start = tracks.indexOfFirst { it.id == startId }.coerceAtLeast(0)
        val action = {
            load(start, play = true)
        }
        if (player == null) {
            pending = action
            prepare(c)
        } else {
            action()
        }
    }

    fun togglePlay() {
        val p = player ?: return
        if (!_active.value) return
        if (p.playWhenReady) p.pause() else {
            if (p.playbackState == Player.STATE_IDLE) p.prepare()
            p.play()
        }
    }

    fun next() {
        val p = player ?: return
        if (!_active.value) return
        if (p.hasNextMediaItem()) p.seekToNextMediaItem()
    }

    fun previous() {
        val p = player ?: return
        if (!_active.value) return
        if (p.currentPosition > 3_000) p.seekTo(0) else if (p.hasPreviousMediaItem()) p.seekToPreviousMediaItem()
    }

    fun seekTo(positionMs: Long) {
        if (_active.value) player?.seekTo(positionMs.coerceAtLeast(0L))
    }

    fun skipTo(index: Int) {
        val p = player ?: return
        if (!_active.value) return
        if (index in 0 until p.mediaItemCount) {
            p.seekToDefaultPosition(index)
            p.play()
        }
    }

    fun toggleShuffle() {
        shuffle = !shuffle
        val p = player ?: return
        if (!_active.value) return
        val current = p.currentMediaItem?.mediaId
        val pos = p.currentPosition
        val playing = p.playWhenReady
        rebuildOrder()
        val start = queue.indexOfFirst { it.id == current }.coerceAtLeast(0)
        load(start, play = playing, position = pos)
    }

    fun cycleRepeat() {
        val p = player ?: return
        if (!_active.value) return
        p.repeatMode = when (p.repeatMode) {
            Player.REPEAT_MODE_OFF -> Player.REPEAT_MODE_ALL
            Player.REPEAT_MODE_ALL -> Player.REPEAT_MODE_ONE
            else -> Player.REPEAT_MODE_OFF
        }
        publish()
    }

    fun adjustVolume(steps: Int) {
        val context = app ?: return
        val audio = context.getSystemService(AudioManager::class.java) ?: return
        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        val target = (audio.getStreamVolume(AudioManager.STREAM_MUSIC) + steps).coerceIn(0, max)
        audio.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
        _volume.value = Volume(target, max)
    }

    fun stop() {
        pending = null
        _active.value = false
        player?.run {
            stop()
            clearMediaItems()
        }
        _nowPlaying.value = null
        app?.let { NowPlayingListener.hide(it) }
        binding?.let(MediaController::releaseFuture)
        binding = null
    }

    fun prepare(context: Context) {
        val c = context.applicationContext
        app = c
        if (binding != null) return
        binding = MediaController.Builder(c, SessionToken(c, ComponentName(c, WatchPlaybackService::class.java)))
            .buildAsync()
    }

    private fun load(startLogical: Int, play: Boolean, position: Long = 0L) {
        val p = player ?: return
        val files = store ?: return
        rebuildOrder()
        val items = order.mapNotNull { index ->
            val track = queue.getOrNull(index) ?: return@mapNotNull null
            val file = files.audioFile(track)
            if (!file.isFile) return@mapNotNull null
            MediaItem.Builder()
                .setMediaId(track.id)
                .setUri(Uri.fromFile(file))
                .setMediaMetadata(
                    MediaMetadata.Builder()
                        .setTitle(track.title)
                        .setArtist(track.artist)
                        .setAlbumTitle(track.album)
                        .build(),
                )
                .build()
        }
        if (items.isEmpty()) return
        val startId = queue.getOrNull(startLogical)?.id
        val startIndex = items.indexOfFirst { it.mediaId == startId }.coerceAtLeast(0)
        _active.value = true
        p.shuffleModeEnabled = false
        p.setMediaItems(items, startIndex, position)
        p.prepare()
        p.playWhenReady = play
        publish()
    }

    private fun rebuildOrder() {
        order = queue.indices.toList().let { if (shuffle) it.shuffled(Random(System.currentTimeMillis())) else it }
    }

    private fun leaveSpeaker(context: Context) {
        Thread {
            val node = PhoneStreamDataSource.phoneNode(context) ?: return@Thread
            runCatching {
                Tasks.await(
                    Wearable.getMessageClient(context)
                        .sendMessage(node, "${P.PATH_COMMAND}/${P.CMD_LEAVE_SPEAKER}", ByteArray(0)),
                    8, TimeUnit.SECONDS,
                )
            }
        }.start()
    }

    private val listener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) {
            if (_active.value) publish()
        }
    }

    private fun publish() {
        val p = player ?: return
        if (!_active.value) return
        val context = app ?: return
        val id = p.currentMediaItem?.mediaId.orEmpty()
        val track = queue.firstOrNull { it.id == id }
        val audio = context.getSystemService(AudioManager::class.java)
        _volume.value = Volume(
            audio?.getStreamVolume(AudioManager.STREAM_MUSIC) ?: 0,
            audio?.getStreamMaxVolume(AudioManager.STREAM_MUSIC) ?: 0,
        )
        val duration = when {
            p.duration > 0 -> p.duration
            else -> track?.durationMs ?: 0L
        }
        _nowPlaying.value = NowPlaying(
            mediaId = id,
            title = track?.title ?: p.mediaMetadata.title?.toString().orEmpty(),
            artist = track?.artist ?: p.mediaMetadata.artist?.toString().orEmpty(),
            album = track?.album.orEmpty(),
            playing = p.playWhenReady,
            advancing = p.isPlaying,
            positionMs = p.currentPosition.coerceAtLeast(0L),
            positionAt = System.currentTimeMillis(),
            durationMs = duration,
            speed = 1f,
            hasPrevious = p.hasPreviousMediaItem() || p.currentPosition > 0,
            hasNext = p.hasNextMediaItem(),
            liked = false,
            canLike = false,
            shuffle = shuffle,
            repeatMode = when (p.repeatMode) {
                Player.REPEAT_MODE_ONE -> PhoneLink.REPEAT_ONE
                Player.REPEAT_MODE_ALL -> PhoneLink.REPEAT_ALL
                else -> PhoneLink.REPEAT_OFF
            },
            colors = emptyList<Color>(),
            artId = id,
        )
        if (p.playWhenReady) {
            NowPlayingListener.show(context, track?.title.orEmpty(), track?.artist.orEmpty())
        } else {
            NowPlayingListener.hide(context)
        }
    }
}
