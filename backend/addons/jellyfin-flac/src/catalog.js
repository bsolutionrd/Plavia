import { getItem, imageUrl, JellyfinError, searchSongs, streamUrl } from "./jellyfin.js";

const LOSSLESS = new Set(["flac", "alac", "wav", "wave", "aiff", "aif", "aifc"]);

const MIME = {
  flac: "audio/flac",
  mp3: "audio/mpeg",
  alac: "audio/mp4",
  m4a: "audio/mp4",
  mp4: "audio/mp4",
  aac: "audio/aac",
  wav: "audio/wav",
  wave: "audio/wav",
  aiff: "audio/aiff",
  aif: "audio/aiff",
  ogg: "audio/ogg",
  opus: "audio/ogg",
};

const QUALITY_RANK = { HI_RES_LOSSLESS: 3, LOSSLESS: 2, HIGH: 1, LOW: 0 };

/**
 * What Plavia reads to decide lossless. `codec` is the field AddonSource
 * trusts first; `audioQuality` is what a search row is ranked on. A lossy
 * file must not carry LOSSLESS in that field.
 *
 * `quality` on the request is accepted and does not change the file. Jellyfin
 * is always asked for the original (`static=true`), the same way Subsonic is
 * always asked for `format=raw`.
 */
export function describeItem(item) {
  const { source, audio } = audioOf(item);
  const container = String(source?.Container || "").trim().toLowerCase();
  const codec = String(audio?.Codec || "").trim().toLowerCase();
  const format = container || codec || "unknown";
  const codecName = codec || format;
  const lossless = LOSSLESS.has(format) || LOSSLESS.has(codecName) || codecName.startsWith("pcm");
  const bitDepth = positiveInt(audio?.BitDepth);
  const sampleRate = sampleRateHz(audio?.SampleRate);
  const bitrate = positiveInt(audio?.BitRate ?? audio?.Bitrate ?? source?.Bitrate ?? source?.BitRate);
  const hiRes = lossless && ((bitDepth !== undefined && bitDepth > 16) || (sampleRate !== undefined && sampleRate > 48_000));
  const audioQuality = lossless ? (hiRes ? "HI_RES_LOSSLESS" : "LOSSLESS") : "HIGH";
  return {
    codec: codecName,
    format,
    lossless,
    hiRes,
    audioQuality,
    quality: qualityLabel(codecName, { lossless, bitDepth, sampleRate, bitrate }),
    bitDepth,
    sampleRate,
    bitrate,
    mime: MIME[codecName] || MIME[format],
  };
}

export function manifestFor() {
  return {
    id: "org.jellyfin.flac",
    name: "Jellyfin FLAC",
    version: "1.0.0",
    resources: ["search", "stream"],
  };
}

export async function toTrack(cfg, item) {
  if (!item?.Id || !item.Name) return null;
  const described = describeItem(item);
  const fromArtists = Array.isArray(item.Artists) ? item.Artists.map((name) => String(name || "").trim()).filter(Boolean) : [];
  const track = {
    id: String(item.Id),
    title: String(item.Name),
    artist: fromArtists.length ? fromArtists.join(", ") : String(item.AlbumArtist || ""),
    album: String(item.Album || ""),
    format: described.format,
    audioQuality: described.audioQuality,
  };
  const duration = durationSeconds(item.RunTimeTicks);
  if (duration !== undefined) track.duration = duration;
  const artId = coverId(item);
  if (artId) track.artworkURL = await imageUrl(cfg, artId);
  return track;
}

/** Album art when Jellyfin has one. An AlbumId alone is not a picture. */
function coverId(item) {
  if (item?.AlbumPrimaryImageTag && item.AlbumId) return item.AlbumId;
  if (item?.ImageTags?.Primary && item.Id) return item.Id;
  return null;
}

export function searchQuery(params) {
  const title = params.get("title")?.trim() || "";
  const artist = params.get("artist")?.trim() || "";
  const q = params.get("q")?.trim() || "";
  return { term: title || q, title, artist, q };
}

/**
 * Artist hits come first when `artist` was sent. Inside each group, exact
 * title matches come first, and inside those the better audioQuality comes
 * first. Comparison ignores case and accents.
 */
export function orderItems(items, query) {
  const needle = fold(query.title || query.q);
  const wantArtist = fold(query.artist);
  const rows = items.map((item, index) => ({ item, index }));
  const artistHit = (item) => wantArtist && artistNames(item).some((name) => namesMatch(wantArtist, fold(name)));
  const exact = (item) => Boolean(needle) && fold(item?.Name) === needle;
  rows.sort((a, b) => {
    if (wantArtist) {
      const artistDelta = Number(artistHit(b.item)) - Number(artistHit(a.item));
      if (artistDelta) return artistDelta;
    }
    const exactDelta = Number(exact(b.item)) - Number(exact(a.item));
    if (exactDelta) return exactDelta;
    const qualityDelta = rankOf(b.item) - rankOf(a.item);
    if (qualityDelta) return qualityDelta;
    return a.index - b.index;
  });
  return rows.map((row) => row.item);
}

export async function songDetails(cfg, id) {
  const item = await getItem(cfg, id);
  if (!item?.Id) throw new JellyfinError("Canción no encontrada", 404);
  return item;
}

export async function streamBody(cfg, item) {
  const described = describeItem(item);
  const body = {
    url: await streamUrl(cfg, item.Id),
    format: described.format,
    quality: described.quality,
    audioQuality: described.audioQuality,
    codec: described.codec,
    container: described.format,
    encrypted: false,
  };
  if (described.mime) body.mimeType = described.mime;
  if (described.sampleRate !== undefined) body.sampleRate = described.sampleRate;
  if (described.bitDepth !== undefined) body.bitDepth = described.bitDepth;
  if (described.bitrate !== undefined) body.bitrate = described.bitrate;
  return body;
}

export function durationSeconds(ticks) {
  const n = Number(ticks);
  if (!Number.isFinite(n) || n <= 0) return undefined;
  return Math.round(n / 10_000_000);
}

export function fold(value) {
  return String(value ?? "")
    .normalize("NFD")
    .replace(/\p{M}+/gu, "")
    .toLowerCase()
    .replace(/\s+/g, " ")
    .trim();
}

export async function tracksFor(cfg, query) {
  const items = orderItems(await searchSongs(cfg, query.term), query);
  const tracks = [];
  for (const item of items) {
    const track = await toTrack(cfg, item);
    if (!track) continue;
    tracks.push(track);
  }
  return tracks;
}

function rankOf(item) {
  return QUALITY_RANK[describeItem(item).audioQuality] || 0;
}

function audioOf(item) {
  const source = Array.isArray(item?.MediaSources) ? item.MediaSources[0] : null;
  const nested = Array.isArray(source?.MediaStreams) ? source.MediaStreams : [];
  const top = Array.isArray(item?.MediaStreams) ? item.MediaStreams : [];
  const audio = [...nested, ...top].find((stream) => String(stream?.Type || "").toLowerCase() === "audio") || null;
  return { source, audio };
}

function artistNames(item) {
  const names = [];
  if (Array.isArray(item?.Artists)) names.push(...item.Artists);
  else if (item?.Artists) names.push(item.Artists);
  if (item?.AlbumArtist) names.push(item.AlbumArtist);
  return names.map((name) => String(name || "").trim()).filter(Boolean);
}

function namesMatch(want, got) {
  if (!want || !got) return false;
  if (want === got) return true;
  const shorter = want.length < got.length ? want : got;
  if (shorter.length < 3) return false;
  return want.includes(got) || got.includes(want);
}

function qualityLabel(codec, { lossless, bitDepth, sampleRate, bitrate }) {
  const name = String(codec || "audio").toUpperCase();
  if (!lossless) {
    const kbps = bitrateKbps(bitrate);
    return kbps !== undefined ? `${name} ${kbps} kbps` : name;
  }
  const parts = [name];
  if (bitDepth !== undefined) parts.push(`${bitDepth}-bit`);
  if (sampleRate !== undefined) parts.push(`${khz(sampleRate)} kHz`);
  return parts.join(" ");
}

function bitrateKbps(bitrate) {
  if (bitrate === undefined) return undefined;
  return bitrate > 3000 ? Math.round(bitrate / 1000) : Math.round(bitrate);
}

function khz(hz) {
  const value = hz / 1000;
  return Number.isInteger(value) ? String(value) : String(Math.round(value * 10) / 10);
}

function sampleRateHz(value) {
  const n = positiveNumber(value);
  if (n === undefined) return undefined;
  return n < 1000 ? Math.round(n * 1000) : Math.round(n);
}

function positiveInt(value) {
  const n = positiveNumber(value);
  return n === undefined ? undefined : Math.round(n);
}

function positiveNumber(value) {
  const n = Number(value);
  if (!Number.isFinite(n) || n <= 0) return undefined;
  return n;
}
