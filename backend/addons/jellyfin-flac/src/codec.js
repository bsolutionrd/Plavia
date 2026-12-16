/**
 * Normalizes the Jellyfin server address a user typed. A trailing slash is
 * removed and a subpath is kept (`https://dominio.com/jellyfin`). Userinfo,
 * query and hash never stay on the URL that gets encrypted.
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
  url.pathname = url.pathname.replace(/\/+$/, "");
  const server = url.toString().replace(/\/+$/, "");
  return { ok: true, server };
}
