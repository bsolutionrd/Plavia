import { createHash } from "node:crypto";

const CLIENT = "Plavia";
const DEVICE = "PlaviaAddon";
const VERSION = "1.0.0";
const TIMEOUT_MS = 8_000;
const SEARCH_TTL_MS = 60_000;

const tokenCache = new Map();
const searchCache = new Map();

export class JellyfinError extends Error {
  constructor(message, status = 502, { reauth = false } = {}) {
    super(message);
    this.name = "JellyfinError";
    this.status = status;
    this.reauth = reauth;
  }
}

/** Stable device id for this server and account. The password is not part of it. */
export function deviceId(cfg) {
  const keyMaterial = cfg.apiKey
    ? createHash("sha256").update(cfg.apiKey).digest("hex")
    : "";
  return createHash("sha256")
    .update(`${cfg.server}\n${cfg.username}\n${keyMaterial}`)
    .digest("hex")
    .slice(0, 32);
}

export function authorizationHeader(cfg, token) {
  const parts = [
    `Client="${CLIENT}"`,
    `Device="${DEVICE}"`,
    `DeviceId="${deviceId(cfg)}"`,
    `Version="${VERSION}"`,
  ];
  if (token) parts.push(`Token="${token}"`);
  return `MediaBrowser ${parts.join(", ")}`;
}

export function resetCaches() {
  tokenCache.clear();
  searchCache.clear();
}

export async function probe(cfg) {
  const session = await sessionFor(cfg);
  const views = await call(cfg, `/Users/${encodeURIComponent(session.userId)}/Views`);
  const items = Array.isArray(views?.Items) ? views.Items : [];
  const music = items.some((item) => String(item?.CollectionType || "").toLowerCase() === "music");
  if (!music) throw new JellyfinError("No hay biblioteca de música", 400);
  return session;
}

export async function searchSongs(cfg, term) {
  const key = `${cacheKey(cfg)}\n${term}`;
  const now = Date.now();
  const hit = searchCache.get(key);
  if (hit && hit.expires > now) return hit.items;
  const session = await sessionFor(cfg);
  const body = await call(cfg, `/Users/${encodeURIComponent(session.userId)}/Items`, {
    query: {
      searchTerm: term,
      IncludeItemTypes: "Audio",
      Recursive: "true",
      Limit: "50",
      Fields: "MediaSources,MediaStreams",
    },
  });
  const items = Array.isArray(body?.Items) ? body.Items : [];
  if (searchCache.size > 100) searchCache.delete(searchCache.keys().next().value);
  searchCache.set(key, { items, expires: now + SEARCH_TTL_MS });
  return items;
}

export async function getItem(cfg, id) {
  const session = await sessionFor(cfg);
  return call(cfg, `/Users/${encodeURIComponent(session.userId)}/Items/${encodeURIComponent(id)}`, {
    query: { Fields: "MediaSources" },
    missing: "Canción no encontrada",
  });
}

export async function streamUrl(cfg, id) {
  const session = await sessionFor(cfg);
  const url = endpoint(cfg.server, `Audio/${id}/stream`);
  url.searchParams.set("static", "true");
  url.searchParams.set("api_key", session.token);
  refusePassword(url);
  return url.toString();
}

export async function imageUrl(cfg, itemId) {
  const session = await sessionFor(cfg);
  const url = endpoint(cfg.server, `Items/${itemId}/Images/Primary`);
  url.searchParams.set("maxWidth", "600");
  url.searchParams.set("api_key", session.token);
  refusePassword(url);
  return url.toString();
}

export function pickUser(users, username) {
  const list = Array.isArray(users) ? users : [];
  const wanted = fold(username);
  if (wanted) {
    return list.find((user) => fold(user?.Name) === wanted) || null;
  }
  return list.find((user) => user?.Policy?.IsAdministrator === true) || null;
}

async function sessionFor(cfg) {
  const key = cacheKey(cfg);
  const hit = tokenCache.get(key);
  if (hit) return hit;
  const session = cfg.apiKey ? await sessionFromKey(cfg) : await sessionFromPassword(cfg);
  tokenCache.set(key, session);
  return session;
}

async function sessionFromPassword(cfg) {
  const body = await raw(cfg, "/Users/AuthenticateByName", {
    method: "POST",
    login: true,
    body: { Username: cfg.username, Pw: cfg.password },
  });
  const token = body?.AccessToken;
  const userId = body?.User?.Id;
  if (typeof token !== "string" || !token || typeof userId !== "string" || !userId) {
    throw new JellyfinError("El servidor no contestó JSON de Jellyfin", 502);
  }
  return { token, userId };
}

async function sessionFromKey(cfg) {
  const users = await raw(cfg, "/Users", { token: cfg.apiKey });
  const user = pickUser(users, cfg.username);
  if (!user?.Id) {
    throw new JellyfinError(
      cfg.username ? "No se encontró ese usuario" : "No hay un usuario administrador",
      cfg.username ? 404 : 400,
    );
  }
  return { token: cfg.apiKey, userId: String(user.Id) };
}

async function call(cfg, path, options = {}) {
  try {
    const session = await sessionFor(cfg);
    return await raw(cfg, path, { ...options, token: session.token });
  } catch (err) {
    if (!(err instanceof JellyfinError) || err.status !== 401 || err.reauth !== true) throw err;
    tokenCache.delete(cacheKey(cfg));
    const session = await sessionFor(cfg);
    return raw(cfg, path, { ...options, token: session.token });
  }
}

async function raw(cfg, path, { method = "GET", body, token, query, login = false, missing } = {}) {
  const url = endpoint(cfg.server, path);
  if (query) {
    for (const [key, value] of Object.entries(query)) {
      if (value === undefined || value === null || value === "") continue;
      url.searchParams.set(key, String(value));
    }
  }
  refusePassword(url);
  const headers = {
    Accept: "application/json",
    Authorization: authorizationHeader(cfg, token),
    "User-Agent": "Plavia-Jellyfin/1.0",
  };
  let payload;
  if (body !== undefined) {
    headers["Content-Type"] = "application/json";
    payload = JSON.stringify(body);
  }
  let response;
  try {
    response = await fetch(url, {
      method,
      headers,
      body: payload,
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
  } catch {
    throw new JellyfinError("El servidor Jellyfin no responde", 502);
  }
  if (!response.ok) {
    await response.arrayBuffer().catch(() => {});
    if (response.status === 401 || (login && response.status === 400)) {
      throw new JellyfinError(rejected(cfg), 401, { reauth: !login });
    }
    if (response.status === 404) {
      throw new JellyfinError(missing || "No encontrado", 404);
    }
    throw new JellyfinError(`El servidor Jellyfin contestó HTTP ${response.status}`, 502);
  }
  try {
    return await response.json();
  } catch {
    throw new JellyfinError("El servidor no contestó JSON de Jellyfin", 502);
  }
}

function endpoint(server, path) {
  const base = server.endsWith("/") ? server : `${server}/`;
  return new URL(String(path || "").replace(/^\/+/, ""), base);
}

function refusePassword(url) {
  for (const key of url.searchParams.keys()) {
    const name = key.toLowerCase();
    if (name === "pw" || name === "password" || name === "p") {
      throw new JellyfinError("Error interno", 500);
    }
  }
}

function rejected(cfg) {
  return cfg.apiKey ? "Clave de API incorrecta" : "Usuario o contraseña incorrectos";
}

function cacheKey(cfg) {
  return createHash("sha256")
    .update(JSON.stringify([cfg.server, cfg.username, cfg.password, cfg.apiKey]))
    .digest("hex");
}

function fold(value) {
  return String(value ?? "")
    .normalize("NFD")
    .replace(/\p{M}+/gu, "")
    .toLowerCase()
    .trim();
}
