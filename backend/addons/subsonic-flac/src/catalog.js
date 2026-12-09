import { asList, coverUrl, getAlbum, getSong, streamUrl, SubsonicError } from "./subsonic.js";

const LOSSLESS_BY_SUFFIX = {
  flac: "flac",
  wav: "wav",
  wave: "wav",
  aiff: "aiff",
  aif: "aiff",
  alac: "alac",
};

const LOSSY_BY_SUFFIX = {
  mp3: "mp3",
  aac: "aac",
  m4a: "m4a",
  mp4: "mp4",
  ogg: "ogg",
  oga: "ogg",
  opus: "opus",
  vorbis: "vorbis",
  webm: "webm",
};

/**
 * What Plavia reads to decide lossless. `codec: "flac"` is the field
 * AddonSource trusts first; `audioQuality: "LOSSLESS"` / `"HI_RES_LOSSLESS"`
 * is what the search row is ranked on. A lossy file must not carry those
 * words, or a 16-bit MP3 would be treated as FLAC.
 */
export function describeSong(song) {
  const suffix = String(song.suffix || "").trim().toLowerCase();
  const content = String(song.contentType || "").trim().toLowerCase();
  let codec;
  let lossless = false;
  if (content.includes("flac") || suffix === "flac") {
    codec = "flac";
    lossless = true;
  } else if (content.includes("alac") || suffix === "alac") {
    codec = "alac";
    lossless = true;
  } else if (LOSSLESS_BY_SUFFIX[suffix]) {
    codec = LOSSLESS_BY_SUFFIX[suffix];
    lossless = true;
  } else if (LOSSY_BY_SUFFIX[suffix]) {
    codec = LOSSY_BY_SUFFIX[suffix];
  } else if (content === "audio/mpeg" || content === "audio/mp3") {
    codec = "mp3";
  } else {
    codec = suffix || content.split("/").pop() || "unknown";
  }

  const bitDepth = positiveInt(song.bitDepth);
  const sampleRate = sampleRateHz(song.samplingRate);
  const bitrate = positiveInt(song.bitRate);
  const hiRes = lossless && ((bitDepth !== undefined && bitDepth > 16) || (sampleRate !== undefined && sampleRate > 48_000));
  const audioQuality = lossless ? (hiRes ? "HI_RES_LOSSLESS" : "LOSSLESS") : bitrate !== undefined && bitrate < 192 ? "LOW" : "HIGH";

  return {
    codec,
    format: suffix || codec,
    lossless,
    hiRes,
    audioQuality,
    quality: qualityLabel(codec, { lossless, bitDepth, sampleRate, bitrate }),
    bitDepth,
    sampleRate,
    bitrate,
    mime: song.contentType || undefined,
  };
}

export function manifestFor(cfg) {
  let host = "";
  try {
    host = new URL(cfg.server).host;
  } catch {
    host = "";
  }
  return {
    id: `subsonic-flac:${cfg.username}@${host}`,
    name: host ? `Subsonic FLAC · ${host}` : "Subsonic FLAC",
    version: "1.0.0",
    resources: ["search", "stream"],
  };
}

export function toTrack(cfg, song) {
  if (!song?.id || !song.title) return null;
  const described = describeSong(song);
  const track = {
    id: String(song.id),
    title: String(song.title),
    artist: String(song.artist || song.displayArtist || ""),
    album: String(song.album || ""),
    format: described.format,
    codec: described.codec,
    audioQuality: described.audioQuality,
  };
  const duration = positiveNumber(song.duration);
  if (duration !== undefined) track.duration = duration;
  const art = song.coverArt || song.albumId;
  if (art) track.artworkURL = coverUrl(cfg, art);
  return track;
}

export function searchQuery(params) {
  const title = params.get("title")?.trim() || "";
  const artist = params.get("artist")?.trim() || "";
  const q = params.get("q")?.trim() || "";
  if (title && artist) return `${artist} ${title}`;
  if (title) return title;
  return q;
}

/**
 * getSong is the file record. getAlbum fills whatever that record left out
 * (name, cover, and the copy of the song some servers only complete there).
 */
export async function songDetails(cfg, id) {
  const song = await getSong(cfg, id);
  if (!song?.id) throw new SubsonicError("Canción no encontrada", 404);
  if (!song.albumId) return song;
  try {
    const album = await getAlbum(cfg, song.albumId);
    return mergeDetails(song, album);
  } catch (err) {
    if (err instanceof SubsonicError && err.status === 401) throw err;
    return song;
  }
}

export function mergeDetails(song, album) {
  const merged = { ...song };
  if (!album) return merged;
  if (!merged.album && album.name) merged.album = album.name;
  if (!merged.artist && album.artist) merged.artist = album.artist;
  if (!merged.coverArt && album.coverArt) merged.coverArt = album.coverArt;
  const fromAlbum = asList(album.song).find((entry) => entry && entry.id === song.id);
  if (fromAlbum) {
    for (const key of ["suffix", "contentType", "bitRate", "bitDepth", "samplingRate", "duration", "coverArt"]) {
      if (missing(merged[key]) && !missing(fromAlbum[key])) merged[key] = fromAlbum[key];
    }
  }
  return merged;
}

export function streamBody(cfg, song) {
  const described = describeSong(song);
  const body = {
    url: streamUrl(cfg, song.id),
    format: described.format,
    quality: described.quality,
    audioQuality: described.audioQuality,
    codec: described.codec,
    container: described.codec,
    encrypted: false,
  };
  if (described.mime) body.mimeType = described.mime;
  if (described.sampleRate !== undefined) body.sampleRate = described.sampleRate;
  if (described.bitDepth !== undefined) body.bitDepth = described.bitDepth;
  if (described.bitrate !== undefined) body.bitrate = described.bitrate;
  return body;
}

function qualityLabel(codec, { lossless, bitDepth, sampleRate, bitrate }) {
  const name = String(codec || "audio").toUpperCase();
  if (!lossless) {
    return bitrate !== undefined ? `${name} ${bitrate} kbps` : name;
  }
  const parts = [name];
  if (bitDepth !== undefined) parts.push(`${bitDepth}-bit`);
  if (sampleRate !== undefined) parts.push(`${khz(sampleRate)} kHz`);
  return parts.join(" ");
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

function missing(value) {
  return value == null || value === "" || value === 0;
}
