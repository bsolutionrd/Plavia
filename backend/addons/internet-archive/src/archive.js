const UA = "PlaviaAddon/1.0 (+https://perezsystems.com)";
const SEARCH_URL = "https://archive.org/advancedsearch.php";
const METADATA_TTL_MS = 10 * 60 * 1000;
const SEARCH_TTL_MS = 60 * 1000;
const METADATA_TIMEOUT_MS = 6_000;
const SEARCH_TIMEOUT_MS = 12_000;
const HEADER_TIMEOUT_MS = 12_000;
const MAX_IDENTIFIERS = 8;
const MAX_TRACKS = 50;

/**
 * Live Music Archive rows are indexed as mediatype:etree, not audio.
 * netlabels and opensource_audio stay on mediatype:audio. Both have to
 * be named or a Grateful Dead show never matches the etree collection.
 *
 * A show's song lives in description (the setlist) and in each file's
 * title. The item title is the concert name, so title:(dark star) alone
 * does not find the song.
 */
const FILTER =
  '(mediatype:audio OR mediatype:etree) AND format:(Flac OR "24bit Flac") AND collection:(etree OR netlabels OR opensource_audio)';

const metadataCache = createCache(METADATA_TTL_MS);
const searchCache = createCache(SEARCH_TTL_MS);
const flacCache = createCache(METADATA_TTL_MS);

export class ArchiveError extends Error {
  constructor(message, status = 502) {
    super(message);
    this.status = status;
  }
}

export function manifest() {
  return {
    id: "org.archive.flac",
    name: "Internet Archive",
    version: "1.0.0",
    resources: ["search", "stream"],
  };
}

export function escapeLucene(value) {
  return String(value)
    .replace(/\\/g, "\\\\")
    .replace(/([+\-!(){}[\]^"~*?:/&|])/g, "\\$1");
}

export function buildSearchQuery({ q = "", title = "", artist = "" } = {}) {
  const song = title.trim();
  const who = artist.trim();
  const query = q.trim();
  let clause = "";
  if (song && who) {
    const titleClause = `(title:(${escapeLucene(song)}) OR description:(${escapeLucene(song)}))`;
    clause = `${titleClause} AND creator:(${escapeLucene(who)})`;
  } else if (song) {
    clause = `(title:(${escapeLucene(song)}) OR description:(${escapeLucene(song)}))`;
  } else if (who) {
    clause = `creator:(${escapeLucene(who)})`;
  } else if (query) {
    clause = `(title:(${escapeLucene(query)}) OR creator:(${escapeLucene(query)}))`;
  }
  if (!clause) return "";
  return `${clause} AND ${FILTER}`;
}

export async function searchTracks(params) {
  const lucene = buildSearchQuery(params);
  if (!lucene) return [];
  const key = lucene;
  return searchCache.get(key, () => runSearch(lucene, rankNeedle(params)));
}

export function encodeTrackId(identifier, name) {
  return Buffer.from(`${identifier}/${name}`, "utf8").toString("base64url");
}

export function decodeTrackId(id) {
  let text = "";
  try {
    text = Buffer.from(String(id || ""), "base64url").toString("utf8");
  } catch {
    return null;
  }
  if (!text || text.includes("\0")) return null;
  const slash = text.indexOf("/");
  if (slash <= 0 || slash === text.length - 1) return null;
  const identifier = text.slice(0, slash);
  const name = text.slice(slash + 1);
  if (!identifier || identifier.includes("/") || identifier.includes("\\")) return null;
  const segments = name.split("/");
  if (segments.some((segment) => !segment || segment === "." || segment === ".." || segment.includes("\\"))) {
    return null;
  }
  return { identifier, name };
}

export function downloadUrl(identifier, name) {
  const decoded = decodeTrackId(encodeTrackId(identifier, name));
  if (!decoded || decoded.identifier !== identifier || decoded.name !== name) {
    throw new ArchiveError("Id de pista inválido", 400);
  }
  const segments = [identifier, ...name.split("/")];
  return `https://archive.org/download/${segments.map((segment) => encodeURIComponent(segment)).join("/")}`;
}

export async function streamFor(id) {
  const decoded = decodeTrackId(id);
  if (!decoded) throw new ArchiveError("Id de pista inválido", 400);
  const url = downloadUrl(decoded.identifier, decoded.name);
  const info = await flacCache.get(url, async () => {
    const parsed = await readFlacInfo(url);
    return parsed || undefined;
  });
  return {
    url,
    codec: "flac",
    format: "flac",
    sampleRate: info?.sampleRate ?? null,
    bitDepth: info?.bitDepth ?? null,
    bitrate: null,
    encrypted: false,
  };
}

export function durationSeconds(value) {
  if (value == null || value === "") return undefined;
  if (typeof value === "number") return positiveSeconds(value);
  const text = String(value).trim();
  if (!text) return undefined;
  if (/^\d+(?:\.\d+)?$/.test(text)) return positiveSeconds(Number(text));
  const parts = text.split(":");
  if (parts.length < 2 || parts.length > 3) return undefined;
  const numbers = parts.map((part) => Number(part));
  if (numbers.some((part) => !Number.isFinite(part) || part < 0)) return undefined;
  const [hours, minutes, seconds] = parts.length === 3 ? numbers : [0, numbers[0], numbers[1]];
  return positiveSeconds(hours * 3600 + minutes * 60 + seconds);
}

export function selectFlacFiles(files) {
  const flacs = (Array.isArray(files) ? files : []).filter((file) => {
    const format = String(file?.format || "");
    return (format === "Flac" || format === "24bit Flac") && file?.name;
  });
  const originals = flacs.filter((file) => file.source === "original" || (file.source !== "derivative" && !file.original));
  return originals.length ? originals : flacs;
}

export function rankTracks(tracks, needle) {
  const wanted = fold(needle);
  if (!wanted) return tracks.slice(0, MAX_TRACKS);
  const matches = [];
  const rest = [];
  for (const track of tracks) {
    if (fold(track.title).includes(wanted)) matches.push(track);
    else rest.push(track);
  }
  return matches.concat(rest).slice(0, MAX_TRACKS);
}

/**
 * STREAMINFO is the first metadata block after "fLaC".
 * bytes 0-41 are the marker, the 4-byte block header and the 34-byte block.
 * Sample rate is 20 bits and bit depth is 5 bits, starting 10 bytes into the block.
 */
export function parseFlacStreamInfo(buffer) {
  const buf = Buffer.isBuffer(buffer) ? buffer : Buffer.from(buffer || []);
  if (buf.length < 22) return null;
  if (buf.toString("latin1", 0, 4) !== "fLaC") return null;
  if ((buf[4] & 0x7f) !== 0) return null;
  const blockLength = (buf[5] << 16) | (buf[6] << 8) | buf[7];
  if (blockLength < 18) return null;
  const offset = 18;
  const sampleRate = (buf[offset] << 12) | (buf[offset + 1] << 4) | (buf[offset + 2] >> 4);
  const bitDepth = (((buf[offset + 2] & 0x01) << 4) | (buf[offset + 3] >> 4)) + 1;
  if (sampleRate <= 0 || sampleRate > 768_000) return null;
  if (bitDepth < 4 || bitDepth > 32) return null;
  return { sampleRate, bitDepth };
}

async function runSearch(lucene, needle) {
  const docs = await searchDocuments(lucene);
  const identifiers = [];
  for (const doc of docs) {
    const identifier = String(doc?.identifier || "").trim();
    if (!identifier || identifiers.includes(identifier)) continue;
    identifiers.push(identifier);
    if (identifiers.length >= MAX_IDENTIFIERS) break;
  }
  const groups = await Promise.all(identifiers.map((identifier) => tracksFor(identifier)));
  return rankTracks(groups.flat(), needle);
}

async function searchDocuments(lucene) {
  const url = new URL(SEARCH_URL);
  url.searchParams.set("q", lucene);
  url.searchParams.set("output", "json");
  url.searchParams.set("rows", "15");
  url.searchParams.append("sort[]", "downloads desc");
  for (const field of ["identifier", "title", "creator", "date"]) {
    url.searchParams.append("fl[]", field);
  }
  const body = await readJson(url, SEARCH_TIMEOUT_MS);
  const docs = body?.response?.docs;
  if (!Array.isArray(docs)) throw new ArchiveError("La respuesta de Internet Archive no es válida", 502);
  return docs;
}

async function tracksFor(identifier) {
  try {
    return await metadataCache.get(identifier, async () => {
      const body = await readJson(metadataUrl(identifier), METADATA_TIMEOUT_MS);
      return tracksFromMetadata(identifier, body);
    });
  } catch {
    return [];
  }
}

function tracksFromMetadata(identifier, body) {
  const metadata = body?.metadata || {};
  const album = asText(metadata.title);
  const metadataArtist = asText(metadata.creator);
  return selectFlacFiles(body?.files).map((file) => {
    const name = String(file.name);
    const format = String(file.format);
    const title = asText(file.title) || stripExtension(name);
    const track = {
      id: encodeTrackId(identifier, name),
      title,
      artist: asText(file.creator) || metadataArtist,
      album,
      artworkURL: `https://archive.org/services/img/${encodeURIComponent(identifier)}`,
      format: "flac",
      audioQuality: format === "24bit Flac" ? "HI_RES_LOSSLESS" : "LOSSLESS",
    };
    const duration = durationSeconds(file.length);
    if (duration !== undefined) track.duration = duration;
    return track;
  });
}

async function readFlacInfo(url) {
  try {
    const response = await fetch(url, {
      headers: {
        "User-Agent": UA,
        Accept: "audio/flac,*/*",
        Range: "bytes=0-41",
      },
      redirect: "follow",
      signal: AbortSignal.timeout(HEADER_TIMEOUT_MS),
    });
    if (response.status !== 200 && response.status !== 206) {
      await response.body?.cancel?.();
      return null;
    }
    const bytes = await readBytes(response, 42);
    return parseFlacStreamInfo(bytes);
  } catch {
    return null;
  }
}

async function readBytes(response, count) {
  const reader = response.body?.getReader?.();
  if (!reader) {
    const buffered = Buffer.from(await response.arrayBuffer());
    return buffered.subarray(0, count);
  }
  const chunks = [];
  let got = 0;
  try {
    while (got < count) {
      const { done, value } = await reader.read();
      if (done) break;
      chunks.push(Buffer.from(value));
      got += value.length;
    }
  } finally {
    await reader.cancel().catch(() => {});
  }
  return Buffer.concat(chunks).subarray(0, count);
}

async function readJson(url, timeout) {
  let response;
  try {
    response = await fetch(url, {
      headers: {
        "User-Agent": UA,
        Accept: "application/json",
      },
      redirect: "follow",
      signal: AbortSignal.timeout(timeout),
    });
  } catch (err) {
    const timedOut = err?.name === "TimeoutError" || err?.name === "AbortError";
    throw new ArchiveError(
      timedOut ? "Internet Archive no respondió a tiempo" : "No se pudo conectar con Internet Archive",
      502,
    );
  }
  if (!response.ok) {
    await response.body?.cancel?.().catch(() => {});
    const status = response.status === 429 ? 429 : 502;
    throw new ArchiveError(`Internet Archive contestó HTTP ${response.status}`, status);
  }
  try {
    return await response.json();
  } catch {
    throw new ArchiveError("Internet Archive no contestó JSON", 502);
  }
}

function metadataUrl(identifier) {
  return `https://archive.org/metadata/${encodeURIComponent(identifier)}`;
}

function rankNeedle({ q = "", title = "" } = {}) {
  return title.trim() || q.trim();
}

function stripExtension(name) {
  const base = String(name).split("/").pop() || String(name);
  return base.replace(/\.[^.]+$/, "") || base;
}

function asText(value) {
  if (Array.isArray(value)) return value.map((part) => asText(part)).filter(Boolean).join(", ");
  if (value == null) return "";
  return String(value).trim();
}

function positiveSeconds(value) {
  if (!Number.isFinite(value) || value <= 0) return undefined;
  return Math.round(value);
}

function fold(value) {
  return String(value || "")
    .normalize("NFD")
    .replace(/\p{M}+/gu, "")
    .toLowerCase();
}

function createCache(ttlMs) {
  const store = new Map();
  return {
    async get(key, load) {
      const now = Date.now();
      const hit = store.get(key);
      if (hit && hit.expires > now) return hit.value;
      const value = await load();
      if (value !== undefined) {
        if (store.size > 100) store.delete(store.keys().next().value);
        store.set(key, { value, expires: now + ttlMs });
      }
      return value;
    },
  };
}
