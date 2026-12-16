import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import http from "node:http";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { describeItem, durationSeconds, fold, manifestFor, orderItems } from "../src/catalog.js";
import { normalizeServer } from "../src/codec.js";
import { authorizationHeader, deviceId, resetCaches } from "../src/jellyfin.js";
import { openConfig, sealConfig } from "../src/secret.js";
import { createApp, start } from "../src/server.js";

process.env.CONFIG_SECRET = "test-secret-do-not-log";

const PASSWORD = "p@ss/word ñ";
const API_KEY = "key/ñ+secret";
const HTTP_KEY = "api-key-1";
const ROOT = fileURLToPath(new URL("..", import.meta.url));

test("config round-trips through AES-256-GCM and hides the password", () => {
  const input = {
    server: "https://ada:secret@music.example.com/jellyfin/?x=1",
    username: " ada ",
    password: PASSWORD,
  };
  const token = sealConfig(input);
  const cfg = openConfig(token);
  assert.equal(cfg.server, "https://music.example.com/jellyfin");
  assert.equal(cfg.username, "ada");
  assert.equal(cfg.password, PASSWORD);
  assert.equal(cfg.apiKey, "");
  assert.equal(normalizeServer("http://127.0.0.1:8096/").server, "http://127.0.0.1:8096");
  assert.equal(openConfig("not-config"), null);
  assert.equal(openConfig(token, "other-secret"), null);

  const payload = JSON.stringify({ s: cfg.server, u: cfg.username, p: PASSWORD, k: "" });
  const legacy = Buffer.from(payload).toString("base64url");
  assert.notEqual(token, legacy);
  assertPasswordHidden(token, payload);

  const withKey = sealConfig({
    server: "https://music.example.com/jellyfin/",
    username: "ada",
    password: PASSWORD,
    apiKey: ` ${API_KEY} `,
  });
  const keyed = openConfig(withKey);
  assert.equal(keyed.apiKey, API_KEY);
  assert.equal(keyed.password, "");
  assert.equal(keyed.username, "ada");
  assertPasswordHidden(withKey, JSON.stringify({ s: keyed.server, u: "ada", p: PASSWORD, k: API_KEY }));
  assert.equal(String(withKey).includes(API_KEY), false);

  const emptyPassword = sealConfig({ server: "https://demo.jellyfin.org/stable", username: "demo", password: "" });
  assert.equal(openConfig(emptyPassword).password, "");
  assert.throws(() => sealConfig({ server: "https://music.example.com", password: PASSWORD }), /usuario o una clave de API/i);
});

test("lossless classification follows bit depth and sample rate", () => {
  assert.equal(describeItem(item("flac", { bitDepth: 16, sampleRate: 44100 })).audioQuality, "LOSSLESS");
  assert.equal(describeItem(item("flac", { bitDepth: 16, sampleRate: 48000 })).audioQuality, "LOSSLESS");
  assert.equal(describeItem(item("flac", { bitDepth: 16, sampleRate: 96000 })).audioQuality, "HI_RES_LOSSLESS");
  assert.equal(describeItem(item("flac", { bitDepth: 24, sampleRate: 44100 })).audioQuality, "HI_RES_LOSSLESS");
  const alac = describeItem(item("m4a", { codec: "alac", bitDepth: 24, sampleRate: 96000 }));
  assert.equal(alac.format, "m4a");
  assert.equal(alac.codec, "alac");
  assert.equal(alac.audioQuality, "HI_RES_LOSSLESS");
  const mp3 = describeItem(item("mp3", { bitDepth: 16, sampleRate: 44100, bitrate: 128000 }));
  assert.equal(mp3.audioQuality, "HIGH");
  assert.equal(mp3.quality, "MP3 128 kbps");
  assert.equal(describeItem(item("wav", { codec: "pcm_s16le", bitDepth: 16, sampleRate: 44100 })).audioQuality, "LOSSLESS");
  assert.equal(describeItem(item("aiff", { bitDepth: 24, sampleRate: 96000 })).audioQuality, "HI_RES_LOSSLESS");
  assert.equal(durationSeconds(3254508839), 325);
  assert.equal(fold("José Canción"), "jose cancion");
  assert.deepEqual(manifestFor(), {
    id: "org.jellyfin.flac",
    name: "Jellyfin FLAC",
    version: "1.0.0",
    resources: ["search", "stream"],
  });
});

test("exact title and artist matches stay in front of better-sorted audio", () => {
  const ordered = orderItems(
    [
      item("mp3", { id: "other", name: "Canción", artists: ["Otra"], bitrate: 320000 }),
      item("flac", { id: "cd", name: "Canción", artists: ["José González"], albumArtist: "José González", bitDepth: 16, sampleRate: 44100 }),
      item("flac", { id: "hi", name: "Cancion", artists: ["Jose"], bitDepth: 24, sampleRate: 96000 }),
      item("flac", { id: "rest", name: "Otra", artists: ["José"], bitDepth: 16, sampleRate: 44100 }),
    ],
    { title: "Canción", artist: "José", q: "ignored" },
  );
  assert.deepEqual(ordered.map((row) => row.Id), ["hi", "cd", "rest", "other"]);
});

test("the addon contract: manifest, search, stream, and original audio without the password", async () => {
  resetCaches();
  const upstream = await fakeJellyfin();
  const app = await listen(createApp());
  try {
    const token = sealConfig({
      server: `${upstream.origin}/jellyfin`,
      username: "ada",
      password: PASSWORD,
    });
    const payload = JSON.stringify({ s: `${upstream.origin}/jellyfin`, u: "ada", p: PASSWORD, k: "" });
    assertPasswordHidden(token, payload);
    const base = `${app.origin}/${token}`;
    const cfg = openConfig(token);

    const manifest = await getJson(`${base}/manifest.json`);
    assert.equal(manifest.status, 200);
    assert.equal(acceptedByTestButton(manifest.body), true);
    assert.equal(manifest.body.id, "org.jellyfin.flac");
    assert.equal(manifest.body.name, "Jellyfin FLAC");
    assert.equal(manifest.body.version, "1.0.0");
    assert.deepEqual(manifest.body.resources, ["search", "stream"]);
    assert.equal(manifest.body.settings, undefined);
    assert.equal(manifest.body.bitchordAuth, undefined);
    assert.equal(manifest.body.description, undefined);
    assert.equal(JSON.stringify(manifest.body).includes("p@ss"), false);
    assert.equal(manifest.headers["access-control-allow-origin"], "*");
    assert.equal(manifest.headers["cache-control"], "public, max-age=60");

    const empty = await getJson(`${base}/search?quality=LOSSLESS`);
    assert.deepEqual(empty.body, { tracks: [] });

    const search = await getJson(
      `${base}/search?quality=LOSSLESS&atmos=auto&title=${encodeURIComponent("Jag Off")}&artist=${encodeURIComponent("The New Deal")}&q=ignored`,
    );
    assert.equal(search.status, 200);
    assert.equal(search.headers["cache-control"], "public, max-age=60");
    assert.equal(search.headers["access-control-allow-origin"], "*");
    assert.equal(search.body.tracks.length, 2);
    const flac = search.body.tracks[0];
    const mp3 = search.body.tracks[1];
    assert.equal(flac.id, "song-flac");
    assert.equal(flac.title, "Jag Off");
    assert.equal(flac.artist, "The New Deal");
    assert.equal(flac.album, "Live");
    assert.equal(flac.duration, 413);
    assert.equal(flac.format, "flac");
    assert.equal(flac.audioQuality, "HI_RES_LOSSLESS");
    assert.equal(mp3.format, "mp3");
    assert.equal(mp3.audioQuality, "HIGH");
    assert.equal(mp3.audioQuality.includes("LOSSLESS"), false);
    assertCover(flac.artworkURL);
    const searches = upstream.hits.filter((hit) => hit.kind === "search");
    assert.equal(searches.length, 1);
    assert.equal(searches[0].url.searchParams.get("searchTerm"), "Jag Off");
    assert.equal(searches[0].url.searchParams.get("IncludeItemTypes"), "Audio");
    assert.equal(searches[0].url.searchParams.get("Recursive"), "true");
    assert.equal(searches[0].url.searchParams.get("Limit"), "50");
    assert.equal(searches[0].url.searchParams.get("Fields"), "MediaSources,MediaStreams");
    assert.equal(searches[0].url.searchParams.get("quality"), null);
    assert.equal(searches[0].url.pathname, "/jellyfin/Users/user-1/Items");
    assertAuth(searches[0], cfg, "access-token-1");

    const again = await getJson(`${base}/search?title=${encodeURIComponent("Jag Off")}`);
    assert.equal(again.body.tracks[0].id, flac.id);
    assert.equal(upstream.hits.filter((hit) => hit.kind === "search").length, 1);

    const stream = await getJson(`${base}/stream/${encodeURIComponent(flac.id)}?quality=LOSSLESS`);
    assert.equal(stream.status, 200);
    assert.equal(stream.body.codec, "flac");
    assert.equal(stream.body.container, "flac");
    assert.equal(stream.body.format, "flac");
    assert.equal(stream.body.sampleRate, 96000);
    assert.equal(stream.body.bitDepth, 24);
    assert.equal(stream.body.bitrate, 2100000);
    assert.equal(stream.body.encrypted, false);
    assert.equal(stream.body.audioQuality, "HI_RES_LOSSLESS");
    assert.equal(stream.body.quality.includes("24-bit"), true);
    assert.equal(stream.headers["cache-control"], "no-store");
    assertAudio(stream.body.url, flac.id);
    assertPasswordHidden(stream.body.url, payload);
    assertPasswordHidden(flac.artworkURL, payload);
    assert.ok(upstream.hits.some((hit) => hit.kind === "item" && hit.url.pathname.endsWith("/Items/song-flac")));
    assert.equal(
      upstream.hits.find((hit) => hit.kind === "item").url.searchParams.get("Fields"),
      "MediaSources",
    );

    const stillOriginal = await getJson(`${base}/stream/${flac.id}?quality=HIGH`);
    assert.equal(stillOriginal.body.codec, "flac");
    assert.equal(stillOriginal.body.audioQuality, "HI_RES_LOSSLESS");
    assertAudio(stillOriginal.body.url, flac.id);

    const lossy = await getJson(`${base}/stream/${mp3.id}?quality=HIGH`);
    assert.equal(lossy.body.codec, "mp3");
    assert.equal(lossy.body.format, "mp3");
    assert.equal(lossy.body.audioQuality, "HIGH");
    assert.equal(lossy.body.quality, "MP3 320 kbps");
    assert.equal(lossy.body.bitDepth, 16);
    assert.equal(lossy.body.sampleRate, 44100);
    assert.equal(lossy.body.bitrate, 320000);
    assert.equal(/lossless|flac|16-bit/i.test(`${lossy.body.quality} ${lossy.body.audioQuality}`), false);
    assertAudio(lossy.body.url, mp3.id);

    const missing = await getJson(`${base}/stream/missing`);
    assert.equal(missing.status, 404);
    assert.equal(missing.body.error, "Canción no encontrada");

    const denied = await getJson(`${base}/search?q=denied`);
    assert.equal(denied.status, 401);
    assert.equal(denied.body.error, "Usuario o contraseña incorrectos");
    assert.equal(denied.headers["www-authenticate"], undefined);
    assert.equal(JSON.stringify(denied.body).includes(PASSWORD), false);
  } finally {
    app.server.close();
    upstream.server.close();
  }
});

test("a 401 is authenticated once more and the same API key selects the named user", async () => {
  resetCaches();
  const stale = await fakeJellyfin({ staleOnce: true });
  const app = await listen(createApp());
  try {
    const token = sealConfig({ server: stale.origin, username: "ada", password: PASSWORD });
    const search = await getJson(`${app.origin}/${token}/search?q=music`);
    assert.equal(search.status, 200);
    assert.equal(search.body.tracks[0].format, "flac");
    assert.equal(stale.hits.filter((hit) => hit.kind === "auth").length, 2);
    assert.equal(stale.hits.filter((hit) => hit.kind === "search").length, 2);
    assert.equal(search.body.tracks[0].artworkURL.includes("api_key=fresh"), true);
  } finally {
    app.server.close();
    stale.server.close();
  }

  resetCaches();
  const keyed = await fakeJellyfin();
  const keyedApp = await listen(createApp());
  try {
    const named = await postConfigure(keyedApp, {
      server: keyed.origin,
      username: "ada",
      password: PASSWORD,
      apiKey: HTTP_KEY,
    });
    assert.equal(named.status, 200);
    const cfg = openConfig(new URL(named.body.manifestUrl).pathname.split("/").filter(Boolean)[0]);
    assert.equal(cfg.password, "");
    assert.equal(cfg.apiKey, HTTP_KEY);
    const views = keyed.hits.filter((hit) => hit.kind === "views");
    assert.equal(views.at(-1).url.pathname, "/Users/user-ada/Views");
    assert.equal(named.body.manifestUrl.includes(PASSWORD), false);
    assert.equal(named.body.manifestUrl.includes(HTTP_KEY), false);

    const admin = await postConfigure(keyedApp, { server: keyed.origin, apiKey: HTTP_KEY });
    assert.equal(admin.status, 200);
    const adminViews = keyed.hits.filter((hit) => hit.kind === "views");
    assert.equal(adminViews.at(-1).url.pathname, "/Users/user-root/Views");

    const unknown = await postConfigure(keyedApp, { server: keyed.origin, apiKey: HTTP_KEY, username: "nadie" });
    assert.equal(unknown.status, 404);
    assert.equal(unknown.body.error, "No se encontró ese usuario");

    const badKey = await postConfigure(keyedApp, { server: keyed.origin, apiKey: "nope" });
    assert.equal(badKey.status, 401);
    assert.equal(badKey.body.error, "Clave de API incorrecta");
    assert.equal(JSON.stringify(badKey.body).includes("nope"), false);
  } finally {
    keyedApp.server.close();
    keyed.server.close();
  }
});

test("configure returns only ciphertext, and logs omit the URL", async () => {
  resetCaches();
  const upstream = await fakeJellyfin();
  const lines = [];
  const original = console.log;
  console.log = (...args) => lines.push(args.join(" "));
  const app = await listen(createApp());
  try {
    const posted = await postConfigure(app, {
      server: `${upstream.origin}/jellyfin/`,
      username: "ada",
      password: PASSWORD,
    });
    assert.equal(posted.status, 200);
    assert.equal(posted.headers["access-control-allow-origin"], "*");
    assert.equal(posted.headers["cache-control"], "no-store");
    const manifestUrl = new URL(posted.body.manifestUrl);
    const token = manifestUrl.pathname.split("/").filter(Boolean)[0];
    const payload = JSON.stringify({ s: `${upstream.origin}/jellyfin`, u: "ada", p: PASSWORD, k: "" });
    assert.equal(manifestUrl.pathname.endsWith("/manifest.json"), true);
    assertPasswordHidden(posted.body.manifestUrl, payload);
    assertPasswordHidden(token, payload);
    assert.equal(JSON.stringify(posted.body).includes(PASSWORD), false);
    const opened = openConfig(token);
    assert.equal(opened.server, `${upstream.origin}/jellyfin`);
    assert.equal(opened.password, PASSWORD);
    assert.equal(upstream.hits.some((hit) => hit.kind === "auth"), true);
    assert.equal(upstream.hits.some((hit) => hit.kind === "views"), true);

    const legacy = Buffer.from(payload).toString("base64url");
    const rejected = await getJson(`${app.origin}/${legacy}/manifest.json`);
    assert.equal(rejected.status, 400);

    const preflight = await fetch(`${app.origin}/${token}/search`, { method: "OPTIONS" });
    assert.equal(preflight.status, 204);
    assert.match(preflight.headers.get("access-control-allow-methods"), /POST/);
    assert.equal(preflight.headers.get("access-control-allow-origin"), "*");

    const health = await getJson(`${app.origin}/health`);
    assert.equal(health.status, 200);
    assert.deepEqual(health.body, { ok: true });
    const healthz = await getJson(`${app.origin}/healthz`);
    assert.deepEqual(healthz.body, { ok: true });

    const logged = lines.join("\n");
    assert.match(logged, /POST \/configure/);
    assert.match(logged, /GET \/manifest\.json/);
    assert.equal(logged.includes(PASSWORD), false);
    assert.equal(logged.includes(token), false);
    assert.equal(logged.includes(posted.body.manifestUrl), false);
    assert.equal(logged.includes(upstream.origin), false);

    const wrong = await postConfigure(app, { server: upstream.origin, username: "ada", password: "nope" });
    assert.equal(wrong.status, 401);
    assert.equal(wrong.body.error, "Usuario o contraseña incorrectos");
    assert.equal(JSON.stringify(wrong.body).includes("nope"), false);
    assert.equal(JSON.stringify(wrong.body).includes(PASSWORD), false);

    const quiet = await fakeJellyfin({ music: false });
    const noMusic = await postConfigure(app, { server: quiet.origin, username: "ada", password: PASSWORD });
    assert.equal(noMusic.status, 400);
    assert.equal(noMusic.body.error, "No hay biblioteca de música");
    quiet.server.close();

    const down = await postConfigure(app, { server: "http://127.0.0.1:9", username: "ada", password: PASSWORD });
    assert.equal(down.status, 502);
    assert.equal(down.body.error, "El servidor Jellyfin no responde");
    assert.equal(JSON.stringify(down.body).includes(PASSWORD), false);

    const broken = await fetch(`${app.origin}/configure`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: "{",
    });
    assert.equal(broken.status, 400);
    assert.equal((await broken.json()).error, "JSON inválido");
  } finally {
    console.log = original;
    app.server.close();
    upstream.server.close();
  }
});

test("configure uses PUBLIC_BASE_URL when valid and falls back when invalid", async () => {
  resetCaches();
  const previous = process.env.PUBLIC_BASE_URL;
  const upstream = await fakeJellyfin();
  const app = await listen(createApp());
  const post = () => postConfigure(app, {
    server: upstream.origin,
    username: "ada",
    password: PASSWORD,
  }, {
    "x-forwarded-proto": "https",
    "x-forwarded-host": "plavia-jellyfin-flac.onrender.com",
  });
  try {
    process.env.PUBLIC_BASE_URL = "https://addons.perezsystems.com/";
    const configured = await post();
    assert.match(configured.body.manifestUrl, /^https:\/\/addons\.perezsystems\.com\/[^/]+\/manifest\.json$/);

    process.env.PUBLIC_BASE_URL = "not a url";
    const fallback = await post();
    assert.match(fallback.body.manifestUrl, /^https:\/\/plavia-jellyfin-flac\.onrender\.com\/[^/]+\/manifest\.json$/);
  } finally {
    if (previous === undefined) delete process.env.PUBLIC_BASE_URL;
    else process.env.PUBLIC_BASE_URL = previous;
    app.server.close();
    upstream.server.close();
  }
});

test("the process does not start without CONFIG_SECRET", async () => {
  const missing = await spawnServer({ PATH: process.env.PATH });
  assert.equal(missing.code, 1);
  assert.match(missing.stderr, /CONFIG_SECRET is required/);
  assert.equal(missing.stderr.includes("test-secret"), false);

  const blank = await spawnServer({ PATH: process.env.PATH, CONFIG_SECRET: "   " });
  assert.equal(blank.code, 1);
  assert.match(blank.stderr, /CONFIG_SECRET is required/);
});

test("start() refuses a missing secret without listening", async () => {
  const previous = process.env.CONFIG_SECRET;
  delete process.env.CONFIG_SECRET;
  try {
    assert.throws(() => start(0, "127.0.0.1"), /CONFIG_SECRET is required/);
  } finally {
    process.env.CONFIG_SECRET = previous;
  }
});

test("configure page is served and an unknown path is not a manifest", async () => {
  const app = await listen(createApp());
  try {
    const page = await fetch(`${app.origin}/configure`);
    assert.equal(page.status, 200);
    const html = await page.text();
    assert.match(html, /Generar URL del complemento/);
    assert.match(html, /Clave de API/);
    const root = await fetch(`${app.origin}/`, { redirect: "manual" });
    assert.equal(root.status, 302);
    assert.equal(root.headers.get("location"), "/configure");
    const bad = await getJson(`${app.origin}/nope/manifest.json`);
    assert.equal(bad.status, 400);
  } finally {
    app.server.close();
  }
});

function item(container, { id = "id", name = "Song", artists = ["Artist"], albumArtist, codec, bitDepth, sampleRate, bitrate } = {}) {
  return {
    Id: id,
    Name: name,
    Artists: artists,
    AlbumArtist: albumArtist || artists[0],
    MediaSources: [{
      Container: container,
      MediaStreams: [{
        Type: "Audio",
        Codec: codec || container,
        BitDepth: bitDepth,
        SampleRate: sampleRate,
        BitRate: bitrate,
      }],
    }],
  };
}

function assertPasswordHidden(value, payload) {
  const text = String(value);
  assert.equal(text.includes(PASSWORD), false);
  assert.equal(text.includes(Buffer.from(PASSWORD).toString("base64")), false);
  assert.equal(text.includes(Buffer.from(PASSWORD).toString("base64url")), false);
  assert.equal(text.includes(Buffer.from(payload).toString("base64")), false);
  assert.equal(text.includes(Buffer.from(payload).toString("base64url")), false);
  const token = text.includes("://") ? new URL(text).pathname.split("/").filter(Boolean)[0] : text;
  let raw;
  try {
    raw = Buffer.from(token, "base64url");
  } catch {
    return;
  }
  assert.equal(raw.includes(Buffer.from(PASSWORD)), false);
  assert.equal(raw.includes(Buffer.from(payload)), false);
  assert.equal(raw.toString("utf8").includes(PASSWORD), false);
  assert.equal(raw.toString("utf8").includes(API_KEY), false);
}

function assertAudio(rawUrl, id) {
  const url = new URL(rawUrl);
  assert.equal(url.pathname.endsWith(`/Audio/${id}/stream`), true);
  assert.equal(url.searchParams.get("static"), "true");
  assert.equal(url.searchParams.get("api_key"), "access-token-1");
  assert.equal(url.searchParams.get("Pw"), null);
  assert.equal(url.searchParams.get("password"), null);
  assert.equal(rawUrl.includes(PASSWORD), false);
}

function assertCover(rawUrl) {
  const url = new URL(rawUrl);
  assert.equal(url.pathname.endsWith("/Items/album-1/Images/Primary"), true);
  assert.equal(url.searchParams.get("maxWidth"), "600");
  assert.equal(url.searchParams.get("api_key"), "access-token-1");
  assert.equal(rawUrl.includes(PASSWORD), false);
}

function assertAuth(hit, cfg, token) {
  assert.equal(hit.header, authorizationHeader(cfg, token));
  assert.match(hit.header, /Client="Plavia"/);
  assert.match(hit.header, /Device="PlaviaAddon"/);
  assert.match(hit.header, /Version="1.0.0"/);
  assert.match(hit.header, new RegExp(`DeviceId="${deviceId(cfg)}"`));
  assert.equal(hit.header.includes(PASSWORD), false);
  assert.equal(hit.url.toString().includes(PASSWORD), false);
}

function spawnServer(env) {
  const child = spawn(process.execPath, ["src/server.js"], { cwd: ROOT, env });
  let stderr = "";
  child.stderr.setEncoding("utf8");
  child.stderr.on("data", (chunk) => {
    stderr += chunk;
  });
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      child.kill("SIGTERM");
      reject(new Error(`server stayed up without CONFIG_SECRET\n${stderr}`));
    }, 3000);
    child.on("exit", (code) => {
      clearTimeout(timer);
      resolve({ code, stderr });
    });
  });
}

function acceptedByTestButton(manifest) {
  const looksLikeManifest = Array.isArray(manifest.resources)
    || (typeof manifest.id === "string" && (typeof manifest.name === "string" || typeof manifest.version === "string"));
  if (!looksLikeManifest) return false;
  if (Array.isArray(manifest.resources) && manifest.resources.length > 0
    && !manifest.resources.some((resource) => String(resource).toLowerCase() === "search")) {
    return false;
  }
  if (!String(manifest.id || "").trim()) return false;
  if (manifest.bitchordAuth === true || manifest.bitchordAuth === 1) return false;
  if (manifest.checkValidLossless === true) return false;
  return true;
}

async function postConfigure(app, body, headers = {}) {
  const response = await fetch(`${app.origin}/configure`, {
    method: "POST",
    headers: { "Content-Type": "application/json", Accept: "application/json", ...headers },
    body: JSON.stringify(body),
  });
  return {
    status: response.status,
    headers: Object.fromEntries(response.headers),
    body: await response.json(),
  };
}

async function getJson(url) {
  const response = await fetch(url, { headers: { Accept: "application/json", "User-Agent": "BitChord/v9" } });
  return {
    status: response.status,
    headers: Object.fromEntries(response.headers),
    body: await response.json(),
  };
}

function listen(server) {
  return new Promise((resolve) => {
    server.listen(0, "127.0.0.1", () => {
      resolve({ server, origin: `http://127.0.0.1:${server.address().port}` });
    });
  });
}

function fakeJellyfin({ music = true, staleOnce = false } = {}) {
  const hits = [];
  let authCount = 0;
  const flac = {
    Id: "song-flac",
    Name: "Jag Off",
    Artists: ["The New Deal"],
    AlbumArtist: "The New Deal",
    Album: "Live",
    AlbumId: "album-1",
    AlbumPrimaryImageTag: "cover-1",
    RunTimeTicks: 413 * 10_000_000,
    MediaSources: [{
      Container: "flac",
      MediaStreams: [
        { Type: "Audio", Codec: "flac", BitDepth: 24, SampleRate: 96000, BitRate: 2100000 },
        { Type: "Lyric" },
      ],
    }],
  };
  const mp3 = {
    Id: "song-mp3",
    Name: "Rain",
    Artists: ["Ugress"],
    AlbumArtist: "Ugress",
    Album: "EP",
    AlbumId: "album-2",
    RunTimeTicks: 243 * 10_000_000,
    MediaSources: [{
      Container: "mp3",
      MediaStreams: [
        { Type: "Audio", Codec: "mp3", BitDepth: 16, SampleRate: 44100, BitRate: 320000 },
      ],
    }],
  };
  const server = http.createServer((req, res) => {
    readBody(req).then((raw) => {
      const url = new URL(req.url, "http://127.0.0.1");
      const header = String(req.headers.authorization || "");
      const token = /Token="([^"]*)"/.exec(header)?.[1] || "";
      const kind = kindOf(url.pathname);
      hits.push({ url, header, kind, body: raw });
      if (url.searchParams.has("Pw") || url.searchParams.has("password") || url.searchParams.has("p")) {
        return json(res, 400, { Message: "password in url" });
      }
      if (kind === "auth") {
        let parsed = {};
        try {
          parsed = JSON.parse(raw || "{}");
        } catch {
          parsed = {};
        }
        if (!header.startsWith("MediaBrowser ") || header.includes("Token=") || parsed.Username !== "ada" || parsed.Pw !== PASSWORD) {
          return json(res, 401, { Message: "Invalid username or password" });
        }
        authCount += 1;
        const access = staleOnce ? (authCount === 1 ? "stale" : "fresh") : "access-token-1";
        return json(res, 200, { AccessToken: access, User: { Id: "user-1", Name: "ada", Policy: { IsAdministrator: true } } });
      }
      const allowed = token === "access-token-1" || token === "fresh" || token === HTTP_KEY;
      if (!allowed || (staleOnce && token === "stale")) {
        return json(res, 401, { Message: "Access token is invalid or expired." });
      }
      if (kind === "users") {
        return json(res, 200, [
          { Name: "ada", Id: "user-ada", Policy: { IsAdministrator: false } },
          { Name: "Root", Id: "user-root", Policy: { IsAdministrator: true } },
        ]);
      }
      if (kind === "views") {
        const items = music ? [{ Name: "Music", CollectionType: "music" }] : [{ Name: "Movies", CollectionType: "movies" }];
        return json(res, 200, { Items: items });
      }
      if (kind === "search") {
        if (url.searchParams.get("searchTerm") === "denied") {
          return json(res, 401, { Message: "Access token is invalid or expired." });
        }
        return json(res, 200, { Items: [flac, mp3], TotalRecordCount: 2 });
      }
      if (kind === "item") {
        const id = url.pathname.split("/").pop();
        if (id === "missing") return json(res, 404, { Message: "not found" });
        return json(res, 200, id === mp3.Id ? mp3 : flac);
      }
      return json(res, 404, { Message: "unexpected" });
    }).catch(() => {
      res.writeHead(500);
      res.end();
    });
  });
  return new Promise((resolve) => {
    server.listen(0, "127.0.0.1", () => {
      resolve({ server, hits, origin: `http://127.0.0.1:${server.address().port}` });
    });
  });
}

function kindOf(pathname) {
  if (pathname.endsWith("/Users/AuthenticateByName")) return "auth";
  if (pathname.endsWith("/Views")) return "views";
  if (/\/Users\/[^/]+\/Items\/[^/]+$/.test(pathname)) return "item";
  if (/\/Users\/[^/]+\/Items$/.test(pathname)) return "search";
  if (pathname.endsWith("/Users")) return "users";
  return "other";
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    req.on("data", (chunk) => chunks.push(chunk));
    req.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
    req.on("error", reject);
  });
}

function json(res, status, body) {
  res.writeHead(status, { "Content-Type": "application/json" });
  res.end(JSON.stringify(body));
}
