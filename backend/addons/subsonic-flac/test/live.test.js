import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import test from "node:test";

import { start } from "../src/server.js";

const live = process.env.SUBSONIC_LIVE === "1";
const PASSWORD = "demo";

test("demo Navidrome: encrypted config, search, and a real FLAC", { skip: !live }, async () => {
  process.env.CONFIG_SECRET ||= "live-test-secret";
  const server = await start(0, "127.0.0.1");
  try {
    const origin = `http://127.0.0.1:${server.address().port}`;
    const posted = await fetch(`${origin}/configure`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        server: "https://demo.navidrome.org",
        username: "demo",
        password: PASSWORD,
      }),
    });
    assert.equal(posted.status, 200);
    const { manifestUrl } = await posted.json();
    const token = new URL(manifestUrl).pathname.split("/").filter(Boolean)[0];
    const payload = JSON.stringify({
      s: "https://demo.navidrome.org",
      u: "demo",
      p: PASSWORD,
    });
    assert.notEqual(token, Buffer.from(payload).toString("base64url"));
    assert.equal(token.includes(PASSWORD), false);
    assert.equal(token.includes(Buffer.from(PASSWORD).toString("base64")), false);
    assert.equal(token.includes(Buffer.from(PASSWORD).toString("base64url")), false);
    assert.equal(token.includes(Buffer.from(payload).toString("base64url")), false);
    const raw = Buffer.from(token, "base64url");
    assert.equal(raw.includes(Buffer.from(PASSWORD)), false);
    assert.equal(raw.includes(Buffer.from(payload)), false);
    assert.equal(raw.includes(Buffer.from(`"p":"${PASSWORD}"`)), false);
    assert.equal(manifestUrl.includes(Buffer.from(payload).toString("base64url")), false);

    const base = manifestUrl.slice(0, -"/manifest.json".length);
    const manifestRes = await fetch(`${base}/manifest.json`, {
      headers: { Accept: "application/json", "User-Agent": "BitChord/v9" },
    });
    assert.equal(manifestRes.status, 200);
    assert.equal(manifestRes.headers.get("cache-control"), "public, max-age=60");
    const manifest = await manifestRes.json();
    assert.equal(manifest.id, "subsonic-flac:demo@demo.navidrome.org");
    assert.ok(manifest.resources.map((resource) => resource.toLowerCase()).includes("search"));

    const searchRes = await fetch(`${base}/search?q=${encodeURIComponent("Jag Off")}&quality=LOSSLESS`, {
      headers: { Accept: "application/json", "User-Agent": "BitChord/v9" },
    });
    assert.equal(searchRes.status, 200);
    const search = await searchRes.json();
    const track = search.tracks.find((row) => row.format === "flac" && row.title === "Jag Off");
    assert.ok(track, "expected a FLAC row for Jag Off");
    assert.equal(track.codec, "flac");
    assert.equal(track.audioQuality, "LOSSLESS");
    assert.equal(track.artist, "The New Deal");
    assertNoPasswordParam(track.artworkURL);

    const cover = await fetch(track.artworkURL, { headers: { "User-Agent": "BitChord/v9" } });
    assert.equal(cover.status, 200);
    const coverBytes = new Uint8Array(await cover.arrayBuffer());
    assert.ok(coverBytes[0] === 0xff && coverBytes[1] === 0xd8, "cover art should be a JPEG");

    const streamRes = await fetch(`${base}/stream/${encodeURIComponent(track.id)}?quality=LOSSLESS`, {
      headers: { Accept: "application/json", "User-Agent": "BitChord/v9" },
    });
    assert.equal(streamRes.status, 200);
    const stream = await streamRes.json();
    assert.equal(stream.codec, "flac");
    assert.equal(stream.bitDepth, 16);
    assert.equal(stream.sampleRate, 44100);
    assert.ok(stream.bitrate > 0);
    assertNoPasswordParam(stream.url);
    const audioUrl = new URL(stream.url);
    assert.equal(audioUrl.searchParams.get("format"), "raw");
    const salt = audioUrl.searchParams.get("s");
    assert.equal(audioUrl.searchParams.get("t"), createHash("md5").update(`${PASSWORD}${salt}`).digest("hex"));
    assert.equal(audioUrl.search.includes(Buffer.from(payload).toString("base64url")), false);

    const audio = await fetch(audioUrl, {
      headers: { Range: "bytes=0-15", "User-Agent": "BitChord/v9" },
    });
    assert.ok(audio.status === 200 || audio.status === 206);
    assert.match(audio.headers.get("content-type") || "", /flac/i);
    const magic = Buffer.from(await audio.arrayBuffer()).subarray(0, 4).toString("ascii");
    assert.equal(magic, "fLaC");
  } finally {
    server.close();
  }
});

function assertNoPasswordParam(rawUrl) {
  const url = new URL(rawUrl);
  assert.equal(url.searchParams.get("p"), null);
  assert.equal(url.searchParams.get("password"), null);
  assert.equal(url.search.includes(Buffer.from(PASSWORD).toString("base64")), false);
  assert.equal(url.search.includes(Buffer.from(PASSWORD).toString("base64url")), false);
  assert.equal(url.search.includes(`"p":"${PASSWORD}"`), false);
}
