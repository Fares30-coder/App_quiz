# ADR 0003 — Mesure d'audience et rapports de plantage

- Statut : **accepté** (choix de Fares le 2026-12-01)
- Date : 2026-12-01
- Portée : T24 (décision D2), `lib/analytics/`, politique de confidentialité (`site/public/confidentialite/`)

## Contexte

Pendant le test fermé (T29) puis après la sortie, il faut mesurer la rétention (combien de joueurs reviennent) et voir les plantages. L'ADR 0001 recommandait déjà PostHog (UE) plutôt que Firebase Analytics, pour garder une seule logique « données en UE » sans SDK Firebase de plus.

## Décision

1. **Mesure d'audience : PostHog, instance UE** (`https://eu.i.posthog.com`, Francfort).
2. **Plantages : Sentry, région UE** (DSN `…ingest.de.sentry.io`).
3. **Base légale : exemption de consentement de la CNIL** pour la mesure d'audience (art. 82 de la loi Informatique et Libertés), avec un droit d'opposition dans l'app : **Profil → Statistiques anonymes** (activé par défaut). Les rapports de plantage reposent sur l'intérêt légitime et suivent le même interrupteur.

Pour rester dans l'exemption, la mesure est strictement limitée :

- 4 événements seulement : `quiz_start`, `quiz_end`, `streak_day`, `purchase`, plus les événements de cycle de vie de l'app (ouverture, installation, mise à jour) ;
- aucun identifiant de compte : jamais d'`identify`, aucun profil (`personProfiles = never`) ; identifiant aléatoire propre à l'installation ;
- pas de géolocalisation par IP (`disableGeoIp`), pas d'autocapture, pas de replay de session, pas de sondage, pas de feature flags ;
- données jamais partagées ni croisées avec la pub ;
- conservation de 13 mois maximum (réglage du projet PostHog).

Sentry : `sendDefaultPii = false`, ni capture d'écran, ni hiérarchie de vues, ni fil d'actions (`maxBreadcrumbs = 0`), ni requêtes en échec, ni mesure de performance. Chaque rapport Dart est nettoyé (`CrashReports.scrub`) : seuls le type d'erreur et la pile d'appels restent ; message, compte et requête sont retirés, car les exceptions Supabase ou RevenueCat peuvent contenir un identifiant ou un pseudo. Les sessions (release health) restent envoyées : identifiant d'installation seulement.

Sans clé (`POSTHOG_API_KEY`, `SENTRY_DSN` vides), rien n'est initialisé : dev, tests et forks n'envoient rien.

## Options écartées

- **Firebase Analytics + Crashlytics** : intégration AdMob pratique, mais données Google hors UE, SDK Firebase de plus et mesure à retarder jusqu'au consentement pub.
- **Consentement explicite (opt-in)** : le plus sûr juridiquement, mais en pratique 30 à 50 % d'acceptation ; la rétention ne serait mesurée que sur un échantillon biaisé.

## Risques et suivi

- PostHog ne fait pas partie des outils évalués par la CNIL : l'exemption tient à la configuration ci-dessus. Toute nouvelle donnée ou tout nouvel événement doit être relu à l'aune de ces limites (revue `securite` / `conformite-stores`).
- PostHog et Sentry sont des sociétés américaines (CLOUD Act) : mentionné dans la politique de confidentialité.
- À régler dans les consoles (Fares), **avant de publier la politique** : PostHog, « Discard client IP data » activé, rétention à 13 mois maximum, DPA accepté et aucun partage de données pour le compte de PostHog ; Sentry, « Prevent storing of IP addresses », rétention, limite de quota (le DSN est public : un tiers pourrait envoyer du bruit).
- Conservation PostHog : 1 an sur l'offre gratuite (fixe, conforme aux 13 mois). Passage à une offre payante : 2 ans par défaut (nouvelles offres depuis novembre 2026), à réduire ou à reporter dans la politique.
- Les plantages natifs (iOS, Android) passent par les SDK natifs et pas par `scrub` : ils ne contiennent que des piles natives, sans donnée de l'app.
- Builds obfusqués (`tool/build_store.sh`) : envoyer les symboles de debug à Sentry (`sentry_dart_plugin`) pour avoir des piles lisibles. À faire avec T26.
- App Store « App Privacy » et Google Play « Sécurité des données » : déclarer « Données d'utilisation » et « Diagnostics », non liées à l'identité, sans suivi (T27).
