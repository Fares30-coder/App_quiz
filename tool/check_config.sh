#!/bin/sh
# À lancer avant tout `flutter build` : refuse une clé secrète Supabase dans config/*.json
# (les valeurs --dart-define sont compilées dans le binaire et extractibles).
set -e
cd "$(dirname "$0")/.."
if ! git rev-parse --git-dir >/dev/null 2>&1; then
  echo "ERREUR : pas dans un dépôt git, vérification des ID AdMob impossible." >&2
  exit 1
fi
if grep -qE 'sb_secret_|service_role|eyJhbGci' config/*.json 2>/dev/null; then
  echo "ERREUR : clé secrète Supabase dans config/*.json — n'utiliser que la clé sb_publishable_." >&2
  exit 1
fi
# RevenueCat : seules les clés publiques (appl_…, goog_…) vont dans l'app.
# Une clé secrète (sk_…) reste côté serveur (supabase secrets set).
if grep -qE 'sk_[A-Za-z0-9]{16,}' config/*.json 2>/dev/null; then
  echo "ERREUR : clé secrète RevenueCat (sk_…) dans config/*.json — n'utiliser que les clés publiques appl_/goog_." >&2
  exit 1
fi
RC_SECRETS=$( { git grep -I --untracked -lE 'sk_[A-Za-z0-9]{16,}' || true; git grep -I --cached -lE 'sk_[A-Za-z0-9]{16,}' || true; } | sort -u)
if [ -n "$RC_SECRETS" ]; then
  echo "ERREUR : clé secrète RevenueCat (sk_…) dans le dépôt :" >&2
  echo "$RC_SECRETS" >&2
  exit 1
fi
# Aucun vrai ID AdMob (ID d'éditeur seul, App ID `…~…` ou ID de bloc `…/…`)
# dans le dépôt : fichiers suivis, index (git add) et fichiers non suivis non
# ignorés. Filtre par ID (pas par ligne) : seuls les ID de test Google
# (éditeur 3940256099942544) sont admis.
ADMOB_ID='ca-app-pub-[0-9]{16}([~/][0-9]{10})?'
admob_ids() {
  git grep -I --untracked -ohE "$ADMOB_ID" || true
  git grep -I --cached -ohE "$ADMOB_ID" || true
}
REAL_IDS=$(admob_ids | grep -v '^ca-app-pub-3940256099942544' | sort -u || true)
if [ -n "$REAL_IDS" ]; then
  echo "ERREUR : vrai ID AdMob dans le dépôt :" >&2
  for id in $REAL_IDS; do
    { git grep -I --untracked -nF "$id" || true; git grep -I --cached -nF "$id" || true; } | sort -u >&2
  done
  echo "App ID : android/local.properties ou ios/Flutter/Admob.xcconfig ; ID de bloc : --dart-define ou config/*.json (ignoré) — voir README § AdMob." >&2
  exit 1
fi
# Connexion Google (T12b) : l'ID client iOS (config/*.json) et le schéma
# d'URL iOS (ID inversé, ios/Flutter/GoogleSignIn.xcconfig) doivent
# correspondre, sinon le SDK Google plante au clic sur iPhone.
REVERSED=$(sed -n 's/^GOOGLE_REVERSED_CLIENT_ID *= *//p' ios/Flutter/GoogleSignIn.xcconfig 2>/dev/null | tr -d ' \r')
for f in config/*.json; do
  case "$f" in *.example.json) continue ;; esac
  IOS_ID=$(sed -n 's/.*"GOOGLE_IOS_CLIENT_ID" *: *"\([^"]*\)".*/\1/p' "$f")
  case "$IOS_ID" in ""|remplacer*) continue ;; esac
  EXPECTED="com.googleusercontent.apps.${IOS_ID%.apps.googleusercontent.com}"
  if [ "$REVERSED" != "$EXPECTED" ]; then
    echo "ERREUR : $f : GOOGLE_IOS_CLIENT_ID ne correspond pas à GOOGLE_REVERSED_CLIENT_ID de ios/Flutter/GoogleSignIn.xcconfig (attendu : $EXPECTED) — voir supabase/README.md § Liaison Google." >&2
    exit 1
  fi
done
echo "config OK"
