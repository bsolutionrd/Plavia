/**
 * Normalizes the Subsonic server address a user typed. The password never
 * stays on this URL: userinfo, query and a trailing `/rest` are removed
 * before the value is encrypted.
 */

export function normalizeServer(input) {
  const trimmed = String(input ?? "").trim();
  if (!trimmed) return { ok: false, error: "Falta la URL del servidor" };
  let url;
  try {
    url = new URL(trimmed);
  } catch {
    return { ok: false, error: "Esa URL no es válida" };
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") {
    return { ok: false, error: "La URL tiene que empezar por http:// o https://" };
  }
  url.username = "";
  url.password = "";
  url.hash = "";
  url.search = "";
  let path = url.pathname.replace(/\/+$/, "");
  if (path.toLowerCase().endsWith("/rest")) path = path.slice(0, -"/rest".length);
  url.pathname = path;
  const server = url.toString().replace(/\/+$/, "");
  return { ok: true, server };
}
