package com.music.plavia.wear.playback

import android.content.Context
import android.net.Uri
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.FileDataSource

/**
 * Local files for offline playback, the phone for everything else.
 *
 * One factory on the watch player so switching from speaker mode to a
 * downloaded song does not rebuild ExoPlayer.
 */
@UnstableApi
class WatchDataSource(private val context: Context) : DataSource {

    private var inner: DataSource? = null

    override fun addTransferListener(transferListener: androidx.media3.datasource.TransferListener) {
        // Applied when the next open picks a source.
    }

    override fun open(dataSpec: DataSpec): Long {
        val scheme = dataSpec.uri.scheme
        inner = if (scheme == "file" || scheme == "content") FileDataSource() else PhoneStreamDataSource(context)
        return inner!!.open(dataSpec)
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int = inner?.read(buffer, offset, length) ?: -1

    override fun getUri(): Uri? = inner?.uri

    override fun close() {
        inner?.close()
        inner = null
    }

    class Factory(private val context: Context) : DataSource.Factory {
        override fun createDataSource(): DataSource = WatchDataSource(context)
    }
}
