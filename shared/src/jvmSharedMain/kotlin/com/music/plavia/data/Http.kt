package com.music.plavia.data

import com.music.plavia.data.proxy.ProxyRouter
import okhttp3.Call
import okhttp3.ConnectionPool
import okhttp3.Dispatcher
import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.ResponseBody
import okio.Buffer
import okio.BufferedSource
import okio.ForwardingSource
import okio.Source
import okio.buffer
import java.net.InetAddress
import java.net.Socket
import java.util.concurrent.AbstractExecutorService
import javax.net.SocketFactory
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/**
 * One shared OkHttp transport for the whole app, with a WebDAV-authenticated
 * wrapper for the configured WebDAV server. Both clients share the dispatcher,
 * connection pool and DNS. Callers talking to third-party source endpoints use
 * [transportClient], so a hostname match cannot attach the WebDAV credential.
 *
 * Sharing matters: googlevideo binds a stream URL to the connection context of
 * the `player` request that minted it. If Innertube and ExoPlayer used
 * separate HTTP stacks they could resolve to different addresses and the
 * media fetch would come back 403. Sharing the transport keeps DNS and
 * connection pooling identical for both. It does not keep the address family
 * identical: the player request and the media fetch go to different hosts,
 * and fast fallback picks IPv4 or IPv6 for each connection on its own. That
 * part is [YouTubeAddressFamily]'s, through the resolver and guard installed
 * below.
 *
 * That sharing has a cost the defaults don't budget for. Every request the
 * app makes — [Innertube]'s player/browse calls, NewPipe's own signature and
 * `next`-endpoint fetches, [ChunkedDataSource][com.music.plavia.playback.ChunkedDataSource]
 * and [AudioCache][com.music.plavia.playback.AudioCache]'s multi-megabyte
 * chunk downloads, and every [StreamResolver] probe — funnels through this
 * one client, and OkHttp's stock [Dispatcher] allows only 5 requests in
 * flight to a single host at a time. A track streaming while its successor
 * pre-caches is two or three of those requests already; a resolve running
 * alongside them queues behind whichever is occupying the rest — invisibly,
 * since a request stuck in OkHttp's queue and a slow server both just look
 * like a request that took several extra seconds. Sized well past anything
 * this app actually drives concurrently, so the queue is never the reason a
 * request was slow.
 */
object Http {

    // ---- Temporary data-usage instrumentation --------------------------
    //
    // Added to answer, with real numbers instead of code-reading, which of
    // this app's network callers actually account for the reported data
    // usage (issue #48): every request funnels through this one client, so
    // a network interceptor here sees every byte the app receives,
    // regardless of which subsystem asked for it. Categorised by host —
    // googlevideo.com is YouTube's own audio bytes (and StreamResolver's
    // probes, distinguishable by their small actual read against a 2MB
    // Range ask), a canvas provider's CDN is motion artwork, youtube.com /
    // youtubei is API/extraction traffic. Grep logcat for "BCDataUsage"
    // during a play session; each line is one response with its actual
    // transferred bytes and the running total for its host.
    //
    // Left in place rather than deleted — the investigation this served is
    // not the last one this app will need — but off by default: flip to
    // true only while actively measuring. Wrapping every response body in a
    // counting source and writing a log line per request is not free, and
    // paying that on every install for a question already answered is the
    // wrong trade.
    private const val USAGE_LOGGING_ENABLED = false
    private const val USAGE_TAG = "BCDataUsage"
    private val usageTotals = ConcurrentHashMap<String, AtomicLong>()

    /** Closing an idle TLS socket can perform network I/O, so never do it on the caller's thread. */
    private val connectionEvictor = Executors.newSingleThreadExecutor { task ->
        Thread(task, "BitChord-connection-evictor").apply { isDaemon = true }
    }

    private class CountingSource(source: Source, private val onClose: (Long) -> Unit) :
        ForwardingSource(source) {
        private var bytes = 0L
        override fun read(sink: Buffer, byteCount: Long): Long {
            val read = super.read(sink, byteCount)
            if (read > 0) bytes += read
            return read
        }
        override fun close() {
            super.close()
            onClose(bytes)
        }
    }

    private class CountedBody(
        private val delegate: ResponseBody,
        private val counted: BufferedSource,
    ) : ResponseBody() {
        override fun contentType() = delegate.contentType()
        override fun contentLength() = delegate.contentLength()
        override fun source() = counted
    }

    private val usageInterceptor = okhttp3.Interceptor { chain ->
        val request = chain.request()
        val response = chain.proceed(request)
        val body = response.body
        if (body == null) {
            response
        } else {
            val host = request.url.host
            val range = request.header("Range")
            val counting = CountingSource(body.source()) { bytes ->
                val total = usageTotals.computeIfAbsent(host) { AtomicLong() }.addAndGet(bytes)
                DebugLog.d(
                    USAGE_TAG,
                    "$host ${request.method} ${request.url.encodedPath} " +
                        "range=$range status=${response.code} bytes=$bytes total[$host]=$total",
                )
            }.buffer()
            response.newBuilder().body(CountedBody(body, counting)).build()
        }
    }
    // ---- End temporary instrumentation ----------------------------------

    /**
     * Adds the WebDAV Basic credential to requests aimed at the configured
     * server, so both PROPFIND listings and ExoPlayer's media fetches (which
     * share this client via OkHttpDataSource) authenticate the same way.
     *
     * Read off [com.music.plavia.data.webdav.WebDavAuth] rather than prefs
     * so the network layer never touches storage: AppSettings publishes here.
     */
    private val webDavInterceptor = okhttp3.Interceptor { chain ->
        val request = chain.request()
        if (request.header("Authorization") == null &&
            com.music.plavia.data.webdav.WebDavAuth.shouldAuthorize(request.url.host)
        ) {
            val header = com.music.plavia.data.webdav.WebDavAuth.authHeader
            if (!header.isNullOrBlank()) {
                return@Interceptor chain.proceed(
                    request.newBuilder().header("Authorization", header).build(),
                )
            }
        }
        chain.proceed(request)
    }

    /**
     * The dispatcher's thread pool, which nothing outside this object can shut down.
     *
     * Ktor's OkHttp engine, on [io.ktor.client.HttpClient.close], shuts down the
     * dispatcher executor of the client it built from `preconfigured`. That client
     * comes from `newBuilder()`, so it shares this app-wide dispatcher. Closing any
     * one of those Ktor clients (Discord's, for one, on every RPC stop or account
     * lookup) left every later async call in the app failing with "executor
     * rejected" until the process died. Shutdown is a no-op here, so the pool lives
     * as long as the process does. Its threads still die after a minute idle.
     */
    private class ProcessLifetimeExecutor(
        private val delegate: ExecutorService,
    ) : AbstractExecutorService() {
        override fun execute(command: Runnable) = delegate.execute(command)
        override fun shutdown() = Unit
        override fun shutdownNow(): MutableList<Runnable> = mutableListOf()
        override fun isShutdown() = false
        override fun isTerminated() = false
        override fun awaitTermination(timeout: Long, unit: TimeUnit) = false
    }

    private val dispatcherExecutor: ExecutorService = ProcessLifetimeExecutor(
        // OkHttp's own default pool: unbounded, no queue, idle threads reaped.
        ThreadPoolExecutor(0, Int.MAX_VALUE, 60, TimeUnit.SECONDS, SynchronousQueue()) { task ->
            Thread(task, "OkHttp Dispatcher").apply { isDaemon = false }
        },
    )

    private val baseClient: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(20, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .retryOnConnectionFailure(true)
        .dispatcher(Dispatcher(dispatcherExecutor).apply { maxRequestsPerHost = 16 })
        .connectionPool(ConnectionPool(16, 5, TimeUnit.MINUTES))
        // YouTube on IPv4 only, on networks where the families split its link
        // from its media; everything else resolves as the system does.
        .dns(YouTubeAddressFamily.dns)
        .addInterceptor(YouTubeAddressFamily.connectGuard)
        // The selector is asked once per connection, so a proxy change takes
        // effect for new connections without rebuilding every client that was
        // derived from this one.
        .proxySelector(ProxyRouter.selector)
        .proxyAuthenticator(ProxyRouter.proxyAuthenticator)
        .addInterceptor(ProxyRouter.failClosedInterceptor)
        .apply { if (USAGE_LOGGING_ENABLED) addNetworkInterceptor(usageInterceptor) }
        .build()

    /**
     * Shared transport without ambient WebDAV credentials.
     *
     * Untrusted and third-party endpoints must use this client. A hostname that
     * happens to match the configured WebDAV server must not receive its Basic
     * credential just because another subsystem is making the request.
     */
    val transportClient: OkHttpClient = baseClient

    /**
     * The shared client plus the WebDAV credential for requests aimed at the
     * configured server. WebDAV listings, its media fetches and WebDAV cover
     * loads use this client; addon and module endpoints use [transportClient].
     */
    val client: OkHttpClient = baseClient.newBuilder()
        .addInterceptor(webDavInterceptor)
        .build()

    /**
     * What the default route is called in the player log. The phone sets this
     * to `vpn` while a VPN is the active network. Playback that has not bound
     * a direct network uses [client], which follows that route.
     */
    @Volatile
    var systemRoute: String = "predeterminada"

    private val playbackSocket = RoutingSocketFactory()
    private val playbackDns = RoutingDns()

    @Volatile
    private var directClient: OkHttpClient? = null

    /** The binding [rollbackPlayback] puts back when a route swap cannot remint. */
    @Volatile
    private var undoDirect: OkHttpClient? = null
    private var undoSocket: SocketFactory = SocketFactory.getDefault()
    private var undoDns: Dns = Dns.SYSTEM

    /** True while playback is bound to a network that is not the VPN. */
    val playbackIsDirect: Boolean get() = directClient != null

    /**
     * The client a playback call must use.
     *
     * [client] itself is never rebuilt: library, Listen Together, WebDAV and
     * Cast keep it. While no direct network is bound this returns that same
     * instance. While one is, it returns a client built from it whose socket
     * factory and DNS are the direct network's.
     */
    fun playbackClient(): OkHttpClient = directClient ?: client

    /** `directa` on the bound network, otherwise [systemRoute]. */
    fun playbackVia(): String = if (directClient != null) "directa" else systemRoute

    /**
     * One call factory that follows [playbackClient] on every call.
     *
     * A song that is already open must not use this. Its URL was minted on
     * the network that resolved it, and the next range on a different network
     * is refused. The player captures [playbackClient] when it creates the
     * source, and keeps that client until the song is swapped.
     */
    val playbackCalls: Call.Factory = Call.Factory { request -> playbackClient().newCall(request) }

    /**
     * The OkHttp client a long-lived Ktor engine is built on.
     *
     * Ktor copies the client once and keeps the copy. The copy shares this
     * socket factory and DNS, whose targets move when [bindPlayback] runs,
     * so the player requests follow the same network as [playbackClient]
     * without rebuilding the engine or the resolve gate.
     */
    fun playbackEngine(configure: OkHttpClient.Builder.() -> Unit = {}): OkHttpClient =
        client.newBuilder()
            .socketFactory(playbackSocket)
            .dns(playbackDns)
            .apply(configure)
            .build()

    /**
     * Point playback at a direct network. [socketFactory] and [dns] are that
     * network's, not the process default.
     */
    fun bindPlayback(socketFactory: SocketFactory, dns: Dns) {
        rememberUndo()
        playbackSocket.target = socketFactory
        playbackDns.target = dns
        directClient = client.newBuilder()
            .socketFactory(socketFactory)
            // The direct network's resolver, with YouTube still cut to IPv4
            // while [YouTubeAddressFamily] says so. Overriding the DNS here
            // would otherwise drop that pin on exactly the route where the
            // player request and the media fetch must leave by one family.
            .dns { host -> YouTubeAddressFamily.addressesFor(host, dns.lookup(host)) }
            .build()
    }

    /** Drop the direct network. Playback returns to [client]. */
    fun clearPlaybackBinding() {
        rememberUndo()
        directClient = null
        playbackSocket.target = SocketFactory.getDefault()
        playbackDns.target = Dns.SYSTEM
    }

    /**
     * Puts back the binding from before the last [bindPlayback] or
     * [clearPlaybackBinding]. A route swap that cannot remint the current
     * song calls this so the URL already playing stays on the network that
     * minted it.
     */
    fun rollbackPlayback() {
        directClient = undoDirect
        playbackSocket.target = undoSocket
        playbackDns.target = undoDns
    }

    private fun rememberUndo() {
        undoDirect = directClient
        undoSocket = playbackSocket.target
        undoDns = playbackDns.target
    }

    private class RoutingSocketFactory : SocketFactory() {
        @Volatile
        var target: SocketFactory = getDefault()

        override fun createSocket(): Socket = target.createSocket()

        override fun createSocket(host: String, port: Int): Socket = target.createSocket(host, port)

        override fun createSocket(host: String, port: Int, localHost: InetAddress, localPort: Int): Socket =
            target.createSocket(host, port, localHost, localPort)

        override fun createSocket(host: InetAddress, port: Int): Socket = target.createSocket(host, port)

        override fun createSocket(address: InetAddress, port: Int, localAddress: InetAddress, localPort: Int): Socket =
            target.createSocket(address, port, localAddress, localPort)
    }

    private class RoutingDns : Dns {
        @Volatile
        var target: Dns = Dns.SYSTEM

        override fun lookup(hostname: String): List<InetAddress> =
            YouTubeAddressFamily.addressesFor(hostname, target.lookup(hostname))
    }

    /**
     * Drops pooled connections after a proxy change.
     *
     * A kept-alive socket was opened through the old route; reusing it would
     * quietly send the next request around the proxy the user just selected.
     * The pool is shared by [client], the direct client and the playback
     * engine, so evicting it covers every route.
     */
    fun evictConnections() {
        connectionEvictor.execute { client.connectionPool.evictAll() }
    }
}

/**
 * The network playback asks Android for when it should leave the VPN.
 *
 * The numbers are the platform constants ([android.net.NetworkCapabilities]).
 * Kept here so the JVM test and the phone build the same request: Wi-Fi or
 * mobile data, and not a VPN. Internet is required so a captive portal is
 * not treated as a usable route.
 */
object DirectNetworkRequest {
    const val TRANSPORT_CELLULAR = 0
    const val TRANSPORT_WIFI = 1
    const val NET_CAPABILITY_INTERNET = 12
    const val NET_CAPABILITY_NOT_VPN = 15

    fun applyTo(addTransport: (Int) -> Unit, addCapability: (Int) -> Unit) {
        addTransport(TRANSPORT_WIFI)
        addTransport(TRANSPORT_CELLULAR)
        addCapability(NET_CAPABILITY_NOT_VPN)
        addCapability(NET_CAPABILITY_INTERNET)
    }
}
