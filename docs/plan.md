# Plan de la suite — Quizzéo

> Source unique du plan. Mis à jour à chaque PR qui termine une tâche (voir « Comment tenir ce plan à jour »).

## Statut global

- **Date** : 2026-12-01 — `main` à jour, PR #1 à #59 mergées (sauf #31, docs/t11-reseau-lent, ouverte).
- **Étape en cours** : **2 (back-end + comptes + classement)**, T1 à T7 et T10 faites, plus le top 3 de différenciation (partage sans spoiler, signalement, source, ancrage francophone). Migrations `question_reports` et `source_explication` appliquées en distant, seed exécuté.
- **Reste en étape 2** : comptes (T12 liaison, T13 suppression : comptes anonymes faits, reste révocation Apple après T12 et page web), anti-abus (T14 et T15 faits ; reste les réglages manuels de T14), contenu (T16 fait : 560 questions en distant ; T17), petits correctifs (T39, T40 et T9 faits), non-répétition (T38 fait), tri des signalements (T41, continu).
- **Étape 3** : pubs faites et testées sur iPhone (T19 à T22, ID de test) ; restent les 6 vrais ID de bloc AdMob (Fares, injectés en T26), la décision « sans pub » (T18) puis l'achat (T23), et T24.
- **Étape 1** : terminée (quiz local, série, XP, niveaux, objectif, sons, rappel, partage, app en français).
- **Étape 5 (TikTok)** : pas commencée, à lancer maintenant en parallèle.

Légende : taille **S** ≤ ½ journée, **M** 1-2 jours, **L** 3 jours et plus. **Sécu** = revue `securite` obligatoire avant merge. **[MH]** = must-have publication (voir § Bloquant).

## Étape 2 — Back-end, comptes, classement

Fait :
- [x] T1 ADR back-end Supabase (`docs/decisions/0001-backend.md`)
- [x] T2 Branchement Supabase (`--dart-define-from-file=config/dev.json`)
- [x] T3 Connexion anonyme
- [x] T4 Synchro de la progression (`profiles`)
- [x] T5 `submit_quiz` serveur
- [x] T6 Classement hebdo global
- [x] T7 Quiz servis par le serveur : `start_quiz` / `next_question` / `answer_question` / `submit_quiz(quiz_id)`, temps serveur, défi du jour serveur, limite d'abandons, purge pg_cron, questions serveur hors de l'app (PR #15, #16, #17)
- [x] T10 Série hors ligne préservée : `validate_offline_day` (PR #22)

Fait hors plan initial (top 3 de différenciation, `marketing/strategie-produit.md`) :
- [x] Agent `strategie-produit` (PR #18) ; analyse concurrentielle `marketing/concurrence.md` + `marketing/strategie-produit.md` (PR #20)
- [x] Partage : grille sans spoiler + numéro du défi (PR #21) ; numéro/jour du défi pris sur le jour serveur (Paris), figé au début du quiz (PR #24, mergée par erreur dans `feat/partage-grille` ; rattrapage vers main : PR « jour du défi serveur »)
- [x] « Signaler une question » : RPC `report_question`, table `question_reports`, 4 motifs fixes, plafond 20/jour, purge 90 j (PR #25)
- [x] Champ `source` affiché dans la correction (PR #26) ; sources remplies (PR #27) ; corrections factuelles, 140/140 sourcées (PR #29)
- [x] Ancrage francophone (~30 %) dans `design/charte.md`, agent `redacteur-questions` à jour : questions serveur, `source` obligatoire (PR #28)

À faire :

| # | Statut | Tâche | Objectif | Livrable / critère de fin | Dépend de | Agent(s) | Sécu | Taille |
|---|---|---|---|---|---|---|---|---|
| T8 | à faire | Comptes développeur **[MH]** | Ouvrir Apple Developer (99 $/an) et Google Play Console (25 $) | Comptes validés (identité vérifiée), bundle ID / applicationId réservés, contrat « apps payantes » Apple + profil marchand Google signés | Décision D5 | Fares (admin) | non | S (mais délais de validation de plusieurs jours) |
| T9 | fait (PR #63) | Bandeau « Mode local » | Rendre visible en debug que l'app tourne sans Supabase ; noter les pièges CLI | Bandeau affiché en debug seulement si config absente ; test widget ; `supabase/README.md` : `db query --remote -f supabase/seed.sql` pour un seed modifié, toujours `--remote` | — | dev-flutter, relecteur-code | non | S |
| T10 | fait (PR #22) | Série hors ligne préservée **[MH]** | Un quiz hors ligne qui valide la journée ne doit plus être écrasé par le profil serveur | RPC qui valide uniquement le jour (pas d'XP, pas de classement), appelée à la reconnexion ; test pgTAP + test Dart du scénario « hors ligne puis synchro » ; série intacte | — | dev-flutter | **oui** | M |
| T11 | fait (2026-12-01 : iOS + Android en réseau lent, pire cas 286 ms, tolérance de 2 s gardée) | Bonus rapidité en 4G lente **[MH]** | Vérifier la tolérance de 2 s de `submit_quiz` sur réseau dégradé | Simulateur iOS + Network Link Conditioner, profils 3G **et** « Very Bad Network » (pertes de paquets), réponses données vers 8-9 s ; délai réseau (`elapsed_ms − time_ms`) lu en base, médiane et pire cas notés dans `supabase/README.md` ; émulateur Android en réseau lent ; tolérance ajustée si le pire cas dépasse ~1,5 s. Vrai téléphone : contrôle SQL sur les sessions des testeurs pendant le test fermé (après T8), pas bloquant pour T11 | — | dev-flutter | oui si tolérance modifiée | S |
| T12 | à faire | Liaison compte anonyme → Apple / Google | Ne pas perdre la progression (changement de téléphone, réinstallation) | `linkIdentityWithIdToken` : Sign in with Apple (iOS), Google (iOS + Android) ; écran Profil « Sauvegarder ma progression » ; cas « identité déjà liée à un autre compte » géré ; tests | T8 (capability Sign in with Apple), D3 | dev-flutter | **oui** | L |
| T13 | en cours (C1 = PR #34 : comptes anonymes ; liens légaux dans l'app : PR #36) | Suppression de compte **[MH]** | Satisfaire App Store 5.1.1(v) et la règle Google Play de suppression | Edge Function `delete_account` : supprime données puis utilisateur, révoque le jeton Apple (TN3194) ; bouton dans Profil avec confirmation (fait, PR #34) ; page web de demande de suppression (exigée par Google Play, faite : https://legal.quizzeo.workers.dev/suppression/, PR #35) ; liens « Politique de confidentialité », « Supprimer mes données » et « Mentions légales » dans l'app (fait, PR #36) ; reste : révocation du jeton Apple avec T12 ; testée avec compte anonyme et compte Apple | T12 Avec T23 : supprimer aussi le client RevenueCat (`DELETE /v2/projects/{projet}/customers/{id}`, clé avec droit d'écriture) dans la même Edge Function, clé en écriture distincte de celle du webhook ; **bloquant avant publication** (la politique promet la suppression sur demande d'ici là). | dev-flutter, securite, conformite-stores | **oui** | L |
| T14 | fait côté code (PR #54, mergée par erreur dans la branche T23, rattrapée vers main par la PR #57 ; migration appliquée en distant le 2026-12-01, job `purge-inactive-anonymous-users` actif) : purge pg_cron `private.purge_inactive_anonymous_users()` (anonymes inactifs 30 j sans jamais jouer, 90 j sinon ; jamais les comptes liés ni les acheteurs « sans pub ») ; app : nouveau compte anonyme si le jeton est refusé ; limites de débit et requête de suivi dans `supabase/README.md` ; CAPTCHA écarté (D4). Limites du Dashboard réglées (anonymes 30/h, Token refreshes 1 800/5 min, vérifié le 2026-12-01). Compte gardé sur un refus passager (429, réseau, 5xx) et recréé seulement sur un refus définitif (audit securite T14 point 1, PR « T14 : compte gardé sur un 429 »). **Reste (Fares)** : RevenueCat « Transfer to new App User ID » | Anti-abus comptes **[MH]** | Limiter la création massive d'anonymes et les MAU fantômes | Limites de débit Auth réglées dans le Dashboard (noté dans README) ; purge pg_cron des anonymes inactifs (ex. 90 j sans activité, sans liaison) ; CAPTCHA selon D4 | — | dev-flutter | **oui** | M |
| T15 | fait (PR #55, migration appliquée en distant le 2026-12-01, droits vérifiés : rien de lisible par `anon` / `authenticated`) : `private.quiz_answer_stats` (temps médian serveur par quiz, déclencheur sur `quiz_results`), `private.suspicious_players()` (≥ 5 quiz suspects en 30 j : 0 ou 1 erreur et médiane < 2 s ; min, p90, écart-type gardés), règle commune `private.is_leaderboard_hidden()` pour les futurs classements, masquage discret par `private.leaderboard_hidden` (table privée plutôt qu'une colonne de `profiles`, lisible par le joueur) lu par `weekly_leaderboard` ; procédure dans `supabase/README.md` § Comptes suspects ; test `supabase/tests/comptes_suspects_test.sql` | Repérage des comptes suspects **[MH]** | Masquer les tricheurs du classement | Requête (100 % juste + temps médian < 2 s sur N quiz) ; table privée `private.leaderboard_hidden` lue par `weekly_leaderboard` ; procédure manuelle dans README ; test pgTAP | — | dev-flutter | **oui** | M |
| T16 | fait (C1 = PR #23, C2 = PR #32, C3 = PR #43, C4 à C7 = PR #44 à #47 rattrapées vers main par PR #48) ; 560 questions actives en distant (seed rejoué le 2026-11-30) | Contenu : 500+ questions serveur **[MH]** | Parade principale contre la récolte des réponses, et promesse du MVP | Lots de ~70 (10/catégorie) dans `supabase/questions/questions.json`, ~30 % d'ancrage francophone, `source` remplie, chacun relu par `verificateur-faits`, seed régénéré et exécuté en distant, 1 PR par lot. Fait : C1 (lot 2, PR #23) → 140 questions ; C2 (70 questions, 23 à ancrage francophone, relu par `verificateur-faits`) → 210 questions ; C3 (70 questions, 33 à ancrage francophone, relu par `verificateur-faits`, 10 corrections) → 280 questions ; C4 (70 questions, 30 à ancrage francophone, relu par `verificateur-faits`, 4 corrections) → 350 questions ; C5 (70 questions, 31 à ancrage francophone, relu par `verificateur-faits`, 6 corrections) → 420 questions ; C6 (70 questions, 32 à ancrage francophone, relu par `verificateur-faits`, 6 corrections) → 490 questions ; C7 (70 questions, 29 à ancrage francophone, relu par `verificateur-faits`, 12 corrections) → **560 questions, 80/catégorie, 560/560 sourcées**. Objectif atteint (≥ 500, ≥ 72/catégorie) ; après chaque merge, exécuter le seed en distant | — | redacteur-questions, verificateur-faits | non | L (continu) |
| T17 | à faire | Lot hors ligne dédié | Avoir 10 questions/catégorie jouables hors ligne | `assets/questions.json` à 70 questions (21 aujourd'hui), disjointes du serveur (`test/questions_test.dart` vert) | — | redacteur-questions, verificateur-faits | non | M |
| T38 | fait (PR #58, durcissement D11 en PR #59 ; migrations appliquées en distant le 2026-12-01, droits vérifiés, job `purge-question-history` actif) : `private.question_history` remplie par un déclencheur quand une question est servie (`served_at`), tirage de `start_quiz` (mix, catégorie) : non vues ou vues il y a plus de 30 j d'abord, puis les plus anciennes ; défi du jour inchangé ; purge pg_cron 03:45 UTC ; procédure et suivi dans `supabase/README.md` § Non-répétition ; test `supabase/tests/non_repetition_test.sql` | Non-répétition sur 30 jours | Ne pas resservir une question vue il y a moins de 30 jours (décision top 3 n° 4) | Table `question_history` (user_id, question_id, date de vue) remplie côté serveur au service des questions ; tirage prioritaire des questions non vues, repli sur les plus anciennes si le stock est épuisé ; défi du jour inchangé (même quiz pour tous) ; purge pg_cron > 30 j ; RLS sans accès client ; tests pgTAP | T16 (≥ 500 questions) | dev-flutter, securite | **oui** | M |
| T39 | fait (PR « T39 ») : `lib/engagement/paris_day.dart` (jour de Paris calculé depuis l'heure UTC, règle d'heure d'été européenne) ; accueil (carte défi, compte à rebours jusqu'à minuit de Paris, légende de l'objectif), écran Série, lanceur, résultats et enregistrement du défi joué ; série et objectif restent sur le jour local ; tests `test/paris_day_test.dart`, `progress_test`, `widget_test` | Accueil : jour du défi serveur | Supprimer l'incohérence de date accueil / résultats pour un joueur hors fuseau de Paris (mineur) | L'accueil (carte défi, « joué aujourd'hui ») utilise le jour serveur (Europe/Paris) quand il est connu, sinon le jour local ; test Dart avec une horloge décalée | — | dev-flutter, relecteur-code | non | S |
| T40 | fait (PR « T40 ») : `test/result_screen_test.dart` (session au 12 déc. de Paris, horloge locale au 11 : date « Sam. 12 déc. », partage « DÉFI DU JOUR · 12 DÉC. » et « Défi n° 12 ») | Test widget Résultats (mineur) | Verrouiller que date et partage de l'écran Résultats viennent de `s.day` | Test widget : session dont `day` ≠ jour local → date affichée et texte partagé sur `s.day` (peut aller dans la PR de T39) | — | dev-flutter | non | S |
| T41 | en continu | Tri des signalements | Corriger vite les questions signalées (notes store) | Chaque semaine : requête de tri de `supabase/README.md` (§ Signalements) ; question fautive corrigée ou désactivée dans `questions.json` via une PR `content/…` relue par `verificateur-faits`, seed exécuté en distant ; rythme noté dans le README | PR #25 | Fares, verificateur-faits, redacteur-questions | non | S (récurrent) |

## Étape 3 — Pubs, consentement, achat « sans pub »

| # | Statut | Tâche | Objectif | Livrable / critère de fin | Dépend de | Agent(s) | Sécu | Taille |
|---|---|---|---|---|---|---|---|---|
| T18 | fait (PR #52) | ADR 0002 « sans pub » | Trancher achat unique vs abonnement, prix, RevenueCat vs natif | `docs/decisions/0002-sans-pub.md` accepté par Fares ; CLAUDE.md mis à jour | D1 | (architecte), conformite-stores | non | S |
| T19 | fait (code : PR #33 ; testé sur iPhone le 2026-11-30, géographie EEE) ; vrais App ID au build release : T26 | Consentement UMP + ATT **[MH]** | Aucune requête pub avant le consentement (EEE) ; ATT sur iOS | `google_mobile_ads` + UMP branchés sur `consent_screen.dart` ; message IDFA créé dans AdMob ; `NSUserTrackingUsageDescription` ; entrée « Gérer mes choix de confidentialité » dans Profil ; testé avec géographie de debug EEE. **Code fait** : `lib/ads/consent_service.dart` (`adsReadyProvider` pour T20-T22, MobileAds initialisé seulement si `canRequestAds()`), ID de test AdMob, `SKAdNetworkItems` (Google, liste complète en T20), tests `test/consent_test.dart`. **Fait (Fares, 2026-11-27)** : messages RGPD, « États américains » et « IDFA explainer » publiés pour Android et iOS, vrais App ID en local. **Reste manuel** : tester sur appareil réel avec `--dart-define=UMP_DEBUG_EEA=true` (+ `UMP_TEST_DEVICE_ID=<id haché des logs>`) : formulaire, ATT sur iPhone, entrée Profil ; vrais App ID injectés au build release (T26) ; vrai App ID en local : README § AdMob (`android/local.properties`, `ios/Flutter/Admob.xcconfig`, ignorés par git). | — | dev-flutter, conformite-stores | **oui** | M |
| T20 | fait (PR #39 et #42, testé sur iPhone le 2026-11-30) ; vrais ID de bloc : T26 | Bannières | Bannière sur l'accueil et les résultats | ID de test en dev, ID de blocs réels injectés par `--dart-define` (App ID : voir README § AdMob ; jamais dans le dépôt) ; aucune bannière pendant un quiz ; écouter `adsReadyProvider` (`lib/ads/consent_service.dart`) et retirer les pubs chargées s'il repasse à faux. **Code fait** : `lib/ads/banner_ads.dart` (`BannerLoader` mockable, `bannerAdUnitId`, `adsRemovedProvider` à `false` pour T23), `lib/widgets/ad_slot.dart` (bannière adaptative ancrée, libérée si l'écran est caché ou le consentement retiré), `SKAdNetworkItems` complétés (50 ID Google, relevés le 2026-11-27), garde `tool/check_config.sh` étendue aux ID de bloc, tests `test/banner_test.dart`. **Audits securite + conformite-stores faits, correctifs appliqués** : écarts bannière (12 dp avec la barre de navigation, 24 dp avec les boutons), largeur réellement disponible, `maxAdContentRating` T, chargement protégé (erreur, délai de 30 s), rechargement après changement de choix de confidentialité, logs limités au debug, `tool/build_store.sh` (vérifie et passe les 6 ID de bloc : bannière, interstitiel, récompense), garde iOS de l'App ID (configurations `Release*`) ; règle délai + erreur (`lib/ads/ad_load.dart`) et rechargement après changement des choix de confidentialité étendus à l'interstitiel et à la pub récompensée. **Reste** : vrais ID de bloc créés dans AdMob et injectés au build release (T26). **Testé sur iPhone (2026-11-30)** : bannières, interstitiel et gel par pub récompensée OK (ID de test, géographie EEE) | T19 | dev-flutter, relecteur-code | non | S |
| T21 | fait (PR #40, testé sur iPhone le 2026-11-30) ; vrais ID de bloc : T26 | Interstitiel plafonné | Interstitiel entre deux quiz, jamais pendant | Règle de fréquence testée (ex. 1 tous les 2 quiz, 1 toutes les 3 min max) dans une classe pure + tests ; préchargement ; écouter `adsReadyProvider` (`lib/ads/consent_service.dart`) et retirer les pubs chargées s'il repasse à faux. **Code fait** : `lib/ads/interstitial_pacing.dart` (Dart pur, horloge injectable : au plus 1 pub tous les 2 quiz terminés, 1 toutes les 3 min, rien au premier quiz de la session ; seuils en constantes), `lib/ads/interstitial_ads.dart` (`InterstitialLoader` mockable, `interstitialAdUnitId` avec ID de test en dev et `ADMOB_INTERSTITIAL_ANDROID` / `ADMOB_INTERSTITIAL_IOS` en release, garde `REQUIRE_REAL_AD_UNITS` ; `InterstitialController` Riverpod : préchargement si `adsReadyProvider` et pas `adsRemovedProvider`, libération sinon, rechargement après affichage, nouvel essai espacé après échec), règle d'ID commune extraite dans `lib/ads/ad_unit_id.dart` ; affiché seulement aux transitions, avant de quitter l'écran (la pub sert de transition) : résultats → accueil, fermeture de l'écran « Série validée » (après la fin de l'animation), et avant le lancement d'un quiz (le quiz démarre après la fermeture de la pub) ; `showIfDue` n'attend jamais un chargement réseau ; tests `test/interstitial_test.dart`. **Reste** : vrais ID de bloc interstitiel créés dans AdMob (Fares) et injectés au build release (T26) ; testé sur iPhone le 2026-11-30 (OK) | T19 | dev-flutter | non | M |
| T22 | fait (PR #41, testé sur iPhone le 2026-11-30) ; vrais ID de bloc : T26 | Pub récompensée → gel | Gel de série obtenu volontairement | Bouton sur l'écran Série ; RPC serveur qui accorde le gel (max 2 en réserve, plafond/jour) ; pas de gel accordé si la pub n'est pas terminée ; écouter `adsReadyProvider` (`lib/ads/consent_service.dart`) et retirer les pubs chargées s'il repasse à faux | T19, T10 | dev-flutter | **oui** | M |
| T23 | en cours (PR T23 : code, serveur, webhook ; reste comptes stores T8, config RevenueCat et tests sandbox) | Achat « sans pub » **[MH si l'écran est visible]** | Retirer les pubs contre paiement | Achat + **restauration** (exigée par Apple) ; prix localisé du store ; statut connu du serveur (1 gel offert/semaine) ; pubs coupées ; `adsRemovedProvider` (`lib/ads/banner_ads.dart`) branché sur un droit vérifié côté serveur ; testé en sandbox iOS et licence de test Google | T8, T18 **Code fait** : migration `*_sans_pub.sql` (`entitlements` en lecture seule côté client, `set_ads_removed` réservé à service_role, `claim_weekly_freeze` : 1 gel/semaine ISO Paris, tests pgTAP), Edge Function `revenuecat-webhook` (secret à temps constant, relecture API v2, transferts des deux côtés, testée en local avec un faux RevenueCat), `lib/purchases/` (`NoAdsController`, `RevenueCatBackend`, droit RevenueCat OU serveur en cache), écran « sans pub » branché (prix du store, « Restaurer mes achats »), entrée Profil masquée sans clé RevenueCat, `Purchases.logOut()` à la suppression de compte, garde `sk_` dans `tool/check_config.sh`, politique de confidentialité mise à jour (à déployer). **Reste (Fares)** : T8 ; produit `quizzeo_sans_pub` (Apple non consommable, Google produit unique) à 3,99 €, partage familial désactivé ; projet RevenueCat + droit `sans_pub` ; secrets et déploiement du webhook (`supabase/README.md` § Achat « sans pub ») ; `supabase db push --remote` ; clés `appl_`/`goog_` dans `config/*.json` ; Small Business Program Apple ; tests sandbox iOS + licence de test Google ; `cd site && cf deploy public`. | dev-flutter, conformite-stores | **oui** | L |

## Étape 4 — Tests et publication

| # | Statut | Tâche | Objectif | Livrable / critère de fin | Dépend de | Agent(s) | Sécu | Taille |
|---|---|---|---|---|---|---|---|---|
| T24 | à faire | Analytics + plantages | Mesurer rétention et plantages pendant le test fermé | ADR courte (D2) ; SDK branché après consentement, événements limités (quiz_start, quiz_end, streak_day, purchase) ; rapports de plantage ; si Firebase Analytics est retenu : ajouter `GADDelayAppMeasurementInit` (Info.plist) et `com.google.android.gms.ads.DELAY_APP_MEASUREMENT_INIT` (manifeste) pour ne rien mesurer avant le consentement | D2, T19 | dev-flutter, conformite-stores | **oui** | M |
| T25 | fait (PR #35) | Documents légaux **[MH]** | Politique de confidentialité, mentions, page de suppression | Site statique `site/public/` en ligne sur https://legal.quizzeo.workers.dev (Worker Cloudflare `legal`, déploiement : `cd site && cf deploy public`) : `/confidentialite/`, `/suppression/`, `/mentions-legales/`. Suppression in-app décrite (PR #34) ; URL renseignée dans le message RGPD AdMob ; liens dans l'app : PR #36. Messages AdMob RGPD et États américains publiés (Android + iOS) ; politique à jour. Reste : URLs dans App Store Connect et Play Console (T27). Pages hébergées (URL stable) : données collectées, Supabase Paris + CLOUD Act, AdMob/UMP, classement public (pseudo + XP de la semaine), durée de conservation, contact | T13, T19 | conformite-stores | non | M |
| T26 | à faire | Prod Supabase + build release **[MH]** | Environnement prêt pour des testeurs | Projet en **Pro** ; `config/prod.json` (hors dépôt) ; réglages Auth prod vérifiés ; signature Android (keystore hors dépôt) et iOS ; refus d'un build release sans back-end (en mode 100 % local, gels et progression ne sont pas vérifiés, garde du type `REQUIRE_REAL_AD_UNITS`) ; `./tool/check_config.sh` OK (vérifie aussi qu'aucun vrai ID AdMob n'est suivi) ; **la release Android est encore signée avec la clé debug** (`build.gradle.kts`) ; vrais App ID AdMob injectés hors dépôt (README § AdMob), build store Android avec `ORG_GRADLE_PROJECT_requireRealAdmobId=true` ; vrais ID de bloc bannière (`--dart-define=ADMOB_BANNER_ANDROID` / `ADMOB_BANNER_IOS`, ou `config/prod.json`) et `--dart-define=REQUIRE_REAL_AD_UNITS=true` sur tout build store Android et iOS (l'app échoue au démarrage si l'ID de bloc manque ou est un ID de test, README § AdMob) ; **builds stores uniquement via `tool/build_store.sh`** (6 ID de bloc en variables d'environnement, jamais dans `config/prod.json` ; vérifications, `requireRealAdmobId`, obfuscation, `REQUIRE_REAL_AD_UNITS`) ; iOS : garde faite (phase Xcode « Garde App ID AdMob » : tout build Release échoue si `ADMOB_APP_ID` contient `3940256099942544`) | T8 | dev-flutter, securite | **oui** | M |
| T27 | à faire | Audit pré-soumission **[MH]** | Rien qui fasse rejeter | Rapport `conformite-stores` : App Privacy (Apple), Data safety (Google), classification d'âge (nouveau questionnaire Apple), privacy manifest, login 4.8, 5.1.1(v), restauration d'achat, pubs/enfants ; déclaration du statut professionnel (DSA) dans App Store Connect ; adresse e-mail de contact durable à prévoir ; points bloquants corrigés ; `PrivacyInfo.xcprivacy` vérifié (Xcode > Generate Privacy Report, SDK Google inclus) ; Play Console : déclaration AD_ID, Sécurité des données (identifiant publicitaire, AdMob), public cible 13+ — permissions ajoutées par le SDK pub au manifeste release fusionné (relevé T19) : `com.google.android.gms.permission.AD_ID`, `ACCESS_ADSERVICES_AD_ID`, `ACCESS_ADSERVICES_ATTRIBUTION`, `ACCESS_ADSERVICES_TOPICS`, `ACCESS_NETWORK_STATE`, `WAKE_LOCK`, `FOREGROUND_SERVICE` (à garder et déclarer, public cible 13+) ; App Store Connect : App Privacy (suivi = oui si ATT), classification d'âge ; resynchroniser la liste `SKAdNetworkItems` avec la doc AdMob ; vérifier sur appareil que l'icône AdChoices permet de signaler une annonce (Apple 2.5.18) | T13, T19, T23, T25 | conformite-stores, securite | **oui** | M |
| T28 | à faire | Fiches stores **[MH]** | Icône, captures, textes, mots-clés | Icônes finales, captures iPhone/Android, textes FR, mots-clés ASO ; vérification d'antériorité de la marque « Quizzéo » faite | — (peut démarrer tôt) | marketing-design, conformite-stores | non | M |
| T29 | à faire | TestFlight + test fermé Google **[MH]** | Satisfaire la règle Google (compte personnel) et corriger les retours | Build sur TestFlight ; test fermé Google avec **≥ 12 testeurs inscrits sans interruption pendant 14 jours** ; retours triés en tâches ; délai réseau du bonus rapidité contrôlé sur les sessions des testeurs (requête « Tolérances réseau » de `supabase/README.md`, suite de T11) | T26, T27 (recrutement des testeurs dès maintenant) | dev-flutter, conformite-stores | non | L (≥ 14 jours calendaires) |
| T42 | à faire | Défi n° 1 = jour de publication **[MH]** | Le défi n° 1 tombe le jour de sortie (décision top 3 n° 3) | `challengeStartDay` (`lib/share/share_content.dart`, provisoire au 2026-12-01) fixé à la date de sortie (D10), TODO retiré, `test/share_test.dart` à jour ; inclus dans le build soumis en revue | D10, T29 | dev-flutter | non | S |
| T30 | à faire | Publication | Sortie simultanée iOS + Android | Demande d'accès production Google acceptée ; revue Apple passée ; sortie programmée le même jour (celui de T42) | T29, T42 | conformite-stores | non | M |

## Étape 5 — TikTok (en parallèle, dès maintenant)

| # | Statut | Tâche | Objectif | Livrable / critère de fin | Dépend de | Agent(s) | Sécu | Taille |
|---|---|---|---|---|---|---|---|---|
| T31 | à faire | Lancer TikTok « Tu as X/10 ? » | Construire une audience avant la sortie | Compte créé (nom réservé aussi sur Instagram) ; 10 scripts prêts ; rythme tenu de 3 vidéos/semaine pendant 4 semaines ; questions tirées du **lot hors ligne ou de questions retirées**, jamais du lot serveur actif | — | scripts-tiktok, marketing-design | non | M (continu) |

## Après publication (nice to have)

- [ ] T32 Changement de pseudo avec modération (liste de mots interdits + signalement) — dev-flutter, **Sécu**, M
- [ ] T33 Classement en cache (table remplie par pg_cron) quand `quiz_results` grossit — dev-flutter, **Sécu**, S
- [ ] T34 Classement entre amis (code d'invitation) — dev-flutter, **Sécu**, L
- [ ] T45 Gel par pub vérifié côté serveur : SSV AdMob (callback signé vers une Edge Function) + jeton à usage unique consommé par `grant_rewarded_freeze` (aujourd'hui borné à 1 gel/jour, voir `supabase/README.md`) — dev-flutter, **Sécu**, M
- [ ] T35 Ligues de 30 (montée/descente, reset le lundi) — dev-flutter, **Sécu**, L
- [ ] T36 Badges — dev-flutter, marketing-design, M
- [ ] T37 App Attest / Play Integrity si la triche devient réelle — dev-flutter, **Sécu**, L

Priorité juste après la sortie (avant, l'agrégat n'a pas de sens : ~15 testeurs en test fermé) :

| # | Statut | Tâche | Objectif | Livrable / critère de fin | Dépend de | Agent(s) | Sécu | Taille |
|---|---|---|---|---|---|---|---|---|
| T43 | à faire | « Tu fais mieux que X % des joueurs » | Comparaison sociale sur le défi du jour (top 3 n° 1, 2e temps) | RPC agrégée sur `quiz_results` du jour (Europe/Paris), défi du jour seulement ; rien affiché sous le seuil (D9) ; une ligne sur l'écran Résultats, jamais de donnée individuelle ; tests pgTAP + widget | T30, D9 | dev-flutter, securite | **oui** | M |
| T44 | à faire | % de joueurs par réponse (défi du jour) | Montrer la répartition des réponses après chaque question | Répartition renvoyée seulement après la réponse du joueur, même seuil que T43 ; tests | T43 | dev-flutter, securite | **oui** | M |

## Ordre recommandé et parallélisme

Piste **dev** (séquentielle, une PR à la fois) :
1. ~~T39 + T40~~ fait (petits correctifs ; T9, T10 et T11 faits)
2. ~~T19 → T20 → T21 → T22~~ fait (pubs avec ID de test, testées sur iPhone le 2026-11-30)
3. T12 → T13 (dès que le compte Apple est actif)
4. T14 → T15 → T38 (T38 dès que T16 atteint 500)
5. T18 → T23 (achat, comptes store requis)
6. T24 → T26 → T27 → T29 → T42 → T30
7. Après la sortie : T43 → T44

Pistes **en parallèle** dès maintenant :
- **Admin (Fares)** : T8 tout de suite ; recruter 15-20 testeurs Android (marge au-dessus de 12) pendant les étapes 2-3.
- **Contenu** : T16 fait (560 questions, PR #48), puis T17 et T38. Le classement ne s'ouvre pas au public avant 500+ questions. T41 (tri des signalements) chaque semaine.
- **Marketing** : T28 (icône, captures provisoires, marque) et T31 TikTok.
- **Légal** : T25 fait, site en ligne sur https://legal.quizzeo.workers.dev.

Compter au moins **3 semaines** entre le début de T29 et la sortie (14 jours de test fermé + délais de revue).

## Bloquant pour la publication (must-have)

- Comptes développeur actifs, contrats de paiement signés (T8).
- Suppression de compte dans l'app + révocation Sign in with Apple + lien web de suppression pour Google Play (T13).
- Consentement UMP avant toute pub personnalisée, ATT sur iOS (T19).
- Achat « sans pub » fonctionnel avec restauration, ou écran « sans pub » retiré de la version publiée (T23).
- Politique de confidentialité en ligne, App Privacy, Data safety, classification d'âge (T25, T27).
- Supabase en Pro, build release signé, aucune clé dans le dépôt (T26).
- Test fermé Google : 12 testeurs × 14 jours (T29).
- Défi n° 1 calé sur le jour de sortie (T42).
- Pas de perte de série (T10, fait), bonus rapidité juste en 4G (T11, fait), anti-abus minimal (T14), masquage des tricheurs (T15), 500+ questions serveur ou classement masqué (T16).
- Fiches stores complètes (T28).

Fortement recommandé mais non bloquant côté stores : liaison Apple/Google (T12), analytics + plantages (T24), lot hors ligne dédié (T17).

Nice to have : T39, T40, T32 à T37, T43, T44.

## Décisions ouvertes

| # | Décision | À trancher avant | Recommandation |
|---|---|---|---|
| D1 | « Sans pub » : achat unique ou abonnement, prix ; RevenueCat ou natif | T18 (début étape 3) | **Tranché dans l'ADR 0002** (accepté au merge) : achat unique non consommable à 3,99 €, RevenueCat, droit vérifié côté Supabase (webhook). |
| D2 | Analytics : PostHog (UE) ou Firebase Analytics | T24 (avant le test fermé) | **PostHog UE**, déjà recommandé par l'ADR 0001 (données en UE, pas de SDK Firebase en plus) ; plantages : Sentry (UE) ou Crashlytics seul. |
| D3 | Connexions proposées | T12 | **Apple sur iOS, Google sur iOS + Android**, en liaison du compte anonyme (jamais obligatoire pour jouer). Sign in with Apple sur Android non (flux web, peu utile). |
| D4 | CAPTCHA sur la connexion anonyme | T14 | **Limites de débit + purge d'abord** ; CAPTCHA (Turnstile/hCaptcha, nécessite une vue web dans Flutter) seulement si des abus apparaissent. |
| D5 | Compte Google Play : personnel ou organisation | T8 (maintenant) | **Personnel** sauf structure existante avec numéro D-U-N-S ; accepter le test fermé 12 × 14 j et recruter tôt. |
| D6 | Classement public au lancement | T30 | Ouvert **seulement si 500+ questions serveur** et T15 fait ; sinon onglet masqué ou « bientôt ». |
| D7 | Marque « Quizzéo » | T28 | Recherche d'antériorité INPI/EUIPO (classes 9 et 41) avant de payer les visuels définitifs ; dépôt si la voie est libre. |
| D8 | Ligues et badges | après publication | Repoussés après la sortie (T35, T36) ; CLAUDE.md mis à jour. |
| D9 | Seuil et forme de la comparaison sociale (« mieux que X % ») | T43 | **Défi du jour seulement**, affiché à partir de **50 joueurs** ce jour-là, arrondi à 5 % ; jamais sur les quiz libres. |
| D10 | Date de sortie (= défi n° 1) | T42 | Fixer la date une fois T29 lancé (≥ 3 semaines avant), plutôt un lundi ou mardi pour profiter de la semaine TikTok. |
| D11 | Durcir l'anti-récolte depuis T38 (un compte voit les 560 questions en 56 quiz, ~2 h 30 à 3 h avec les limites actuelles) | avant T30 (classement public) | **Tranché le 2026-12-01 (PR #59, appliquée en distant)** : critère « volume » dans `private.suspicious_players()` (plus de 50 quiz validés en 7 jours, examen manuel). Écartés : le plafond de 20 quiz par jour pour le classement, déjà couvert par le plafond de 1 000 XP par jour (240 au plus par quiz) ; le passage de 30 à 15 quiz commencés par heure, peu utile car le vrai frein est déjà de 20 quiz validés par heure et 10 abandons par jour (environ 2 h 30-3 h → 3 h 45 de récolte, contourné par un second compte) et gênant pour les gros joueurs. |

Décisions prises par Fares le 2026-11-26 (top 3 de différenciation, numérotées D1–D4 dans les échanges, distinctes des D ci-dessus) : signalement par **4 motifs fixes sans texte libre** ; champ **`source` court, sans URL** ; **défi n° 1 = jour de publication** (`challengeStartDay` provisoire, voir T42) ; **non-répétition en étape 2 après 500+ questions** (T38). À reporter dans « Décisions prises » de `CLAUDE.md`.

## Comment tenir ce plan à jour

- Une tâche = une branche (`feat/…`, `content/…`, `docs/…`) = une PR. Pas de merge automatique.
- Dans la PR qui termine une tâche : passer sa colonne **Statut** de « à faire » à « fait (PR #18) » (ou « en cours (PR #18) » à l'ouverture de la PR) ; pour les listes à cases, cocher `- [x]` et ajouter le lien de la PR.
- Nouvelle tâche : prendre le numéro suivant libre (T38…), ne jamais renuméroter.
- Décision tranchée : la retirer du tableau « Décisions ouvertes », l'ajouter dans « Décisions prises » de `CLAUDE.md` (avec la date) et, si elle est structurante, écrire un ADR dans `docs/decisions/`.
- Mettre à jour le **Statut global** (date, étape en cours) à chaque fin d'étape.

## Sources (consultées le 2026-11-26)

- Google Play, test fermé pour les nouveaux comptes personnels (12 testeurs, 14 jours) : https://support.google.com/googleplay/android-developer/answer/14151465
- Google Play, suppression de compte (lien web exigé) : https://support.google.com/googleplay/android-developer/answer/13327111
- Apple, suppression de compte 5.1.1(v) : https://developer.apple.com/help/app-review/guideline-reference/5-1-1-account-deletion , https://developer.apple.com/support/offering-account-deletion-in-your-app
- Apple TN3194, révocation des jetons Sign in with Apple : https://developer.apple.com/documentation/technotes/tn3194-handling-account-deletions-and-revoking-tokens-for-sign-in-with-apple
- Apple, nouveau questionnaire de classification d'âge (13+/16+/18+) : https://developer.apple.com/news/?id=ks775ehf
- AdMob Flutter, message IDFA / ATT via UMP : https://developers.google.com/admob/flutter/privacy/idfa
- Tarifs RevenueCat : https://www.revenuecat.com/pricing
