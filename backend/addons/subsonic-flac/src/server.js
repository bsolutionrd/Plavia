import http from "node:http";
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

import { searchQuery, manifestFor, songDetails, streamBody, toTrack } from "./catalog.js";
import { openConfig, requireSecret, sealConfig } from "./secret.js";
import { searchSongs, SubsonicError } from "./subsonic.js";

const configureHtml = readFileSync(new URL("./configure.html", import.meta.url));
const SHORT_CACHE = "public, max-age=60";

export function createApp() {
  return http.createServer((req, res) => {
    handle(req, res).catch((err) => {
      const status = Number(err.status) || (err instanceof SubsonicError ? err.status : 500);
      const message = status === 500 ? "Error interno" : err.message;
      sendJson(res, status, { error: message });
    });
  });
}

async function handle(req, res) {
  const url = new URL(req.url || "/", `http://${req.headers.host || "localhost"}`);
  const parts = url.pathname.split("/").filter(Boolean);
  logRoute(routeName(req.method, url.pathname, parts));

  if (req.method === "OPTIONS") {
    send(res, 204, "text/plain; charset=utf-8", "");
    return;
  }
  if (req.method === "POST" && url.pathname === "/configure") {
    await postConfigure(req, res);
    return;
  }
  if (req.method !== "GET" && req.method !== "HEAD") {
    sendJson(res, 405, { error: "Método no permitido" });
    return;
  }
  if (url.pathname === "/" || url.pathname === "") {
    redirect(res, "/configure");
    return;
  }
  if (url.pathname === "/configure") {
    send(res, 200, "text/html; charset=utf-8", configureHtml);
    return;
  }
  if (url.pathname === "/health" || url.pathname === "/healthz") {
    sendJson(res, 200, { ok: true });
    return;
  }

  const cfg = parts.length >= 2 ? openConfig(parts[0]) : null;
  if (parts.length === 2 && parts[1] === "manifest.json") {
    if (!cfg) return sendJson(res, 400, { error: "Configuración del complemento inválida" });
    return sendJson(res, 200, manifestFor(cfg), SHORT_CACHE);
  }
  if (parts.length === 2 && parts[1] === "search") {
    if (!cfg) return sendJson(res, 400, { error: "Configuración del complemento inválida" });
    const query = searchQuery(url.searchParams);
    if (!query) return sendJson(res, 200, { tracks: [] }, SHORT_CACHE);
    const songs = await searchSongs(cfg, query);
    const tracks = songs.map((song) => toTrack(cfg, song)).filter(Boolean);
    return sendJson(res, 200, { tracks }, SHORT_CACHE);
  }
  if (parts.length >= 3 && parts[1] === "stream") {
    if (!cfg) return sendJson(res, 400, { error: "Configuración del complemento inválida" });
    const id = decodeURIComponent(parts.slice(2).join("/"));
    if (!id) return sendJson(res, 400, { error: "Falta el id de la canción" });
    const song = await songDetails(cfg, id);
    return sendJson(res, 200, streamBody(cfg, song));
  }

  sendJson(res, 404, { error: "No encontrado" });
}

async function postConfigure(req, res) {
  const raw = await readBody(req);
  let input;
  try {
    input = JSON.parse(raw || "{}");
  } catch {
    sendJson(res, 400, { error: "JSON inválido" });
    return;
  }
  const token = sealConfig({
    server: input?.server,
    username: input?.username,
    password: input?.password,
  });
  const manifestUrl = `${publicOrigin(req)}/${token}/manifest.json`;
  sendJson(res, 200, { manifestUrl });
}

function readBody(req, limit = 32_768) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    let settled = false;
    const fail = (err) => {
      if (settled) return;
      settled = true;
      reject(err);
    };
    req.on("data", (chunk) => {
      size += chunk.length;
      if (size > limit) {
        const err = new Error("Cuerpo demasiado grande");
        err.status = 413;
        fail(err);
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => {
      if (settled) return;
      settled = true;
      resolve(Buffer.concat(chunks).toString("utf8"));
    });
    req.on("error", fail);
  });
}

function publicOrigin(req) {
  const configured = configuredPublicOrigin();
  if (configured) return configured;
  const forwarded = String(req.headers["x-forwarded-proto"] || "").split(",")[0].trim();
  const proto = forwarded === "https" ? "https" : "http";
  const host = String(req.headers["x-forwarded-host"] || req.headers.host || "localhost").split(",")[0].trim();
  return `${proto}://${host}`;
}

function configuredPublicOrigin() {
  const raw = String(process.env.PUBLIC_BASE_URL || "").trim();
  if (!raw) return null;
  try {
    const url = new URL(raw);
    if (url.protocol !== "http:" && url.protocol !== "https:") return null;
    if (url.username || url.password || url.search || url.hash) return null;
    const path = url.pathname.replace(/\/+$/, "");
    return `${url.origin}${path}`;
  } catch {
    return null;
  }
}

/** Route name only. The path segment is the encrypted config, so it stays out of the log. */
function routeName(method, pathname, parts) {
  if (pathname === "/configure") return `${method} /configure`;
  if (pathname === "/health" || pathname === "/healthz") return `${method} /health`;
  if (pathname === "/" || pathname === "") return `${method} /`;
  if (parts[1] === "manifest.json") return `${method} /manifest.json`;
  if (parts[1] === "search") return `${method} /search`;
  if (parts[1] === "stream") return `${method} /stream`;
  return `${method} /`;
}

function logRoute(line) {
  console.log(line);
}

function sendJson(res, status, body, cache = "no-store") {
  send(res, status, "application/json; charset=utf-8", JSON.stringify(body), cache);
}

function send(res, status, type, body, cache = "no-store") {
  if (res.headersSent) return;
  res.writeHead(status, {
    "Content-Type": type,
    "Cache-Control": cache,
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Methods": "GET, HEAD, POST, OPTIONS",
    "Access-Control-Allow-Headers": "Accept, Content-Type",
    "Access-Control-Max-Age": "600",
  });
  res.end(status === 204 ? undefined : body);
}

function redirect(res, location) {
  res.writeHead(302, {
    Location: location,
    "Cache-Control": "no-store",
    "Access-Control-Allow-Origin": "*",
  });
  res.end();
}

export function start(port = Number(process.env.PORT) || 8080, host = "0.0.0.0") {
  requireSecret();
  const server = createApp();
  return new Promise((resolve) => {
    server.listen(port, host, () => resolve(server));
  });
}

const isMain = process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href;
if (isMain) {
  try {
    start().then((server) => {
      console.log(`Subsonic FLAC addon listening on ${server.address().port}`);
    });
  } catch (err) {
    console.error(err.message);
    process.exit(1);
  }
}
