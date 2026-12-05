// Logique pure de la suppression de compte (sans réseau), testable à part.

/** Code d'autorisation Apple : court, base64url / points / tirets. */
const APPLE_CODE_RE = /^[A-Za-z0-9._-]{1,512}$/;

export type DeleteRequest = { appleAuthorizationCode?: string };

/**
 * Corps de la requête : `{}` ou `{ "appleAuthorizationCode": "…" }`.
 * `null` si invalide (JSON cassé, champ d'un autre type ou mal formé).
 */
export function parseBody(text: string): DeleteRequest | null {
  if (text.trim() === "") return {};
  let body: unknown;
  try {
    body = JSON.parse(text);
  } catch {
    return null;
  }
  if (typeof body !== "object" || body === null || Array.isArray(body)) {
    return null;
  }
  const code = (body as Record<string, unknown>).appleAuthorizationCode;
  if (code === undefined || code === null) return {};
  if (typeof code !== "string" || !APPLE_CODE_RE.test(code)) return null;
  return { appleAuthorizationCode: code };
}

/**
 * Identifiants Apple (`sub`) des identités liées au compte, d'après
 * `user.identities` de l'API Auth : `identity_data.sub`, sinon `id`
 * (identifiant chez le fournisseur).
 */
export function appleSubs(identities: unknown): Set<string> {
  const subs = new Set<string>();
  if (!Array.isArray(identities)) return subs;
  for (const i of identities) {
    if (typeof i !== "object" || i === null) continue;
    const r = i as Record<string, unknown>;
    if (r.provider !== "apple") continue;
    const data = r.identity_data as Record<string, unknown> | null | undefined;
    const sub = typeof data?.sub === "string" ? data.sub : r.id;
    if (typeof sub === "string" && sub !== "") subs.add(sub);
  }
  return subs;
}

/**
 * `sub` du jeton d'identité renvoyé par Apple (`/auth/token`). Le jeton
 * arrive directement d'Apple en HTTPS : sa charge utile est lue sans
 * vérifier la signature. `null` s'il est illisible.
 */
export function jwtSub(token: unknown): string | null {
  if (typeof token !== "string") return null;
  const part = token.split(".")[1];
  if (!part) return null;
  try {
    const b64 = part.replace(/-/g, "+").replace(/_/g, "/");
    const padded = b64 + "=".repeat((4 - (b64.length % 4)) % 4);
    const payload = JSON.parse(atob(padded));
    return typeof payload?.sub === "string" ? payload.sub : null;
  } catch {
    return null;
  }
}

/**
 * Clé privée Apple (.p8) lue depuis un secret : accepte les retours à la
 * ligne réels ou échappés (`\n`).
 */
export function normalizePem(raw: string): string {
  return raw.replace(/\\n/g, "\n").trim();
}
