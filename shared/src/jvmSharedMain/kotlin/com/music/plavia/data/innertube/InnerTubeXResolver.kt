package com.music.plavia.data.innertube

import com.music.plavia.data.MonotonicClock
import com.metrolist.innertubex.InnerTube
import com.metrolist.innertubex.InnerTubeLogLevel
import com.metrolist.innertubex.InnerTubeLogger
import com.metrolist.innertubex.cipher.PlayerConfigRepository
import com.metrolist.innertubex.cipher.RemotePlayerConfigStore
import com.metrolist.innertubex.cipher.YouTubeCipherService
import com.metrolist.innertubex.extraction.AudioQuality
import com.metrolist.innertubex.extraction.ContentHints
import com.metrolist.innertubex.extraction.InnerTubeExtractor
import com.metrolist.innertubex.extraction.PoTokenResult
import com.metrolist.innertubex.extraction.TokenProvider
import com.metrolist.innertubex.extraction.TokenProviderCapabilities

import com.metrolist.innertubex.extraction.strategy.PlaybackClientCatalog
import com.metrolist.innertubex.extraction.YtConfigParserImpl
import com.metrolist.innertubex.extraction.generateClientPlaybackNonce
import com.metrolist.innertubex.models.YouTubeLocale
import com.metrolist.innertubex.sabr.SabrAudioStream
import com.metrolist.innertubex.sabr.SabrFailureKind
import com.metrolist.innertubex.sabr.SabrProtocolException
import com.music.plavia.data.Http
import com.music.plavia.data.PlaybackRoute
import com.music.plavia.data.PlaybackNotices
import com.music.plavia.data.TrackLog
import io.ktor.client.HttpClient
import io.ktor.client.engine.okhttp.OkHttp
import io.ktor.client.plugins.HttpTimeout
import io.ktor.client.plugins.contentnegotiation.ContentNegotiation
import io.ktor.serialization.kotlinx.json.json
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import okhttp3.RequestBody.Companion.toRequestBody
import okio.Buffer
import java.io.File
import java.util.concurrent.ConcurrentHashMap

/** YouTube stream extraction through InnerTubeX's live-benchmarked client catalog and cipher tiers. */
object InnerTubeXResolver {

    private const val TAG = "BitChord"

    /** A stream InnerTubeX found, and the identity its media fetch has to wear. */
    class Extracted(
        val videoId: String,
        val url: String,
        val kbps: Int,
        val mimeType: String,
        val loudnessDb: Double?,
        val clientName: String,
        /** InnerTubeX's catalog id for the exact client variant; what exclusions key on. */
        val profileId: String,
        val headers: Map<String, String>,
    )

    /**
     * Where the remote player config is remembered between runs — the phone's
     * SharedPreferences, a properties file on the desktop.
     */
    interface ConfigStore {
        fun getString(key: String): String?
        fun getLong(key: String): Long?
        fun putString(key: String, value: String)
        fun putLong(key: String, value: Long)
    }

    /** Whether InnerTubeX's DEBUG lines reach the track log — the phone's debug builds. */
    @Volatile
    var debugLogging: Boolean = false

    private var prefs: ConfigStore? = null
    private var poTokens: TokenProvider? = null
    private var playerDir: File? = null
    private var warmup: Job? = null
    private val warmState = MutableStateFlow(Warm.IDLE)

    private enum class Warm { IDLE, RUNNING, READY, FAILED }

    /**
     * @param filesDir where the preprocessed EJS players are kept.
     * @param poTokenProvider the platform's BotGuard minter — the phone's
     *   WebView one. Null where there is none, which leaves the clients that
     *   need a PoToken out of the catalog.
     */
    fun init(filesDir: File, store: ConfigStore, poTokenProvider: TokenProvider?) {
        prefs = store
        poTokens = poTokenProvider
        playerDir = File(filesDir, "innertubex_players").apply { mkdirs() }
        scope.launch {
            cipherService.setPreprocessedPlayerCache(::readPlayer, ::writePlayer)
            warm(0)
        }
    }

    /**
     * The first resolve waits for [warm] instead of paying the cold cost itself.
     * A warm-up that already failed is started again. The wait has a short
     * ceiling: past it, the resolve goes on and the next tap finds the warm-up
     * either finished or running.
     */
    suspend fun awaitReady() {
        // A finished warm-up stays finished. Relaunching it writes the signed-in
        // session onto the shared client while a resolve is still minting URLs.
        if (warmState.value == Warm.READY) return
        val running = warmup
        if (warmState.value != Warm.RUNNING || running == null || !running.isActive) warm(0)
        if (warmState.value == Warm.READY) return
        PlaybackNotices.preparing(true)
        withTimeoutOrNull(WARM_WAIT_MS) {
            warmState.first { it == Warm.READY || it == Warm.FAILED }
        }
        // Still solving. Wait for that one job. Starting extract now would run
        // a second EJS solver beside it, and the two mint URLs YouTube 403s.
        if (warmState.value == Warm.RUNNING) {
            warmState.first { it == Warm.READY || it == Warm.FAILED }
        }
        PlaybackNotices.preparing(false)
    }

    /**
     * Pays the cold costs before a track needs them: the player config, the EJS
     * solver (8.7s in QuickJS when zemer-cipher lacks the player's hash), and the
     * BotGuard WebView behind WEB_REMIX's PoToken. Measured cold, those put an
     * age-restricted track 15-20s from first audio when paid on the play path.
     */
    private fun warm(delayMs: Long) {
        warmup?.cancel()
        warmState.value = Warm.RUNNING
        warmup = scope.launch {
            delay(delayMs)
            warmState.value = Warm.RUNNING
            val start = MonotonicClock.nowMs()
            val ok = runCatching {
                // Cookie and visitor belong to the resolve, not to this warm-up.
                // Writing them here changes InnerTube's session generation and
                // the in-flight player request is cancelled.
                innerTube.locale = YouTubeLocale(gl = Innertube.currentRegion, hl = Innertube.currentLanguage)
                extractor.prewarm()
            }.onFailure { if (it is CancellationException) throw it }
                .onFailure { TrackLog.w(TAG, "InnerTubeX warm-up failed: ${it.message}") }
                .onSuccess { TrackLog.d(TAG, "InnerTubeX warmed in ${MonotonicClock.nowMs() - start}ms") }
                .isSuccess
            warmState.value = if (ok) Warm.READY else Warm.FAILED
            PlaybackNotices.preparing(false)
        }
    }

    /**
     * EJS preprocessed players, kept across processes. Solving a player from
     * scratch is the 8.7s step; a preprocessed one is reused per player version,
     * so only the first launch after YouTube rotates its player pays it.
     */
    private fun readPlayer(key: String): String? =
        playerDir?.let { File(it, key) }?.takeIf { it.isFile }?.readText()

    private fun writePlayer(key: String, value: String?) {
        val dir = playerDir ?: return
        val file = File(dir, key)
        if (value == null) {
            file.delete()
            return
        }
        val tmp = File(dir, "$key.tmp")
        tmp.writeText(value)
        tmp.renameTo(file)
        // Players rotate every few days; only the newest are worth their megabytes.
        dir.listFiles()?.filter { !it.name.endsWith(".tmp") }?.sortedByDescending { it.lastModified() }
            ?.drop(KEPT_PLAYERS)?.forEach { it.delete() }
    }

    /** The installed PoToken provider, or one that can mint nothing when there is not one. */
    private val tokenProvider = object : TokenProvider {
        override val capabilities: TokenProviderCapabilities
            get() = poTokens?.capabilities ?: TokenProviderCapabilities(providers = emptySet(), usesWebView = false)

        override suspend fun getPoToken(videoId: String, visitorData: String, cookie: String?): PoTokenResult? {
            // The WebView that mints the token stays on the process network.
            // While the bypass is bound that network is the VPN, and a token
            // from there makes googlevideo refuse the direct URL.
            val mintedOnVpn = Http.systemRoute == "vpn"
            if (!PlaybackRoute.useMintedToken(Http.playbackIsDirect, mintedOnVpn)) {
                PlaybackRoute.noteToken("vpn", skipped = true, nowMs = System.currentTimeMillis())
                TrackLog.d(
                    TAG,
                    "poToken skipped: it was minted on the VPN and playback is directa",
                    about = videoId,
                )
                return null
            }
            val token = poTokens?.getPoToken(videoId, visitorData, cookie)
            PlaybackRoute.noteToken(
                origin = if (token == null) "ninguno" else Http.playbackVia(),
                skipped = false,
                nowMs = System.currentTimeMillis(),
            )
            return token
        }

        override suspend fun close() {
            poTokens?.close()
        }
    }

    /**
     * What the player request actually carried. The first eight characters of
     * the visitor are enough to tell an anonymous mint from the signed-in one.
     */
    private val playerSessionLog = okhttp3.Interceptor { chain ->
        val request = chain.request()
        val body = request.body
        if (body == null || !request.url.encodedPath.endsWith("player")) {
            return@Interceptor chain.proceed(request)
        }
        val buffer = Buffer()
        body.writeTo(buffer)
        val preview = buffer.snapshot(minOf(buffer.size, 8192L).toInt()).utf8()
        val marker = "\"visitorData\":\""
        val at = preview.indexOf(marker)
        val prefix = if (at < 0) {
            "none"
        } else {
            preview.substring(at + marker.length).take(8).takeWhile { it != '"' }
        }
        val cookie = request.header("Cookie")
        TrackLog.d(
            TAG,
            "player request cookie=${if (cookie.isNullOrBlank()) "ausente" else "presente"} " +
                "visitorPrefix=$prefix",
        )
        val replay = request.newBuilder()
            .method(request.method, buffer.readByteString().toRequestBody(body.contentType()))
            .build()
        chain.proceed(replay)
    }

    // The playback engine follows the bound network (see [Http.playbackEngine]),
    // so the player request leaves by the route its URL will be fetched on.
    // Both logs ride it: ours for what the request carried, [PlayabilityLog]
    // for YouTube's own reason when it turns a client away.
    private val httpEngine = Http.playbackEngine {
        addInterceptor(playerSessionLog)
        addInterceptor(PlayabilityLog.interceptor)
    }

    private val http = HttpClient(OkHttp) {
        engine { preconfigured = httpEngine }
        install(ContentNegotiation) {
            json(Json { ignoreUnknownKeys = true; explicitNulls = false; encodeDefaults = true })
        }
        install(HttpTimeout) {
            requestTimeoutMillis = 30_000
            connectTimeoutMillis = 15_000
            socketTimeoutMillis = 20_000
        }
        expectSuccess = false
    }

    private val logger = InnerTubeLogger { event ->
        if (event.level == InnerTubeLogLevel.DEBUG && !debugLogging) return@InnerTubeLogger
        val details = if (event.details.isEmpty()) "" else event.details.entries.joinToString(prefix = " [", postfix = "]") { "${it.key}=${it.value}" }
        val line = "ITX ${event.tag}: ${event.message}$details"
        if (event.level == InnerTubeLogLevel.INFO || event.level == InnerTubeLogLevel.DEBUG) TrackLog.d(TAG, line) else TrackLog.w(TAG, line)
    }

    private val repository = object : PlayerConfigRepository {
        override val enabled: Boolean get() = prefs != null
        override val sourceUrl: String = PLAYER_CONFIG_URL
        override val defaultSourceUrl: String = PLAYER_CONFIG_URL
        override var cachedJson: String
            get() = prefs?.getString("json").orEmpty()
            set(value) { prefs?.putString("json", value) }
        override var cachedAtMs: Long
            get() = prefs?.getLong("cached_at_ms") ?: 0L
            set(value) { prefs?.putLong("cached_at_ms", value) }
        override var cachedSourceUrl: String
            get() = prefs?.getString("source_url").orEmpty()
            set(value) { prefs?.putString("source_url", value) }
        override var cachedEtag: String
            get() = prefs?.getString("etag").orEmpty()
            set(value) { prefs?.putString("etag", value) }
    }

    private val innerTube = InnerTube(http, logger = logger)
    private val remoteStore = RemotePlayerConfigStore(http, repository, logger)
    private val cipherService = YouTubeCipherService(http, remoteStore, logger)
    private val extractor = InnerTubeExtractor(
        configParser = YtConfigParserImpl(http, innerTube, remoteStore, logger),
        cipherService = cipherService,
        innerTube = innerTube,
        tokenProvider = tokenProvider,
        logger = logger,
    )

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** What each minted URL was, so its fetch can be dressed and its refusal attributed. */
    private val minted = ConcurrentHashMap<String, Extracted>()

    /** Picture URL found while minting audio, so the video can start before the audio walk finishes. */
    private val alongside = ConcurrentHashMap<String, VideoStream>()

    fun latestVideo(videoId: String): VideoStream? = alongside[videoId]

    /** Clients refused a track mid-playback, by videoId, and until when. */
    private val excluded = ConcurrentHashMap<String, ConcurrentHashMap<String, Long>>()

    /** One resolve at a time owns cookie and visitor on the shared client. */
    private val resolveGate = Mutex()

    /**
     * InnerTubeX picks one format per ask and has no bitrate ceiling of its own:
     * [maxKbps] only chooses between its smallest and best rungs, and
     * [requireM4a] asks for its best AAC-in-MP4.
     *
     * [uploaded] says [videoId] is one of the signed-in user's own uploads. That
     * changes which clients InnerTubeX will use — authenticated ones only, login
     * cookies first, no embedded fallback — see [UploadedTracks].
     *
     * [premium] says the signed-in account has YouTube Premium. For an Opus ask
     * it sends InnerTubeX down the route age-restricted tracks already take:
     * the signed-in clients first, instead of the anonymous direct ask that
     * answers everything else. Only a signed-in client is offered Premium's
     * ~256kbps Opus (itag 774); the anonymous one tops out at itag 251. The
     * ask is then [AudioQuality.HIGH] — highest bitrate wins — since AUTO's
     * scoring would happily settle for 251. Signed out, InnerTubeX ignores it.
     *
     * Signed in without Premium audio, an ordinary song is asked of the
     * signed-in WEB_REMIX first: see [signedInFirst].
     *
     * [anonymousOnly] keeps the ask to clients that can't carry the account
     * ([ACCOUNT_CLIENT_IDS]), for a second ask running beside one that may be
     * using it: see `StreamResolver`'s hedge.
     *
     * [client] names the one client to ask, past InnerTubeX's own rules for
     * which may serve this track: see [VISIONOS_CLIENT].
     *
     * @return a stream for [videoId], or null when every client InnerTubeX would
     *   try is refused or [skipClients] has ruled it out.
     * @throws com.metrolist.innertubex.extraction.StreamResolveException with a
     *   reason when InnerTubeX exhausted its catalog.
     */
    suspend fun extract(
        videoId: String,
        maxKbps: Int,
        skipClients: Set<String> = emptySet(),
        requireM4a: Boolean = false,
        uploaded: Boolean = false,
        premium: Boolean = false,
        anonymousOnly: Boolean = false,
        client: String? = null,
        onlyClient: String? = null,
        allowSabr: Boolean = false,
        sabrAttempt: Int = 0,
        holdingLock: Boolean = false,
    ): Extracted? {
        // One extract at a time owns cookie and visitor on the shared client.
        // The remembered-client and SABR retries call back in from inside the
        // lock and say so; a hedged second ask waits here rather than racing
        // the first one's session state.
        if (!holdingLock) {
            return resolveGate.withLock {
                extract(
                    videoId, maxKbps, skipClients, requireM4a, uploaded, premium,
                    anonymousOnly, client, onlyClient, allowSabr, sabrAttempt,
                    holdingLock = true,
                )
            }
        }
        if (onlyClient == null && client == null && !anonymousOnly) {
            awaitReady()
            val remembered = rememberedClient()
            if (remembered != null && remembered !in skipClients && remembered !in excludedFor(videoId)) {
                val hit = try {
                    extract(
                        videoId, maxKbps, skipClients, requireM4a, uploaded, premium,
                        onlyClient = remembered, allowSabr = allowSabr, holdingLock = true,
                    )
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    null
                }
                if (hit != null) return hit
            }
        }
        val narrowed = if (onlyClient != null && client == null) otherProfileIds(onlyClient) else emptySet()
        val excludedClients = excludedFor(videoId) + skipClients + narrowed +
            (if (anonymousOnly) ACCOUNT_CLIENT_IDS else emptySet())
        // Premium's rung is ~256kbps; a ceiling under that couldn't keep it.
        val premiumOpus = premium && !requireM4a && maxKbps >= PREMIUM_OPUS_KBPS
        // An ordinary track is minted anonymously: the signed-in visitor can
        // make googlevideo 403 the URL. Uploads and Premium use the account,
        // and so does the signed-in-first ask (see [signedInFirst]), whose
        // link is probed and learned from like any other.
        val accountPlayback = uploaded || premium
        val signedInDue = client == null && onlyClient == null && !anonymousOnly && !allowSabr &&
            signedInFirst(premiumOpus, uploaded, excludedClients)
        innerTube.cookie = if (accountPlayback || signedInDue) Innertube.cookie else null
        innerTube.visitorData = if (accountPlayback || signedInDue) {
            Innertube.ensureVisitorData()
        } else {
            Innertube.playbackVisitorData()
        }
        innerTube.locale = YouTubeLocale(gl = Innertube.currentRegion, hl = Innertube.currentLanguage)
        val visitorPrefix = innerTube.visitorData?.take(8) ?: "none"
        TrackLog.d(
            TAG,
            "player session cookie=${if (innerTube.cookie.isNullOrBlank()) "ausente" else "presente"} " +
                "visitor=${if (accountPlayback || signedInDue) "sesion" else "anonimo"} prefix=$visitorPrefix " +
                "via=${Http.playbackVia()}",
        )
        var hints = ContentHints(isUploaded = true.takeIf { uploaded })
            .withPremium(premiumOpus)
            .withStreamCapabilities(allowHls = false, allowSabr = allowSabr, allowBoundedRange = true)
        if (allowSabr) hints = hints.copy(sabrFirst = true)
        val audioQuality = when {
            requireM4a -> AudioQuality.MP4
            maxKbps <= LOW_KBPS -> AudioQuality.LOW
            premiumOpus -> AudioQuality.HIGH
            else -> AudioQuality.AUTO
        }
        suspend fun ask(askHints: ContentHints) = extractor.extract(
            videoId = videoId,
            hints = askHints,
            excludedClients = excludedClients,
            audioQuality = audioQuality,
            clientPlaybackNonce = generateClientPlaybackNonce(),
        )
        val stream = when {
            client != null -> ask(hints.copy(playbackClientOverrideId = client))
            signedInDue -> {
                val signedIn = try {
                    ask(hints.copy(playbackClientOverrideId = SIGNED_IN_CLIENT))
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    TrackLog.d(TAG, "signed-in $SIGNED_IN_CLIENT found nothing for $videoId: ${e.message}", about = videoId)
                    null
                }
                if (signedIn != null && signedIn.sabrBootstrap == null) {
                    signedIn
                } else {
                    onSignedInFirstFailed()
                    ask(hints)
                }
            }
            else -> ask(hints)
        } ?: return null
        stream.videoUrl?.takeUnless(StreamResolver::isLiveUrl)?.let { picture ->
            alongside[videoId] = VideoStream(
                videoId = videoId,
                url = picture,
                width = stream.videoWidth ?: 0,
                height = stream.videoHeight ?: 0,
                mimeType = stream.videoMimeType.orEmpty(),
                headers = stream.headers,
                heights = (stream.availableVideoHeights.orEmpty() + (stream.videoHeight ?: 0))
                    .filter { it > 0 }
                    .distinct()
                    .sortedDescending(),
                profileId = stream.profileId,
            )
        }
        val bootstrap = stream.sabrBootstrap
        val sabrFile = if (allowSabr && bootstrap != null) {
            try {
                writeSabrAudio(bootstrap)
            } catch (e: SabrNeedsFreshPlayer) {
                if (sabrAttempt >= 1) {
                    TrackLog.w(TAG, "SABR still wanted a fresh player response for $videoId")
                    null
                } else {
                    TrackLog.d(TAG, "SABR asked for a fresh player response; requesting one")
                    return extract(
                        videoId, maxKbps, skipClients, requireM4a, uploaded, premium,
                        anonymousOnly, client, onlyClient, allowSabr, sabrAttempt + 1,
                        holdingLock = true,
                    )
                }
            }
        } else {
            null
        }
        // A sabr: URL is not a file and not an HTTP request. Probing it crashes OkHttp.
        // Without [allowSabr] a SABR-only answer is no answer: null, so the
        // caller's next client or fallback gets its turn.
        val direct = stream.audioUrl?.takeIf { it.startsWith("http://") || it.startsWith("https://") }
        val url = sabrFile ?: direct ?: return null
        val mime = stream.mimeType.orEmpty()
        val headers = stream.headers.ifEmpty {
            if (url.startsWith("file:")) emptyMap() else PlayerClient.forStreamUrl(url).mediaHeaders()
        }
        val extracted = Extracted(
            videoId = videoId,
            url = url,
            kbps = (stream.bitrate ?: 0) / 1000,
            mimeType = if (stream.codecs.isNullOrBlank()) mime else "$mime; codecs=\"${stream.codecs}\"",
            loudnessDb = stream.loudnessDb,
            clientName = stream.clientName,
            profileId = stream.profileId,
            headers = headers,
        )
        if (minted.size >= MAX_REMEMBERED) minted.clear()
        minted[extracted.url] = extracted
        return extracted
    }

    /**
     * Direct googlevideo URLs for this player are refused. SABR is a different
     * transport: pull its audio to a file the player can open, instead of
     * skipping the client that offered it.
     */
    private suspend fun writeSabrAudio(bootstrap: com.metrolist.innertubex.sabr.SabrBootstrap): String? {
        val root = playerDir?.parentFile ?: return null
        val dir = File(root, "sabr").apply { mkdirs() }
        val tmp = File(dir, "${bootstrap.videoId}.part")
        val done = File(dir, "${bootstrap.videoId}.audio")
        return try {
            tmp.outputStream().use { sink ->
                SabrAudioStream(http, bootstrap).bytes().collect { chunk -> sink.write(chunk) }
            }
            if (tmp.length() < 1024) {
                tmp.delete()
                null
            } else {
                if (done.exists()) done.delete()
                tmp.renameTo(done)
                TrackLog.d(TAG, "SABR wrote ${done.length()} bytes for ${bootstrap.videoId}")
                done.toURI().toString()
            }
        } catch (e: CancellationException) {
            tmp.delete()
            throw e
        } catch (e: SabrNeedsFreshPlayer) {
            tmp.delete()
            throw e
        } catch (e: Exception) {
            tmp.delete()
            val reload = e is SabrProtocolException && e.kind == SabrFailureKind.RELOAD_PLAYER ||
                e.message?.contains("fresh player response", ignoreCase = true) == true
            if (reload) throw SabrNeedsFreshPlayer()
            TrackLog.w(TAG, "SABR fallback failed: ${e.message}")
            null
        }
    }

    /** SABR asked for another player response. The caller fetches one and tries once more. */
    private class SabrNeedsFreshPlayer : Exception()

    // ---- Signed in first ----------------------------------------------------

    /** Signed-in asks that found nothing or whose link was refused, in a row. */
    @Volatile
    private var signedInFailures = 0

    /** Until when ([MonotonicClock]) ordinary songs skip the signed-in ask. */
    @Volatile
    private var signedInPausedUntil = 0L

    /**
     * Whether to ask the signed-in [SIGNED_IN_CLIENT] before InnerTubeX's usual
     * order.
     *
     * Left alone, InnerTubeX asks for an ordinary song with the anonymous
     * clients first (VISIONOS, ANDROID_VR, iOS), which can't carry an account
     * at all, and reaches the web clients, which can, only when those fail.
     * Premium audio, uploads and explicit or age-gated tracks already go
     * signed in first; this does the same for everything else a signed-in
     * listener plays. Naming the client is the only way to ask for that:
     * InnerTubeX has no hint meaning "prefer the account".
     *
     * Not tried when the client has already been refused for this track. After
     * [SIGNED_IN_FAILURE_LIMIT] failures in a row it is paused for
     * [SIGNED_IN_PAUSE_MS]. A free account's WEB_REMIX links can be refused past
     * the first megabyte, and every track shouldn't pay a request for that.
     */
    private fun signedInFirst(premiumOpus: Boolean, uploaded: Boolean, excludedClients: Set<String>): Boolean =
        !premiumOpus && !uploaded &&
            !Innertube.cookie.isNullOrBlank() &&
            excludedClients.none(::isSignedInClient) &&
            MonotonicClock.nowMs() >= signedInPausedUntil

    private fun isSignedInClient(profileId: String): Boolean =
        profileId == SIGNED_IN_CLIENT || profileId.startsWith("${SIGNED_IN_CLIENT}__")

    /**
     * How a probe of a link from [profileId] went, so the signed-in ask learns
     * when the account's links are refused. Other clients' links say nothing about it.
     */
    fun onProbed(profileId: String, playable: Boolean) {
        if (!isSignedInClient(profileId)) return
        if (playable) signedInFailures = 0 else onSignedInFirstFailed()
    }

    private fun onSignedInFirstFailed() {
        if (++signedInFailures < SIGNED_IN_FAILURE_LIMIT) return
        signedInFailures = 0
        signedInPausedUntil = MonotonicClock.nowMs() + SIGNED_IN_PAUSE_MS
        TrackLog.w(TAG, "signed-in $SIGNED_IN_CLIENT failed $SIGNED_IN_FAILURE_LIMIT times in a row; anonymous first for a while")
    }

    /** A music video's picture: a video-only stream, and the identity its fetch has to wear. */
    class VideoStream(
        val videoId: String,
        val url: String,
        val width: Int,
        val height: Int,
        val mimeType: String,
        val headers: Map<String, String>,
        /** Every height this video is offered at, largest first — what a quality picker lists. */
        val heights: List<Int>,
        /** InnerTubeX's catalog id for the client that minted [url]; what a refusal skips. */
        val profileId: String,
    ) {
        val aspect: Float get() = if (height > 0) width.toFloat() / height else 0f
    }

    /**
     * The picture for [videoId], at most [maxHeight] tall, for the player to
     * show over its own audio — as the web player's videoDeck does. The audio
     * this resolves alongside is ignored: the main player already has its own.
     *
     * [ageRestricted] matters more for video than for audio: asked for video,
     * InnerTubeX ranks the TV, VR and iOS clients first and WEB_REMIX last, and
     * several of those front-runners can't serve an age-gated video at all, so
     * the request budget goes on `LOGIN_REQUIRED`s. Saying so drops them, puts
     * the signed-in clients first and retries a refused one with a fresh PoToken.
     *
     * [client] names the one client to ask, past InnerTubeX's own rules for
     * which clients may serve video: see [VISIONOS_CLIENT].
     *
     * @param skipClients profiles refused for this picture already.
     * @return null when InnerTubeX found no video-only stream, which for a
     *   catalogue track (a still image as its "video") is the normal answer.
     * @throws com.metrolist.innertubex.extraction.StreamResolveException with
     *   [AGE_RESTRICTED][com.metrolist.innertubex.extraction.StreamResolveException.Reason.AGE_RESTRICTED]
     *   when every client asked was turned away by the age gate.
     */
    suspend fun extractVideo(
        videoId: String,
        maxHeight: Int,
        skipClients: Set<String> = emptySet(),
        ageRestricted: Boolean = false,
        client: String? = null,
    ): VideoStream? = resolveGate.withLock {
        innerTube.cookie = Innertube.cookie
        innerTube.visitorData = Innertube.ensureVisitorData()
        innerTube.locale = YouTubeLocale(gl = Innertube.currentRegion, hl = Innertube.currentLanguage)
        val stream = extractor.extract(
            videoId = videoId,
            hints = ContentHints(
                isAgeRestricted = true.takeIf { ageRestricted },
                wantVideo = true,
                maxVideoHeight = maxHeight,
                playbackClientOverrideId = client,
            ).withStreamCapabilities(allowHls = false, allowSabr = false, allowBoundedRange = true),
            excludedClients = excludedFor(videoId) + skipClients,
            audioQuality = AudioQuality.LOW,
            clientPlaybackNonce = generateClientPlaybackNonce(),
        ) ?: return null
        // A live broadcast's video-only URL is a window that ends in seconds,
        // like its audio one; no picture beats a frozen one.
        val url = stream.videoUrl?.takeUnless(StreamResolver::isLiveUrl) ?: return null
        val width = stream.videoWidth ?: 0
        val height = stream.videoHeight ?: 0
        val mime = stream.videoMimeType.orEmpty()
        TrackLog.d(
            TAG,
            "video: ${width}x$height $mime ${stream.videoCodecs.orEmpty()} via ${stream.profileId}" +
                if (ageRestricted) " (age-restricted)" else "",
            about = videoId,
        )
        return VideoStream(
            videoId = videoId,
            url = url,
            width = width,
            height = height,
            mimeType = mime,
            headers = stream.headers,
            heights = (stream.availableVideoHeights.orEmpty() + height)
                .filter { it > 0 }
                .distinct()
                .sortedDescending(),
            profileId = stream.profileId,
        )
    }

    /**
     * A picture's URL was refused mid-playback: the same signal [onRefused]
     * acts on for audio, minus the exclusion — the picture keeps its own, so a
     * video-only refusal doesn't bench a client the audio is fine on.
     */
    fun onVideoRefused() {
        scope.launch { runCatching { cipherService.refreshAfterStreamRejection() } }
    }

    private val _sessionGeneration = MutableStateFlow(0)

    /**
     * Bumped on every sign-in and sign-out, so what's remembered against the
     * old session elsewhere (the picture's "no video here" verdicts) can tell
     * it is stale.
     */
    val sessionGeneration: StateFlow<Int> = _sessionGeneration.asStateFlow()

    /** Headers the media fetch for [url] must carry, when InnerTubeX minted it. */
    fun headersFor(url: String): Map<String, String>? = minted[url]?.headers

    /**
     * Records that googlevideo refused [url] mid-playback.
     *
     * @return the videoId it was minted for, or null when InnerTubeX did not mint it.
     */
    fun onRefused(url: String): String? {
        val refused = minted.remove(url) ?: return null
        exclude(refused.videoId, refused.profileId)
        // A refused ciphered URL is the signal the remote cipher config may be stale; it has its own cooldown.
        scope.launch { runCatching { cipherService.refreshAfterStreamRejection() } }
        return refused.videoId
    }

    /** A probe 403 means the cipher config may be stale. Awaited so the next extract uses the refresh. */
    suspend fun refreshCipher() {
        runCatching { cipherService.refreshAfterStreamRejection() }
    }

    fun exclude(videoId: String, profileId: String) {
        TrackLog.w(TAG, "InnerTubeX: $profileId refused $videoId; skipping it for this track", about = videoId)
        excluded.getOrPut(videoId) { ConcurrentHashMap() }[profileId] = MonotonicClock.nowMs() + EXCLUDE_MS
    }

    /** Drops this track's refused clients so a listener retry asks from scratch. */
    fun clearExclusions(videoId: String) {
        excluded.remove(videoId)
    }

    /** The client that last served audio on this phone, tried first next time. */
    fun rememberClient(profileId: String) {
        if (profileId.isBlank()) return
        prefs?.putString(LAST_CLIENT_KEY, profileId)
    }

    private fun rememberedClient(): String? = prefs?.getString(LAST_CLIENT_KEY)?.takeIf { it.isNotBlank() }

    private fun otherProfileIds(keep: String): Set<String> = runCatching {
        PlaybackClientCatalog.options.flatMap { option ->
            PlaybackClientCatalog.profileIds(option.manifest, false) +
                PlaybackClientCatalog.profileIds(option.manifest, true)
        }.filter { it != keep }.toSet()
    }.getOrDefault(emptySet())

    fun onSessionChanged() {
        excluded.clear()
        minted.clear()
        // Another account, or none: what the last one's signed-in asks met says nothing of it.
        signedInFailures = 0
        signedInPausedUntil = 0L
        // A new cookie or visitor means a new player config and PoToken binding.
        if (prefs != null) warm(0)
        _sessionGeneration.update { it + 1 }
    }

    private fun excludedFor(videoId: String): Set<String> {
        val entries = excluded[videoId] ?: return emptySet()
        val now = MonotonicClock.nowMs()
        entries.entries.removeAll { it.value <= now }
        return entries.keys.toSet()
    }

    private const val PLAYER_CONFIG_URL =
        "https://raw.githubusercontent.com/ZemerTeam/zemer-cipher/master/library/src/main/assets/player_configs.json"
    private const val LOW_KBPS = 64
    /** Itag 774, Premium's Opus rung. */
    private const val PREMIUM_OPUS_KBPS = 256
    private const val EXCLUDE_MS = 10 * 60 * 1000L
    /**
     * The anonymous visionOS client, as the fallback for pictures and audio
     * both. For audio InnerTubeX has it in its own order, but behind the
     * signed-in clients for Premium, explicit and age-restricted asks, and
     * only for the tracks its rules allow; named, it is asked early and for
     * any track. For pictures: InnerTubeX 0.7.0
     * took music videos from it, and BitChord 1.9 to 1.10.1 played them that way;
     * from 0.7.3 InnerTubeX keeps it to audio ("legacy direct playback verified
     * for normal and explicit audio only"), unverified for video rather than
     * found broken. Named outright, InnerTubeX lets it serve video again. That
     * matters to listeners whose TVHTML5_SIMPLY, WEB_REMIX and WEB_CREATOR are
     * all refused: with SABR off, those three were the only clients left.
     */
    const val VISIONOS_CLIENT = "VISIONOS_0_1"

    /** The signed-in client an ordinary song is asked of first: YouTube Music's own web app. */
    private const val SIGNED_IN_CLIENT = "WEB_REMIX"
    private const val SIGNED_IN_FAILURE_LIMIT = 3

    /** Every client in InnerTubeX's catalog that sends the account's cookie when there is one. */
    private val ACCOUNT_CLIENT_IDS: Set<String> by lazy {
        PlaybackClientCatalog.manifests.filter { it.client.loginSupported }.mapTo(HashSet()) { it.id }
    }
    private const val SIGNED_IN_PAUSE_MS = 30 * 60 * 1000L
    private const val MAX_REMEMBERED = 64
    /** How long a tap waits for warm-up before resolving anyway. */
    private const val WARM_WAIT_MS = 8_000L
    private const val KEPT_PLAYERS = 3
    private const val LAST_CLIENT_KEY = "last_profile"
}
