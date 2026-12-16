import { createHash, randomBytes } from "node:crypto";

const API_VERSION = "1.16.1";
const CLIENT = "Plavia";

export class SubsonicError extends Error {
  constructor(message, status = 502) {
    super(message);
    this.status = status;
  }
}

/**
 * Subsonic token auth: `t = md5(password + salt)`, `s = salt`.
 * The password is never written into a query string.
 */
export function authParams(username, password) {
  const salt = randomBytes(8).toString("hex");
  const token = createHash("md5").update(String(password) + salt).digest("hex");
  return { u: username, t: token, s: salt, v: API_VERSION, c: CLIENT };
}

export function subsonicUrl(server, view, username, password, params, { json = false } = {}) {
  const url = new URL(`${server}/rest/${view}`);
  const query = { ...authParams(username, password), ...(json ? { f: "json" } : {}), ...params };
  for (const [key, value] of Object.entries(query)) {
    if (value === undefined || value === null || value === "") continue;
    url.searchParams.set(key, String(value));
  }
  if (url.searchParams.has("p") || url.searchParams.has("password")) {
    throw new Error("Refusing to put a password on a Subsonic URL");
  }
  return url.toString();
}

export function streamUrl(cfg, id) {
  return subsonicUrl(cfg.server, "stream.view", cfg.username, cfg.password, {
    id,
    format: "raw",
  });
}

export function coverUrl(cfg, id) {
  return subsonicUrl(cfg.server, "getCoverArt.view", cfg.username, cfg.password, {
    id,
    size: 600,
  });
}

export async function subsonicCall(cfg, view, params) {
  const url = subsonicUrl(cfg.server, view, cfg.username, cfg.password, params, { json: true });
  let response;
  try {
    response = await fetch(url, {
      headers: {
        Accept: "application/json",
        "User-Agent": "Plavia-Subsonic/1.0",
      },
      signal: AbortSignal.timeout(12_000),
    });
  } catch {
    throw new SubsonicError("No se pudo conectar con el servidor Subsonic", 502);
  }
  if (!response.ok) {
    throw new SubsonicError(`El servidor Subsonic contestó HTTP ${response.status}`, response.status === 401 ? 401 : 502);
  }
  let body;
  try {
    body = await response.json();
  } catch {
    throw new SubsonicError("El servidor no contestó JSON de Subsonic", 502);
  }
  const envelope = body?.["subsonic-response"];
  if (!envelope) throw new SubsonicError("La respuesta no es de la API Subsonic", 502);
  if (envelope.status === "failed") {
    const code = Number(envelope.error?.code);
    const message = envelope.error?.message || "La petición a Subsonic falló";
    const status = code === 40 || code === 50 ? 401 : code === 70 ? 404 : 502;
    throw new SubsonicError(message, status);
  }
  return envelope;
}

export function asList(value) {
  if (value == null) return [];
  return Array.isArray(value) ? value : [value];
}

export async function searchSongs(cfg, query) {
  const envelope = await subsonicCall(cfg, "search3.view", {
    query,
    songCount: 40,
    artistCount: 0,
    albumCount: 0,
  });
  return asList(envelope.searchResult3?.song);
}

export async function getSong(cfg, id) {
  const envelope = await subsonicCall(cfg, "getSong.view", { id });
  return envelope.song ?? null;
}

export async function getAlbum(cfg, id) {
  const envelope = await subsonicCall(cfg, "getAlbum.view", { id });
  return envelope.album ?? null;
}
