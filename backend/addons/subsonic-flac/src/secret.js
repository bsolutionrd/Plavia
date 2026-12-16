import { createCipheriv, createDecipheriv, createHash, randomBytes } from "node:crypto";

import { normalizeServer } from "./codec.js";

const IV_BYTES = 12;
const TAG_BYTES = 16;

/**
 * AES-256-GCM over `{ s, u, p }`. The key is SHA-256 of CONFIG_SECRET, so a
 * generated Render secret of any length is a valid key. The URL carries only
 * base64url(iv || ciphertext || tag).
 */
export function sealConfig({ server, username, password }, secret = process.env.CONFIG_SECRET) {
  const norm = normalizeServer(server);
  if (!norm.ok) throw httpError(400, norm.error);
  const user = String(username ?? "").trim();
  if (!user) throw httpError(400, "Falta el usuario");
  const payload = JSON.stringify({ s: norm.server, u: user, p: String(password ?? "") });
  const iv = randomBytes(IV_BYTES);
  const cipher = createCipheriv("aes-256-gcm", aesKey(secret), iv);
  const ciphertext = Buffer.concat([cipher.update(payload, "utf8"), cipher.final()]);
  const tag = cipher.getAuthTag();
  return Buffer.concat([iv, ciphertext, tag]).toString("base64url");
}

export function openConfig(token, secret = process.env.CONFIG_SECRET) {
  if (!token || typeof token !== "string" || token.length > 16_384) return null;
  let buf;
  try {
    buf = Buffer.from(token, "base64url");
  } catch {
    return null;
  }
  if (buf.length < IV_BYTES + TAG_BYTES + 2) return null;
  const iv = buf.subarray(0, IV_BYTES);
  const tag = buf.subarray(buf.length - TAG_BYTES);
  const ciphertext = buf.subarray(IV_BYTES, buf.length - TAG_BYTES);
  try {
    const decipher = createDecipheriv("aes-256-gcm", aesKey(secret), iv);
    decipher.setAuthTag(tag);
    const json = Buffer.concat([decipher.update(ciphertext), decipher.final()]).toString("utf8");
    const obj = JSON.parse(json);
    if (!obj || typeof obj.s !== "string" || typeof obj.u !== "string" || typeof obj.p !== "string") return null;
    if (!obj.u.trim()) return null;
    const norm = normalizeServer(obj.s);
    if (!norm.ok) return null;
    return { server: norm.server, username: obj.u.trim(), password: obj.p };
  } catch {
    return null;
  }
}

export function requireSecret(secret = process.env.CONFIG_SECRET) {
  if (typeof secret !== "string" || secret.trim() === "") {
    throw httpError(500, "CONFIG_SECRET is required");
  }
  return secret;
}

function aesKey(secret) {
  return createHash("sha256").update(requireSecret(secret)).digest();
}

function httpError(status, message) {
  const err = new Error(message);
  err.status = status;
  return err;
}
