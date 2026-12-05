// Webhook RevenueCat → droit « sans pub » (T23, ADR 0002).
//
// Appelé par RevenueCat à chaque événement (achat, restauration/transfert,
// remboursement…). `verify_jwt = false` (supabase/config.jsonc) : la seule
// barrière est le secret de l'en-tête Authorization, comparé à temps constant
// avant tout traitement.
//
// Le contenu de l'événement ne sert qu'à savoir QUELS comptes relire : l'état
// réel de chaque compte est relu dans l'API v2 RevenueCat, puis écrit par
// `set_ads_removed()` (upsert). Le traitement est donc idempotent et
// indépendant de l'ordre des événements ; un événement rejoué renvoie 200.
// En cas d'échec de relecture, 500 : RevenueCat renvoie l'événement plus tard.
//
// Secrets (`supabase secrets set`, jamais dans le dépôt) :
// - REVENUECAT_WEBHOOK_AUTH : valeur exacte de l'en-tête Authorization
//   configuré dans RevenueCat (ex. « Bearer <32+ caractères aléatoires> ») ;
// - REVENUECAT_API_KEY : clé secrète API v2, en lecture seule
//   (customer_information:customers:read) ;
// - REVENUECAT_PROJECT_ID : identifiant du projet RevenueCat ;
// - REVENUECAT_ENTITLEMENT_ID : identifiant interne du droit `sans_pub`
//   (entl…), pas son nom.
// SUPABASE_URL et SUPABASE_SERVICE_ROLE_KEY sont fournis par Supabase.

import { createClient } from "npm:@supabase/supabase-js@2.119.0";
import { hasEntitlement, safeEqual, userIdsFromEvent } from "./logic.ts";

const MAX_BODY_BYTES = 64 * 1024;
const RC_TIMEOUT_MS = 8000;

function env(name: string): string {
  const v = Deno.env.get(name);
  if (!v) throw new Error(`secret manquant : ${name}`);
  return v;
}

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });

/** Droit actif du compte dans RevenueCat ; `false` si le client n'existe pas. */
async function readEntitlement(userId: string): Promise<boolean> {
  // REVENUECAT_API_URL (faux serveur) n'est lu qu'en local : en production,
  // jamais d'envoi de la clé secrète vers un autre hôte que RevenueCat.
  const local = /^http:\/\/(kong|localhost|127\.)/.test(env("SUPABASE_URL"));
  const base = (local ? Deno.env.get("REVENUECAT_API_URL") : undefined) ??
    "https://api.revenuecat.com";
  const url = `${base}/v2/projects/${encodeURIComponent(env("REVENUECAT_PROJECT_ID"))}` +
    `/customers/${encodeURIComponent(userId)}/active_entitlements`;
  let res: Response;
  try {
    res = await fetch(url, {
      headers: { Authorization: `Bearer ${env("REVENUECAT_API_KEY")}` },
      signal: AbortSignal.timeout(RC_TIMEOUT_MS),
    });
  } catch {
    // Le message d'origine contient l'URL (identifiant du joueur) : jamais
    // dans les logs.
    throw new Error("RevenueCat injoignable");
  }
  if (res.status === 404) {
    await res.body?.cancel();
    return false;
  }
  if (!res.ok) {
    await res.body?.cancel();
    throw new Error(`RevenueCat ${res.status}`);
  }
  return hasEntitlement(
    await res.json(),
    env("REVENUECAT_ENTITLEMENT_ID"),
    Date.now(),
  );
}

/** Corps de la requête en texte, `null` s'il dépasse [max] octets. */
async function readCapped(req: Request, max: number): Promise<string | null> {
  const reader = req.body?.getReader();
  if (!reader) return "";
  const chunks: Uint8Array[] = [];
  let size = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > max) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  const all = new Uint8Array(size);
  let offset = 0;
  for (const c of chunks) {
    all.set(c, offset);
    offset += c.byteLength;
  }
  return new TextDecoder().decode(all);
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "method" });

  // 1. Secret, avant toute lecture du corps.
  const expected = Deno.env.get("REVENUECAT_WEBHOOK_AUTH");
  if (!expected || expected.length < 32) {
    console.error("REVENUECAT_WEBHOOK_AUTH absent ou trop court");
    return json(500, { error: "config" });
  }
  const auth = req.headers.get("Authorization") ?? "";
  if (!(await safeEqual(auth, expected))) {
    return json(401, { error: "unauthorized" });
  }

  // 2. Corps borné (octets), lu par morceaux : jamais plus de
  //    MAX_BODY_BYTES en mémoire, même sans Content-Length.
  const text = await readCapped(req, MAX_BODY_BYTES);
  if (text === null) return json(413, { error: "too_large" });
  let payload: unknown;
  try {
    payload = JSON.parse(text);
  } catch {
    return json(400, { error: "json" });
  }
  const event = (payload as { event?: unknown } | null)?.event;
  const type = (event as { type?: unknown } | null)?.type;

  // 3. Comptes à relire (UUID seulement ; identifiants anonymes RevenueCat
  //    journalisés, jamais écrits).
  const userIds = userIdsFromEvent(event);
  if (userIds.length === 0) {
    console.log(`événement ${String(type)} sans compte Supabase, ignoré`);
    return json(200, { ok: true, users: 0 });
  }

  const supabase = createClient(
    env("SUPABASE_URL"),
    env("SUPABASE_SERVICE_ROLE_KEY"),
    { auth: { persistSession: false, autoRefreshToken: false } },
  );

  // 4. Relecture puis écriture, compte par compte (les deux côtés d'un
  //    transfert : l'ancien perd le droit, le nouveau le reçoit).
  try {
    for (const userId of userIds) {
      const adsRemoved = await readEntitlement(userId);
      const { data, error } = await supabase.rpc("set_ads_removed", {
        uid: userId,
        ads_removed: adsRemoved,
      });
      if (error) throw new Error(`set_ads_removed ${error.code}`);
      if (data === false) console.log("compte inconnu, ignoré");
    }
  } catch (e) {
    // Jamais d'identifiant ni de clé dans les logs : le message seulement.
    console.error(`relecture impossible (${String(type)}) : ${(e as Error).message}`);
    return json(500, { error: "retry" });
  }

  return json(200, { ok: true, users: userIds.length });
});
