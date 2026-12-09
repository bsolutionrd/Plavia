import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import http from "node:http";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { normalizeServer } from "../src/codec.js";
import { openConfig, sealConfig } from "../src/secret.js";
import { createApp, start } from "../src/server.js";

process.env.CONFIG_SECRET = "test-secret-do-not-log";

const PASSWORD = "p@ss/word ñ";
const ROOT = fileURLToPath(new URL("..", import.meta.url));

test("config round-trips through AES-256-GCM and hides the password", () => {
  const input = {
    server: "https://ada:secret@music.example.com/navidrome/rest/?x=1",
    username: " ada ",
    password: PASSWORD,
  };
  const token = sealConfig(input);
  const cfg = openConfig(token);
  assert.equal(cfg.server, "https://music.example.com/navidrome");
  assert.equal(cfg.username, "ada");
  assert.equal(cfg.password, PASSWORD);
  assert.equal(normalizeServer("http://127.0.0.1:4533/").server, "http://127.0.0.1:4533");
  assert.equal(openConfig("not-config"), null);
  assert.equal(openConfig(token, "other-secret"), null);

  const payload = JSON.stringify({ s: cfg.server, u: cfg.username, p: PASSWORD });
  const legacy = Buffer.from(payload).toString("base64url");
  assert.notEqual(token, legacy);
  assertPasswordHidden(token, payload);
});

test("the addon contract: manifest, search, stream, and raw FLAC without the password", async () => {
  const upstream = await fakeSubsonic();
  const app = await listen(createApp());
  try {
    const token = sealConfig({
      server: upstream.origin,
      username: "ada",
      password: PASSWORD,
    });
    const payload = JSON.stringify({ s: upstream.origin, u: "ada", p: PASSWORD });
    assertPasswordHidden(token, payload);
    const base = `${app.origin}/${token}`;

    const manifest = await getJson(`${base}/manifest.json`);
    assert.equal(manifest.status, 200);
    assert.equal(acceptedByTestButton(manifest.body), true);
    assert.equal(manifest.body.id, `subsonic-flac:ada@${new URL(upstream.origin).host}`);
    assert.deepEqual(manifest.body.resources, ["search", "stream"]);
    assert.equal(manifest.body.settings, undefined);
    assert.equal(manifest.body.bitchordAuth, undefined);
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
    assert.equal(flac.format, "flac");
    assert.equal(flac.codec, "flac");
    assert.equal(flac.audioQuality, "HI_RES_LOSSLESS");
    assert.equal(mp3.format, "mp3");
    assert.equal(mp3.codec, "mp3");
    assert.equal(mp3.audioQuality, "HIGH");
    assert.equal(mp3.audioQuality.includes("LOSSLESS"), false);
    assertCover(flac.artworkURL);
    assert.equal(upstream.hits.filter((hit) => hit.pathname === "/rest/search3.view").length, 1);
    assert.equal(upstream.hits.at(-1).searchParams.get("query"), "The New Deal Jag Off");

    const stream = await getJson(`${base}/stream/${encodeURIComponent(flac.id)}?quality=LOSSLESS`);
    assert.equal(stream.status, 200);
    assert.equal(stream.body.codec, "flac");
    assert.equal(stream.body.container, "flac");
    assert.equal(stream.body.format, "flac");
    assert.equal(stream.body.sampleRate, 96000);
    assert.equal(stream.body.bitDepth, 24);
    assert.equal(stream.body.bitrate, 2100);
    assert.equal(stream.body.encrypted, false);
    assert.equal(stream.body.quality.includes("24-bit"), true);
    assert.equal(stream.headers["cache-control"], "no-store");
    assertAudio(stream.body.url, flac.id);
    assertPasswordHidden(stream.body.url, payload);
    assertPasswordHidden(flac.artworkURL, payload);
    assert.ok(upstream.hits.some((hit) => hit.pathname === "/rest/getSong.view" && hit.searchParams.get("id") === flac.id));
    assert.ok(upstream.hits.some((hit) => hit.pathname === "/rest/getAlbum.view" && hit.searchParams.get("id") === "album-1"));

    const lossy = await getJson(`${base}/stream/${mp3.id}?quality=HIGH`);
    assert.equal(lossy.body.codec, "mp3");
    assert.equal(lossy.body.format, "mp3");
    assert.equal(lossy.body.audioQuality, "HIGH");
    assert.equal(lossy.body.quality, "MP3 320 kbps");
    assert.equal(lossy.body.bitDepth, 16);
    assert.equal(lossy.body.sampleRate, 44100);
    assert.equal(/lossless|flac|16-bit/i.test(`${lossy.body.quality} ${lossy.body.audioQuality}`), false);
    assertAudio(lossy.body.url, mp3.id);

    const missing = await getJson(`${base}/stream/missing`);
    assert.equal(missing.status, 404);

    const denied = await getJson(`${base}/search?q=denied`);
    assert.equal(denied.status, 401);
    assert.equal(denied.headers["www-authenticate"], undefined);
  } finally {
    app.server.close();
    upstream.server.close();
  }
});

test("a one-song Subsonic payload and a song whose details live on the album", async () => {
  const upstream = await fakeSubsonic({ single: true, sparseSong: true });
  const app = await listen(createApp());
  try {
    const token = sealConfig({ server: upstream.origin, username: "ada", password: PASSWORD });
    const search = await getJson(`${app.origin}/${token}/search?q=music`);
    assert.equal(search.body.tracks.length, 1);
    assert.equal(search.body.tracks[0].format, "flac");
    assert.equal(search.body.tracks[0].codec, "flac");
    const stream = await getJson(`${app.origin}/${token}/stream/song-flac`);
    assert.equal(stream.body.bitDepth, 16);
    assert.equal(stream.body.sampleRate, 44100);
    assert.equal(stream.body.codec, "flac");
  } finally {
    app.server.close();
    upstream.server.close();
  }
});

test("configure returns only ciphertext, and logs omit the URL", async () => {
  const lines = [];
  const original = console.log;
  console.log = (...args) => lines.push(args.join(" "));
  const app = await listen(createApp());
  try {
    const posted = await fetch(`${app.origin}/configure`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Origin: "https://plavia.example" },
      body: JSON.stringify({
        server: "https://demo.navidrome.org/rest/",
        username: "ada",
        password: PASSWORD,
      }),
    });
    assert.equal(posted.status, 200);
    assert.equal(posted.headers.get("access-control-allow-origin"), "*");
    assert.equal(posted.headers.get("cache-control"), "no-store");
    const body = await posted.json();
    const manifestUrl = new URL(body.manifestUrl);
    const token = manifestUrl.pathname.split("/").filter(Boolean)[0];
    const payload = JSON.stringify({ s: "https://demo.navidrome.org", u: "ada", p: PASSWORD });
    assert.equal(manifestUrl.pathname.endsWith("/manifest.json"), true);
    assertPasswordHidden(body.manifestUrl, payload);
    assertPasswordHidden(token, payload);
    assert.equal(JSON.stringify(body).includes(PASSWORD), false);
    const opened = openConfig(token);
    assert.equal(opened.server, "https://demo.navidrome.org");
    assert.equal(opened.password, PASSWORD);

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

    const logged = lines.join("\n");
    assert.match(logged, /POST \/configure/);
    assert.match(logged, /GET \/manifest\.json/);
    assert.equal(logged.includes(PASSWORD), false);
    assert.equal(logged.includes(token), false);
    assert.equal(logged.includes(body.manifestUrl), false);
    assert.equal(logged.includes("demo.navidrome.org"), false);
  } finally {
    console.log = original;
    app.server.close();
  }
});

test("configure uses PUBLIC_BASE_URL when valid and falls back when invalid", async () => {
  const previous = process.env.PUBLIC_BASE_URL;
  const app = await listen(createApp());
  const post = () => fetch(`${app.origin}/configure`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "x-forwarded-proto": "https",
      "x-forwarded-host": "plavia-subsonic-flac.onrender.com",
    },
    body: JSON.stringify({
      server: "https://demo.navidrome.org",
      username: "ada",
      password: PASSWORD,
    }),
  });
  try {
    process.env.PUBLIC_BASE_URL = "https://addons.perezsystems.com/";
    const configured = await (await post()).json();
    assert.match(configured.manifestUrl, /^https:\/\/addons\.perezsystems\.com\/[^/]+\/manifest\.json$/);

    process.env.PUBLIC_BASE_URL = "not a url";
    const fallback = await (await post()).json();
    assert.match(fallback.manifestUrl, /^https:\/\/plavia-subsonic-flac\.onrender\.com\/[^/]+\/manifest\.json$/);
  } finally {
    if (previous === undefined) delete process.env.PUBLIC_BASE_URL;
    else process.env.PUBLIC_BASE_URL = previous;
    app.server.close();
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
    assert.match(await page.text(), /Generar URL del complemento/);
    const root = await fetch(`${app.origin}/`, { redirect: "manual" });
    assert.equal(root.status, 302);
    assert.equal(root.headers.get("location"), "/configure");
    const bad = await getJson(`${app.origin}/nope/manifest.json`);
    assert.equal(bad.status, 400);
  } finally {
    app.server.close();
  }
});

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

function assertAudio(rawUrl, id) {
  const url = new URL(rawUrl);
  assert.equal(url.pathname, "/rest/stream.view");
  assert.equal(url.searchParams.get("id"), id);
  assert.equal(url.searchParams.get("format"), "raw");
  assert.equal(url.searchParams.get("f"), null);
  assertAuth(url);
}

function assertCover(rawUrl) {
  const url = new URL(rawUrl);
  assert.equal(url.pathname, "/rest/getCoverArt.view");
  assert.equal(url.searchParams.get("id"), "cover-1");
  assertAuth(url);
}

function assertAuth(url) {
  assert.equal(url.searchParams.get("p"), null);
  assert.equal(url.searchParams.get("password"), null);
  assert.equal(url.toString().includes(PASSWORD), false);
  assert.equal(url.toString().includes("ñ"), false);
  const salt = url.searchParams.get("s");
  const token = createHash("md5").update(PASSWORD + salt).digest("hex");
  assert.equal(url.searchParams.get("t"), token);
  assert.equal(url.searchParams.get("u"), "ada");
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

function fakeSubsonic({ single = false, sparseSong = false } = {}) {
  const hits = [];
  const flac = {
    id: "song-flac",
    title: "Jag Off",
    artist: "The New Deal",
    album: "Live",
    albumId: "album-1",
    coverArt: "cover-1",
    duration: 413,
    suffix: "flac",
    contentType: "audio/flac",
    bitRate: 2100,
    bitDepth: sparseSong ? 0 : 24,
    samplingRate: sparseSong ? 0 : 96000,
  };
  const mp3 = {
    id: "song-mp3",
    title: "Rain",
    artist: "Ugress",
    album: "EP",
    albumId: "album-2",
    duration: 243,
    suffix: "mp3",
    contentType: "audio/mpeg",
    bitRate: 320,
    bitDepth: 16,
    samplingRate: 44100,
  };
  const server = http.createServer((req, res) => {
    const url = new URL(req.url, "http://127.0.0.1");
    hits.push(url);
    const salt = url.searchParams.get("s") || "";
    const expected = createHash("md5").update(PASSWORD + salt).digest("hex");
    if (url.searchParams.has("p") || url.searchParams.get("t") !== expected) {
      return json(res, { "subsonic-response": { status: "failed", error: { code: 40, message: "Wrong username or password" } } });
    }
    if (url.searchParams.get("query") === "denied") {
      return json(res, { "subsonic-response": { status: "failed", error: { code: 40, message: "Wrong username or password" } } });
    }
    if (url.pathname === "/rest/search3.view") {
      const songs = single ? flac : [flac, mp3];
      return json(res, { "subsonic-response": { status: "ok", searchResult3: { song: songs } } });
    }
    if (url.pathname === "/rest/getSong.view") {
      const id = url.searchParams.get("id");
      if (id === "missing") {
        return json(res, { "subsonic-response": { status: "failed", error: { code: 70, message: "Song not found" } } });
      }
      const song = id === mp3.id ? mp3 : flac;
      return json(res, { "subsonic-response": { status: "ok", song } });
    }
    if (url.pathname === "/rest/getAlbum.view") {
      return json(res, {
        "subsonic-response": {
          status: "ok",
          album: {
            id: "album-1",
            name: "Live",
            artist: "The New Deal",
            coverArt: "cover-album",
            song: {
              id: "song-flac",
              suffix: "flac",
              contentType: "audio/flac",
              bitRate: 850,
              bitDepth: 16,
              samplingRate: 44100,
            },
          },
        },
      });
    }
    json(res, { "subsonic-response": { status: "failed", error: { code: 0, message: "unexpected" } } });
  });
  return new Promise((resolve) => {
    server.listen(0, "127.0.0.1", () => {
      resolve({ server, hits, origin: `http://127.0.0.1:${server.address().port}` });
    });
  });
}

function json(res, body) {
  res.writeHead(200, { "Content-Type": "application/json" });
  res.end(JSON.stringify(body));
}
