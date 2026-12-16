import assert from "node:assert/strict";
import test from "node:test";

import {
  buildSearchQuery,
  decodeTrackId,
  downloadUrl,
  durationSeconds,
  encodeTrackId,
  escapeLucene,
  manifest,
  parseFlacStreamInfo,
  rankTracks,
  selectFlacFiles,
} from "../src/archive.js";

test("manifest matches the addon contract", () => {
  assert.deepEqual(manifest(), {
    id: "org.archive.flac",
    name: "Internet Archive",
    version: "1.0.0",
    resources: ["search", "stream"],
  });
});

test("lucene escape keeps the archive filter and the title/artist split", () => {
  assert.equal(escapeLucene('a+b (live) "x" && y'), 'a\\+b \\(live\\) \\"x\\" \\&\\& y');
  const both = buildSearchQuery({ title: "dark star", artist: "grateful dead", q: "ignored" });
  assert.match(both, /title:\(dark star\)/);
  assert.match(both, /description:\(dark star\)/);
  assert.match(both, /creator:\(grateful dead\)/);
  assert.equal(both.includes("ignored"), false);
  assert.match(both, /mediatype:audio OR mediatype:etree/);
  assert.match(both, /format:\(Flac OR "24bit Flac"\)/);
  assert.match(both, /collection:\(etree OR netlabels OR opensource_audio\)/);
  assert.equal(buildSearchQuery({ q: "grateful dead" }).startsWith("(title:(grateful dead) OR creator:(grateful dead))"), true);
  assert.equal(buildSearchQuery({}), "");
});

test("duration accepts seconds and clock strings", () => {
  assert.equal(durationSeconds("457.14"), 457);
  assert.equal(durationSeconds("5:03"), 303);
  assert.equal(durationSeconds("1:02:03"), 3723);
  assert.equal(durationSeconds(12), 12);
  assert.equal(durationSeconds("0:00"), undefined);
  assert.equal(durationSeconds(""), undefined);
});

test("derivative FLAC is kept only when no original FLAC exists", () => {
  const mixed = selectFlacFiles([
    { name: "a.flac", format: "24bit Flac", source: "original" },
    { name: "a-16.flac", format: "Flac", source: "derivative", original: "a.flac" },
    { name: "a.mp3", format: "VBR MP3", source: "derivative", original: "a.flac" },
  ]);
  assert.deepEqual(mixed.map((file) => file.name), ["a.flac"]);

  const derivedOnly = selectFlacFiles([
    { name: "01.wav", format: "WAVE", source: "original" },
    { name: "01.flac", format: "Flac", source: "derivative", original: "01.wav" },
    { name: "01.mp3", format: "VBR MP3", source: "derivative", original: "01.wav" },
  ]);
  assert.deepEqual(derivedOnly.map((file) => file.name), ["01.flac"]);
});

test("ids round-trip and each path segment is encoded", () => {
  const name = "disco 1/José González - canción.flac";
  const id = encodeTrackId("gd1977-05-08.flac16", name);
  assert.equal(id.includes("/"), false);
  assert.equal(id.includes("+"), false);
  assert.deepEqual(decodeTrackId(id), { identifier: "gd1977-05-08.flac16", name });
  assert.equal(
    downloadUrl("gd1977-05-08.flac16", name),
    "https://archive.org/download/gd1977-05-08.flac16/disco%201/Jos%C3%A9%20Gonz%C3%A1lez%20-%20canci%C3%B3n.flac",
  );
  assert.equal(decodeTrackId(encodeTrackId("id", "../secret.flac")), null);
  assert.equal(decodeTrackId("%%%"), null);
});

test("matching titles stay in front of the rest of the album", () => {
  const tracks = [
    { title: "Loser" },
    { title: "Dark Star" },
    { title: "El Paso" },
    { title: "Dárk Star > Drums" },
  ];
  assert.deepEqual(
    rankTracks(tracks, "dark star").map((track) => track.title),
    ["Dark Star", "Dárk Star > Drums", "Loser", "El Paso"],
  );
});

test("STREAMINFO from a real 16-bit FLAC header", () => {
  const header = Buffer.from(
    "664c6143000000221200120000218c0030840ac442f000d9e5e87f06786fa7de0b7ef984536690ab7d2c",
    "hex",
  );
  assert.deepEqual(parseFlacStreamInfo(header), { sampleRate: 44100, bitDepth: 16 });
  assert.equal(parseFlacStreamInfo(Buffer.from("not flac")), null);
  const notFirst = Buffer.from(header);
  notFirst[4] = 1;
  assert.equal(parseFlacStreamInfo(notFirst), null);
});
