import http from "node:http";
import { pathToFileURL } from "node:url";

import { ArchiveError, manifest, searchTracks, streamFor } from "./archive.js";

const SHORT_CACHE = "public, max-age=60";

export function createApp() {
  return http.createServer((req, res) => {
    handle(req, res).catch((err) => {
      const status = Number(err.status) || (err instanceof ArchiveError ? err.status : 500);
      const message = status === 500 ? "Error interno" : err.message || "Error interno";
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
  if (req.method !== "GET" && req.method !== "HEAD") {
    sendJson(res, 405, { error: "Método no permitido" });
    return;
  }
  if (url.pathname === "/health" || url.pathname === "/healthz") {
    sendJson(res, 200, { ok: true });
    return;
  }
  if (parts.length === 1 && parts[0] === "manifest.json") {
    return sendJson(res, 200, manifest(), SHORT_CACHE);
  }
  if (parts.length === 1 && parts[0] === "search") {
    const tracks = await searchTracks({
      q: url.searchParams.get("q") || "",
      title: url.searchParams.get("title") || "",
      artist: url.searchParams.get("artist") || "",
    });
    return sendJson(res, 200, { tracks }, SHORT_CACHE);
  }
  if (parts.length >= 2 && parts[0] === "stream") {
    let id = "";
    try {
      id = decodeURIComponent(parts.slice(1).join("/"));
    } catch {
      return sendJson(res, 400, { error: "Id de pista inválido" });
    }
    if (!id) return sendJson(res, 400, { error: "Falta el id de la pista" });
    return sendJson(res, 200, await streamFor(id));
  }

  sendJson(res, 404, { error: "No encontrado" });
}

function routeName(method, pathname, parts) {
  if (pathname === "/health" || pathname === "/healthz") return `${method} /health`;
  if (parts[0] === "manifest.json") return `${method} /manifest.json`;
  if (parts[0] === "search") return `${method} /search`;
  if (parts[0] === "stream") return `${method} /stream`;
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

export function start(port = Number(process.env.PORT) || 8080, host = "0.0.0.0") {
  const server = createApp();
  return new Promise((resolve) => {
    server.listen(port, host, () => resolve(server));
  });
}

const isMain = process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href;
if (isMain) {
  start().then((server) => {
    console.log(`Internet Archive FLAC addon listening on ${server.address().port}`);
  });
}
