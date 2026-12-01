// Logique pure du webhook RevenueCat (sans réseau), testable à part.

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Au plus ce nombre de comptes relus par événement (alias, transferts). */
export const MAX_USERS_PER_EVENT = 20;

/**
 * Comparaison à temps constant : les deux valeurs sont hachées (SHA-256,
 * longueur fixe) puis comparées octet par octet sans sortie anticipée.
 */
export async function safeEqual(a: string, b: string): Promise<boolean> {
  const enc = new TextEncoder();
  const [ha, hb] = await Promise.all([
    crypto.subtle.digest("SHA-256", enc.encode(a)),
    crypto.subtle.digest("SHA-256", enc.encode(b)),
  ]);
  const x = new Uint8Array(ha);
  const y = new Uint8Array(hb);
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}

/**
 * Comptes Supabase concernés par un événement : `app_user_id`,
 * `original_app_user_id` et les deux côtés d'un transfert
 * (`transferred_from`, `transferred_to`). Les alias sont ignorés : si deux
 * comptes étaient un jour fusionnés chez RevenueCat, un seul achat ne doit
 * pas donner le droit aux deux. Seuls les UUID sont gardés : les
 * identifiants anonymes RevenueCat (`$RCAnonymousID:…`) sont ignorés.
 * Dédoublonnés, en minuscules, plafonnés à [MAX_USERS_PER_EVENT].
 */
export function userIdsFromEvent(event: unknown): string[] {
  if (typeof event !== "object" || event === null) return [];
  const e = event as Record<string, unknown>;
  const raw: unknown[] = [
    e.app_user_id,
    e.original_app_user_id,
    ...asArray(e.transferred_from),
    ...asArray(e.transferred_to),
  ];
  const ids = new Set<string>();
  for (const v of raw) {
    if (typeof v === "string" && UUID_RE.test(v)) ids.add(v.toLowerCase());
    if (ids.size >= MAX_USERS_PER_EVENT) break;
  }
  return [...ids];
}

function asArray(v: unknown): unknown[] {
  return Array.isArray(v) ? v : [];
}

/**
 * Droit actif d'après la réponse de l'API v2 RevenueCat
 * (`GET /v2/projects/{project}/customers/{customer}/active_entitlements`) :
 * `{ items: [{ entitlement_id, expires_at }] }`. Un droit à vie a
 * `expires_at` nul ; un droit expiré (ms < maintenant) est ignoré.
 */
export function hasEntitlement(
  body: unknown,
  entitlementId: string,
  nowMs: number,
): boolean {
  if (typeof body !== "object" || body === null) return false;
  const items = (body as Record<string, unknown>).items;
  if (!Array.isArray(items)) return false;
  return items.some((item) => {
    if (typeof item !== "object" || item === null) return false;
    const it = item as Record<string, unknown>;
    if (it.entitlement_id !== entitlementId) return false;
    const exp = it.expires_at;
    return exp === null || exp === undefined ||
      (typeof exp === "number" && exp > nowMs);
  });
}
