// Suppression de compte (T13 : App Store 5.1.1(v), Google Play).
//
// Appelée par l'app (Profil > « Supprimer mon compte ») avec la session du
// joueur. `verify_jwt = false` (supabase/config.jsonc) : le jeton est vérifié
// ici par l'API Auth (`getUser`), qui refuse aussi une session révoquée.
//
// Étapes, dans cet ordre (rien d'irréversible avant que tout soit vérifié) :
// 1. Compte lié à Apple : le code d'autorisation Apple, obtenu par l'app
//    juste avant (connexion Apple redemandée, 5 min, usage unique, jamais
//    stocké), est échangé auprès d'Apple (`/auth/token`) ; le `sub` du jeton
//    obtenu doit être celui de l'identité liée.
// 2. Client RevenueCat supprimé (404 accepté). L'achat « sans pub » reste lié
//    au compte store : « Restaurer mes achats » le rend sur un nouveau compte.
// 3. Jeton Apple révoqué (`/auth/revoke`, TN3194).
// 4. Utilisateur supprimé (API Auth admin) ; les données suivent par clé
//    étrangère (voir supabase/README.md § Suppression de compte). Puis
//    seconde suppression RevenueCat, au mieux (client recréé par le SDK).
// Un échec renvoie une erreur et l'app n'efface rien : le joueur réessaie
// (nouveau code Apple à chaque essai). Chaque étape est rejouable.
//
// Réponses : 200 { ok } ; 400 bad_request | apple_code_required |
// apple_code_invalid ; 401 unauthorized ; 403 apple_mismatch ;
// 429 too_many_attempts (5 essais Apple par heure) ; 502 retry ; 500 config.
//
// Secrets (`supabase secrets set`, jamais dans le dépôt) :
// - APPLE_TEAM_ID, APPLE_KEY_ID, APPLE_PRIVATE_KEY : clé « Sign in with
//   Apple » (.p8) du compte développeur ;
// - APPLE_CLIENT_ID : bundle ID de l'app (`com.pige.app`) ;
// - REVENUECAT_DELETE_API_KEY : clé secrète API v2 avec le seul droit
//   customer_information:customers:read_write, distincte de celle du webhook ;
// - REVENUECAT_PROJECT_ID : identifiant du projet RevenueCat (partagé avec le
//   webhook).
// SUPABASE_URL et SUPABASE_SERVICE_ROLE_KEY sont fournis par Supabase.

import { createClient } from "npm:@supabase/supabase-js@2.119.0";
import { importPKCS8, SignJWT } from "npm:jose@5.9.6";
import { appleSubs, jwtSub, normalizePem, parseBody } from "./logic.ts";

const MAX_BODY_BYTES = 4 * 1024;
const TIMEOUT_MS = 8000;

function env(name: string): string {
  const v = Deno.env.get(name);
  if (!v) throw new ConfigError(name);
  return v;
}

class ConfigError extends Error {
  constructor(name: string) {
    super(`secret manquant : ${name}`);
  }
}

/** Échec passager d'un service tiers : le joueur peut réessayer. */
class RetryError extends Error {}

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });

/**
 * Base d'URL d'un service tiers. Le remplacement (faux serveur) n'est lu
 * qu'en local : en production, jamais d'envoi d'une clé vers un autre hôte.
 */
function baseUrl(overrideVar: string, prod: string): string {
  const local = /^http:\/\/(kong|localhost|127\.)/.test(env("SUPABASE_URL"));
  return (local ? Deno.env.get(overrideVar) : undefined) ?? prod;
}

async function post(url: string, init: RequestInit, what: string) {
  try {
    return await fetch(url, { ...init, signal: AbortSignal.timeout(TIMEOUT_MS) });
  } catch {
    // Le message d'origine peut contenir l'URL (identifiant du joueur).
    throw new RetryError(`${what} injoignable`);
  }
}

// --- Apple -------------------------------------------------------------------

/** `client_secret` en mémoire de l'instance (signé une fois par ~4 min). */
let cachedSecret: { value: string; until: number } | null = null;

/** `client_secret` Apple : JWT ES256 signé avec la clé .p8, valable 5 min. */
async function appleClientSecret(): Promise<string> {
  if (cachedSecret && Date.now() < cachedSecret.until) return cachedSecret.value;
  const key = await importPKCS8(normalizePem(env("APPLE_PRIVATE_KEY")), "ES256");
  const value = await new SignJWT({})
    .setProtectedHeader({ alg: "ES256", kid: env("APPLE_KEY_ID") })
    .setIssuer(env("APPLE_TEAM_ID"))
    .setSubject(env("APPLE_CLIENT_ID"))
    .setAudience("https://appleid.apple.com")
    .setIssuedAt()
    .setExpirationTime("5m")
    .sign(key);
  cachedSecret = { value, until: Date.now() + 4 * 60 * 1000 };
  return value;
}

type AppleTokens = { token: string; tokenType: string; sub: string | null };

/** Échange du code. `null` si Apple le refuse (expiré, déjà utilisé…). */
async function exchangeAppleCode(
  code: string,
  secret: string,
): Promise<AppleTokens | null> {
  const base = baseUrl("APPLE_API_URL", "https://appleid.apple.com");
  const res = await post(`${base}/auth/token`, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      client_id: env("APPLE_CLIENT_ID"),
      client_secret: secret,
      code,
      grant_type: "authorization_code",
    }),
  }, "Apple");
  if (res.status === 400) {
    // Code d'erreur OAuth seulement (court, non sensible) : `invalid_grant`
    // = code expiré ou déjà utilisé ; `invalid_client` = clé .p8, Key ID ou
    // Team ID faux, panne de configuration à voir dans les logs.
    let error = "inconnu";
    try {
      const b = await res.json() as Record<string, unknown>;
      if (typeof b.error === "string") error = b.error.slice(0, 40);
    } catch { /* corps illisible */ }
    console.error(`Apple token 400 ${error}`);
    if (error === "invalid_grant") return null;
    cachedSecret = null;
    throw new RetryError(`Apple token 400 ${error}`);
  }
  if (!res.ok) {
    await res.body?.cancel();
    throw new RetryError(`Apple token ${res.status}`);
  }
  const body = await res.json() as Record<string, unknown>;
  const refresh = body.refresh_token;
  const access = body.access_token;
  const token = typeof refresh === "string" ? refresh : access;
  if (typeof token !== "string") throw new RetryError("Apple : jeton absent");
  return {
    token,
    tokenType: typeof refresh === "string" ? "refresh_token" : "access_token",
    sub: jwtSub(body.id_token),
  };
}

async function revokeApple(tokens: AppleTokens, secret: string): Promise<void> {
  const base = baseUrl("APPLE_API_URL", "https://appleid.apple.com");
  const res = await post(`${base}/auth/revoke`, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      client_id: env("APPLE_CLIENT_ID"),
      client_secret: secret,
      token: tokens.token,
      token_type_hint: tokens.tokenType,
    }),
  }, "Apple");
  await res.body?.cancel();
  if (!res.ok) throw new RetryError(`Apple revoke ${res.status}`);
}

// --- RevenueCat --------------------------------------------------------------

async function deleteRevenueCatCustomer(userId: string): Promise<void> {
  const base = baseUrl("REVENUECAT_API_URL", "https://api.revenuecat.com");
  const url = `${base}/v2/projects/${encodeURIComponent(env("REVENUECAT_PROJECT_ID"))}` +
    `/customers/${encodeURIComponent(userId)}`;
  const res = await post(url, {
    method: "DELETE",
    headers: { Authorization: `Bearer ${env("REVENUECAT_DELETE_API_KEY")}` },
  }, "RevenueCat");
  await res.body?.cancel();
  // 404 : le joueur n'a jamais ouvert la boutique.
  if (!res.ok && res.status !== 404) {
    throw new RetryError(`RevenueCat ${res.status}`);
  }
}

// --- Requête -----------------------------------------------------------------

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

  const auth = req.headers.get("Authorization") ?? "";
  const jwt = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  if (!jwt) return json(401, { error: "unauthorized" });

  try {
    const supabase = createClient(
      env("SUPABASE_URL"),
      env("SUPABASE_SERVICE_ROLE_KEY"),
      { auth: { persistSession: false, autoRefreshToken: false } },
    );

    // 1. Joueur : jeton vérifié par l'API Auth (jamais le corps de la requête).
    const { data: userData, error: userError } = await supabase.auth.getUser(jwt);
    const user = userData?.user;
    if (userError || !user) return json(401, { error: "unauthorized" });

    const text = await readCapped(req, MAX_BODY_BYTES);
    const body = text === null ? null : parseBody(text);
    if (body === null) return json(400, { error: "bad_request" });

    // 2. Apple : code vérifié avant toute suppression.
    const subs = appleSubs(user.identities);
    let apple: { tokens: AppleTokens; secret: string } | null = null;
    if (subs.size > 0) {
      const code = body.appleAuthorizationCode;
      if (!code) return json(400, { error: "apple_code_required" });
      // Au plus 5 essais par heure et par joueur : pas de boucle sur Apple.
      const { data: allowed, error: limitError } = await supabase.rpc(
        "note_delete_attempt",
        { uid: user.id },
      );
      if (limitError) throw new RetryError(`note_delete_attempt ${limitError.code}`);
      if (allowed === false) return json(429, { error: "too_many_attempts" });
      const secret = await appleClientSecret();
      const tokens = await exchangeAppleCode(code, secret);
      if (!tokens) return json(400, { error: "apple_code_invalid" });
      // Autre identifiant Apple que celui lié : rien n'est supprimé. Le
      // jeton tout juste obtenu pour cet autre identifiant est révoqué (au
      // mieux) : Pigé n'y reste pas autorisé.
      if (!tokens.sub || !subs.has(tokens.sub)) {
        await revokeApple(tokens, secret).catch(() => {});
        return json(403, { error: "apple_mismatch" });
      }
      apple = { tokens, secret };
    }

    // 3. RevenueCat, 4. révocation Apple, 5. compte et données.
    await deleteRevenueCatCustomer(user.id);
    if (apple) await revokeApple(apple.tokens, apple.secret);
    const { error: deleteError } = await supabase.auth.admin.deleteUser(user.id);
    if (deleteError) throw new RetryError(`Auth delete ${deleteError.status}`);
    // Le SDK de l'app, encore connecté jusqu'à la purge locale, a pu recréer
    // le client RevenueCat entre-temps : seconde suppression, au mieux.
    try {
      await deleteRevenueCatCustomer(user.id);
    } catch {
      console.error("RevenueCat : seconde suppression échouée");
    }

    console.log(`compte supprimé (apple: ${apple !== null})`);
    return json(200, { ok: true });
  } catch (e) {
    // Jamais d'identifiant, de code ni de clé dans les logs.
    if (e instanceof ConfigError) {
      console.error(e.message);
      return json(500, { error: "config" });
    }
    console.error(`suppression impossible : ${(e as Error).message}`);
    return json(502, { error: "retry" });
  }
});
