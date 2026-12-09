import assert from "node:assert/strict";
import { writeFile } from "node:fs/promises";
import test from "node:test";

import { start } from "../src/server.js";

const live = process.env.JELLYFIN_LIVE === "1";

test("demo Jellyfin: encrypted config, search, and a real FLAC", { skip: !live }, async () => {
  process.env.CONFIG_SECRET ||= "live-test-secret";
  const server = await start(0, "127.0.0.1");
  try {
    const origin = `http://127.0.0.1:${server.address().port}`;
    const posted = await fetch(`${origin}/configure`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        server: "https://demo.jellyfin.org/stable",
        username: "demo",
        password: "",
      }),
    });
    assert.equal(posted.status, 200);
    const configureBody = await posted.json();
    const { manifestUrl } = configureBody;
    const token = new URL(manifestUrl).pathname.split("/").filter(Boolean)[0];
    const payload = JSON.stringify({
      s: "https://demo.jellyfin.org/stable",
      u: "demo",
      p: "",
      k: "",
    });
    assert.notEqual(token, Buffer.from(payload).toString("base64url"));
    assert.equal(token.includes("demo.jellyfin.org"), false);

    const base = manifestUrl.slice(0, -"/manifest.json".length);
    const manifestRes = await fetch(`${base}/manifest.json`, {
      headers: { Accept: "application/json", "User-Agent": "BitChord/v9" },
    });
    assert.equal(manifestRes.status, 200);
    assert.equal(manifestRes.headers.get("cache-control"), "public, max-age=60");
    const manifest = await manifestRes.json();
    assert.equal(manifest.id, "org.jellyfin.flac");
    assert.equal(manifest.name, "Jellyfin FLAC");
    assert.equal(manifest.version, "1.0.0");
    assert.ok(manifest.resources.map((resource) => resource.toLowerCase()).includes("search"));
    assert.ok(manifest.resources.map((resource) => resource.toLowerCase()).includes("stream"));

    const searchRes = await fetch(`${base}/search?q=${encodeURIComponent("Thraximundar")}&quality=LOSSLESS`, {
      headers: { Accept: "application/json", "User-Agent": "BitChord/v9" },
    });
    assert.equal(searchRes.status, 200);
    const search = await searchRes.json();
    const track = search.tracks.find((row) => row.format === "flac" && row.title.includes("Thraximundar"));
    assert.ok(track, "expected a FLAC row for Thraximundar");
    assert.equal(track.audioQuality, "LOSSLESS");
    assert.equal(track.artist, "Joshua Boniface");
    assert.equal(track.duration, 325);

    const streamRes = await fetch(`${base}/stream/${encodeURIComponent(track.id)}?quality=LOSSLESS`, {
      headers: { Accept: "application/json", "User-Agent": "BitChord/v9" },
    });
    assert.equal(streamRes.status, 200);
    const stream = await streamRes.json();
    assert.equal(stream.codec, "flac");
    assert.equal(stream.format, "flac");
    assert.equal(stream.bitDepth, 16);
    assert.equal(stream.sampleRate, 44100);
    assert.equal(stream.encrypted, false);
    assert.equal(new URL(stream.url).searchParams.get("static"), "true");
    assert.ok(new URL(stream.url).searchParams.get("api_key"));

    const audio = await fetch(stream.url, { headers: { Range: "bytes=0-41" } });
    assert.ok(audio.status === 200 || audio.status === 206);
    const bytes = Buffer.from(await audio.arrayBuffer());
    const magic = bytes.subarray(0, 4).toString("ascii");
    assert.equal(magic, "fLaC");
    const parsed = parseFlacStreamInfo(bytes);
    assert.equal(parsed.sampleRate, stream.sampleRate);
    assert.equal(parsed.bitDepth, stream.bitDepth);

    const artRes = await fetch(`${base}/search?q=${encodeURIComponent("Bend")}&quality=LOSSLESS`, {
      headers: { Accept: "application/json", "User-Agent": "BitChord/v9" },
    });
    const artSearch = await artRes.json();
    const withArt = artSearch.tracks.find((row) => row.artworkURL);
    assert.ok(withArt, "expected a row with album art");
    const cover = await fetch(withArt.artworkURL);
    assert.equal(cover.status, 200);
    assert.match(cover.headers.get("content-type") || "", /^image\//);
    const coverBytes = new Uint8Array(await cover.arrayBuffer());
    assert.equal(coverBytes[0], 0xff);
    assert.equal(coverBytes[1], 0xd8);

    await writeFile("/tmp/plavia-jellyfin-live.json", JSON.stringify({
      configure: configureBody,
      manifest,
      search,
      stream,
      range: {
        status: audio.status,
        contentType: audio.headers.get("content-type"),
        magic,
        fileSampleRate: parsed.sampleRate,
        fileBitDepth: parsed.bitDepth,
      },
      artwork: {
        title: withArt.title,
        artworkURL: withArt.artworkURL,
        status: cover.status,
        contentType: cover.headers.get("content-type"),
      },
    }, null, 2));
  } finally {
    server.close();
  }
});

function parseFlacStreamInfo(buf) {
  if (buf.length < 22 || buf.toString("latin1", 0, 4) !== "fLaC") return null;
  if ((buf[4] & 0x7f) !== 0) return null;
  const offset = 18;
  const sampleRate = (buf[offset] << 12) | (buf[offset + 1] << 4) | (buf[offset + 2] >> 4);
  const bitDepth = (((buf[offset + 2] & 0x01) << 4) | (buf[offset + 3] >> 4)) + 1;
  return { sampleRate, bitDepth };
}
