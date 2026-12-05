# Supabase (Quizzéo)

Projet Supabase en région Paris (`eu-west-3`), voir `docs/decisions/0001-backend.md`.
Structure générée par le CLI Supabase 3.x (`config.jsonc`, `migrations/`).

## Configuration de l'app

1. Copier `config/dev.example.json` en `config/dev.json` (ignoré par git).
2. Y mettre l'URL du projet et la clé **publishable** (`sb_publishable_...`),
   Dashboard > Project Settings > API Keys.
   Jamais de clé `sb_secret_...` ni `service_role` dans l'app ou le dépôt.
3. Lancer : `flutter run --dart-define-from-file=config/dev.json`
   (ou la configuration « Quizzéo (dev, Supabase) » dans VS Code).

Sans `config/dev.json`, l'app démarre en mode 100 % local. En debug, un
bandeau « Mode local » (coin haut gauche) le signale : pas de classement, pas
de synchro, questions du lot hors ligne. Jamais affiché en release.

## Connexion anonyme

Au démarrage, l'app réutilise la session enregistrée ou crée un compte anonyme
(`signInAnonymously`), en arrière-plan ; hors ligne, elle reste jouable en
local et réessaie au retour au premier plan. Session dans le Keychain / Keystore
(`lib/backend/secure_session_storage.dart`), purge locale :
`AuthService.purgeLocalSession()` (`lib/backend/auth_service.dart`).

Dashboard (projet Paris) : Authentication > Sign In / Providers > « Allow
anonymous sign-ins » activé ; limites de débit dans Authentication > Rate Limits.

### Liaison Apple (T12)

L'app lie le compte anonyme à Apple (`linkIdentityWithIdToken`, flux natif
iOS, `lib/backend/account_link.dart`) ; si l'identité Apple a déjà un compte,
elle propose de l'ouvrir (`signInWithIdToken`). Aucune donnée demandée à
Apple (ni e-mail ni nom). Réglages du Dashboard (projet Paris) :

- Authentication > Sign In / Providers > **Apple** : activé ; Client IDs :
  `com.pige.app` ; **Allow users without an email** activé. Clé secrète
  (fichier .p8) inutile pour le flux natif (seulement pour le flux web).
- Authentication > Sign In / Providers > **Allow manual linking** activé.

En local, `config.jsonc` fait de même (`external.apple`,
`enable_manual_linking`, `email_optional`).

### Liaison Google (T12b)

Même principe qu'Apple, sur Android et iOS (`google_sign_in` 7,
`GoogleIdentitySignIn` dans `lib/backend/identity_sign_in.dart`). **Une seule
identité par compte** (Apple ou Google, décision du 2026-12-05) : un compte
lié à Apple ne s'ouvre jamais sur Android, où le jeton Apple ne pourrait
pas être révoqué à la suppression (T13). Pas de déliaison dans l'app.
Imposé aussi au serveur : déclencheur `une_seule_identite` sur
`auth.identities` (`*_une_seule_identite.sql`, test pgTAP), qui refuse une
2e identité Apple/Google sur un compte, même par un appel direct à l'API
Auth. À vérifier après `db push --remote` : Supabase hébergé doit accepter
un déclencheur sur `auth.identities` (sinon, risque accepté : le joueur ne
nuit qu'à lui-même).

**Fournisseur Email désactivé** (local et Dashboard, audit T12b) : Pigé
n'en a pas besoin, et actif il permettrait de créer un compte avec l'e-mail
Google d'un autre joueur avant lui (pré-détournement par liaison
automatique sur e-mail vérifié).

Nonce : tiré une fois par lancement (`google_sign_in` ne s'initialise
qu'une fois), SHA-256 envoyé à Google, brut à Supabase : **ne pas** activer
« Skip nonce checks ». Google transmet toujours l'e-mail (et selon le
compte le nom et la photo) : Supabase les enregistre (`auth.users.email`,
`identity_data`) ; déclaré dans la politique de confidentialité.

Mise en place (Fares, une fois) :
1. Google Cloud Console (projet dédié Pigé) > API et services > Écran de
   consentement OAuth : type Externe, nom « Pigé », e-mail d'assistance,
   lien vers la politique de confidentialité, portées `openid`, `email`,
   `profile` seulement ; publier (pas de validation Google pour ces portées).
2. Identifiants > Créer un ID client OAuth, trois fois :
   - **Application Web** « Pigé Supabase » (aucune URI requise pour le flux
     natif) : c'est `GOOGLE_WEB_CLIENT_ID` ;
   - **iOS**, bundle ID `com.pige.app` : `GOOGLE_IOS_CLIENT_ID`, et son
     « iOS URL scheme » (ID inversé `com.googleusercontent.apps.…`) dans
     `ios/Flutter/GoogleSignIn.xcconfig` (local, ignoré ; modèle
     `GoogleSignIn.xcconfig.example`). `tool/check_config.sh` vérifie qu'il
     correspond à `GOOGLE_IOS_CLIENT_ID` (sinon plantage au clic) ;
   - **Android**, paquet `com.pige.app`, empreinte SHA-1 de la clé de
     signature : debug (keytool d'Android Studio, en anglais pour éviter
     un bug de format en français :
     `"/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/keytool"
     -J-Duser.language=en -list -v -keystore ~/.android/debug.keystore
     -alias androiddebugkey -storepass android`, ligne `SHA1:`) et, plus tard, celle de la
     clé d'envoi **et** celle de Play App Signing (Play Console > Intégrité
     de l'application). Un client Android par empreinte. Pas de valeur à
     copier dans l'app : Google reconnaît l'app à son paquet et sa signature.
3. `config/dev.json` (et `prod.json`) : `GOOGLE_WEB_CLIENT_ID`,
   `GOOGLE_IOS_CLIENT_ID`. Sans eux, le bouton Google n'apparaît pas.
   Pigé ne garde rien du SDK Google : il est déconnecté dès le jeton
   obtenu (le choix du compte est redemandé à chaque liaison).
4. Dashboard Supabase > Authentication > Sign In / Providers > **Google** :
   activé ; Client IDs : ID Web **puis** ID iOS, séparés par une virgule ;
   secret : celui du client Web (sert seulement au flux web, non utilisé) ;
   « Skip nonce checks » **désactivé**. « Allow manual linking » est déjà
   activé (T12). Authentication > Providers > **Email : désactivé**.
5. En local : `SUPABASE_AUTH_EXTERNAL_GOOGLE_CLIENT_ID="<web>,<ios>"` dans
   l'environnement avant `supabase start` (`external.google` de
   `config.jsonc`).
6. Test sur appareil : liaison, réinstallation puis « Continuer avec
   Google » (récupération), sur Android et sur iPhone.

### Anti-abus des comptes anonymes (T14)

Réglages du Dashboard (projet Paris, Authentication > Rate Limits),
**faits** (vérifié le 2026-12-01) :

| Limite | Valeur | Pourquoi |
|---|---|---|
| Anonymous sign-ins (par heure et par IP) | **30** | Plusieurs joueurs partagent souvent une IP (4G, wifi public) ; 30 suffit pour l'usage normal, un script est vite bloqué |
| Token refreshes (par 5 min et par IP) | **1 800** (défaut 150) | Beaucoup de joueurs derrière une même IP (CGNAT 4G, wifi d'école) : un refus (429) efface la session et l'app recrée un compte anonyme, progression serveur perdue |
| Sign-ups / sign-ins (par 5 min et par IP) | 30 (défaut) | Sans objet tant que seule la connexion anonyme existe |

Pas de CAPTCHA pour l'instant (décision D4 de `docs/plan.md`) : il
demanderait une vue web dans Flutter. À activer (Authentication > Attack
Protection, Turnstile) seulement si des créations massives apparaissent :
surveiller le nombre de comptes créés par jour,

```sql
select created_at::date as jour, count(*) from auth.users
 where is_anonymous group by 1 order by 1 desc limit 14;
```

Purge (`private.purge_inactive_anonymous_users()`, pg_cron chaque nuit à
03:40 UTC, migration `*_purge_anonymes.sql`) : supprime les comptes
**anonymes** inactifs depuis 30 jours s'ils n'ont jamais joué, 90 jours
sinon (activité = création, connexion, rafraîchissement de session,
dernier quiz). Jamais purgés : comptes liés à Apple/Google (T12, plus
anonymes) et acheteurs « sans pub » (ligne dans `entitlements`). Données
supprimées en cascade comme à la suppression de compte, 5 000 comptes au
plus par nuit. Côté app (`AuthService`), quand le rafraîchissement de
session est refusé, la dernière session connue est retentée : erreur
passagère (429, réseau, 5xx) → compte gardé, session remise dans le
stockage, mode local et nouvel essai au premier plan ou au lancement
suivant ; autre refus (compte purgé : `refresh_token_not_found`,
`session_not_found`, `user_not_found`…) → la session est effacée et un
nouveau compte anonyme est créé ; la progression affichée reste locale
jusqu'au prochain quiz, puis repart de celle du nouveau compte.

Tri volontairement prudent : tout autre 4xx (page d'erreur d'un proxy,
`refresh_token_already_used` hors de la fenêtre de réutilisation) compte
comme définitif et recrée un compte. Suppression du compte pendant
l'attente : la session est d'abord récupérée pour appeler `delete-account` ;
compte introuvable (seulement `refresh_token_not_found`,
`session_not_found`, `user_not_found`) → rien à supprimer sur le serveur ;
sinon erreur « réessaie » et rien n'est effacé en local. La remise en
stockage repose sur l'ordre des écouteurs (supabase_flutter avant
`AuthService`) : à revérifier à chaque mise à jour de supabase_flutter.

RevenueCat (Project settings > Restore behavior) : « Transfer to new App
User ID », pour qu'un acheteur dont le webhook n'a pas abouti (pas de ligne
`entitlements`, donc purgeable) retrouve son achat en restaurant.

Vérifier le job : `select * from cron.job_run_details where command like
'%purge_inactive_anonymous%' order by start_time desc limit 5;`

## Progression (`profiles`)

Une ligne par utilisateur, créée par trigger à l'inscription (migration
`*_profiles.sql`). Le client la **lit** seulement (RLS + GRANT select) ;
XP, série, gels et compteur de quiz sont écrits uniquement par
`submit_quiz()` (et, pour la série seulement, `validate_offline_day()` ;
pour les gels, `grant_rewarded_freeze()`).
Autre écriture client : `set_daily_goal(goal)` (1 à 3).

Sync (`lib/engagement/progress_sync.dart`) : en arrière-plan après connexion,
puis au retour au premier plan (au plus 1 fois par minute). Règle de fusion :
- `last_quiz_at` null (aucun quiz soumis au serveur, aucune journée validée
  hors ligne) : la progression locale est conservée telle quelle ;
- `last_quiz_at` renseigné : le serveur remplace XP, série, gels et compteur
  de quiz du jour en local (compteur : le plus grand des deux pour un même
  jour, car seul le 1er quiz hors ligne du jour est connu du serveur ; si
  le jour local est postérieur à celui du serveur, par exemple après une
  journée hors ligne refusée, le compteur local est gardé) ;
- l'objectif du jour est un choix local, envoyé par `set_daily_goal` à chaque
  changement et à chaque sync s'il diffère (donc réessayé après un échec) ;
- tant qu'un quiz ou une journée hors ligne attend d'être validé (files
  locales non vides), la progression locale, en avance, n'est pas remplacée.

## Quiz servis par le serveur (`start_quiz`, `next_question`, `answer_question`, `submit_quiz`)

Migrations `*_start_quiz.sql` (remplace l'ancienne signature à 5 paramètres
de `submit_quiz`), `*_temps_serveur.sql` (questions servies une à une,
temps de réponse mesuré par le serveur) et `*_questions_serveur.sql`
(questions actives seulement, identifiants jamais envoyés, réponse par
position). En mode Supabase avec une session,
un quiz se joue ainsi :

1. `start_quiz(mode, category default null)` : `mode` = `daily` (défi du
   jour), `category` (catégorie obligatoire) ou `mix`. Tire 10 questions
   **actives** (`questions.active`),
   réponses mélangées par le serveur (pour chaque joueur et chaque
   question), mais ne renvoie que **la question 1** (`questions: [q1]`,
   `total: 10`, `position: 1`, `seconds_left: 30`), **sans bonne réponse,
   ni explication, ni identifiant** (chaque question porte sa `position`),
   et
   note son heure d'envoi (`served_at`). Enregistre la session (questions
   tirées, heure de départ serveur), valable **30 min**.
   Limites (`PT429`) : 30 quiz commencés par heure (soumis ou non) et
   10 quiz non soumis (abandonnés) par jour Europe/Paris. `P0002` s'il y a
   moins de 10 questions pour ce mode (ou profil absent).
   **Défi du jour : une seule session par joueur et par jour** (index unique
   `quiz_sessions (user_id, challenge_day) where mode = 'daily'`). Un nouvel
   appel le même jour **reprend** cette session (`resumed: true`) : même
   `quiz_id`, mêmes questions, même ordre des réponses, et pour chaque
   question déjà répondue `answer: { choice, correct, correct_choice,
   explanation, source, time_ms }`, suivie de la question en cours (`answer: null`,
   `position` = son numéro) ; les questions suivantes ne sont pas renvoyées.
   L'app reprend à la question en cours. Si elle avait déjà été servie, elle
   garde son `served_at` d'origine : plus de 33 s après, elle compte en
   temps écoulé (voulu : sinon fermer l'app donnerait un temps illimité pour
   chercher) ; `seconds_left` (calculé par le serveur depuis `served_at`,
   0 à 30) sert de point de départ au chrono de l'app. Tout répondu :
   `position: null`, l'app passe aux résultats. La session du défi reste reprenable
   jusqu'à minuit (Europe/Paris), au moins 30 min après le départ ; une
   reprise ne compte dans aucune limite. Défi déjà soumis : erreur `23505`
   « défi du jour déjà joué », détail `{"score": n, "total": 10}`.
2. `next_question(quiz_id)` : question suivant la dernière question
   répondue (`{ quiz_id, total, position, seconds_left, question }`, sans bonne réponse ni
   explication), et note son `served_at`. **Refusée (`22023`) tant que la
   question 1 n'a pas de réponse**, quand les 10 sont répondues, sur un quiz
   expiré, soumis ou d'un autre joueur. Idempotente : rappeler (réponse
   perdue par le réseau) renvoie la même question sans changer son
   `served_at` (`seconds_left` diminue). `security definer`, EXECUTE pour
   `authenticated` seulement. Si la position reçue n'est pas celle attendue
   (quiz avancé sur un autre appareil), l'app propose seulement « Quitter ».
3. `answer_question(quiz_id, position, choice, time_ms)` : `position` =
   numéro de la question en cours (1 à 10), `choice` = position affichée
   de la réponse (0 à 3, `null` si temps écoulé). Questions dans l'ordre
   et déjà servies : la question n'est cherchée que parmi les questions
   servies, donc une position hors du quiz et une question pas encore
   servie donnent **la même erreur** (`22023` « question non servie »). Réponse horodatée par le serveur et définitive (un
   réessai renvoie la correction déjà enregistrée, même avec un autre
   `choice` ; refusé une fois le quiz soumis). **Temps mesuré par le
   serveur** : temps serveur = `now() - served_at` (gardé dans
   `elapsed_ms`) ; temps officiel (`time_ms`) = min(`time_ms` déclaré de 500
   à 30 000 ms, temps serveur), au moins 500 ms (il peut donc dépasser de
   moins de 500 ms un temps serveur très court). Temps serveur > 30 s + 3 s
   de tolérance : réponse enregistrée en **temps écoulé** (choix ignoré,
   fausse, 30 000 ms). Renvoie `{ …, correct, timed_out, time_ms,
   correct_choice, explanation, source }`, affichés après chaque réponse.
4. `submit_quiz(quiz_id)` : exige un quiz servi à ce joueur avec ses 10
   réponses enregistrées, une durée totale plausible (somme des temps
   officiels ≤ durée serveur + 1 s + 10 × 500 ms : un joueur très rapide
   n'est jamais refusé) et une dernière réponse
   de moins de **6 h**. Le score officiel se calcule sur les réponses
   enregistrées. **Bonus rapidité** seulement si temps officiel < 10 s **et**
   temps serveur ≤ 10 s + 2 s. Double soumission : résultat déjà enregistré
   (`duplicate: true`).

Tolérances réseau : le temps serveur compte aussi le trajet de la question
vers l'app et celui de la réponse vers le serveur (quelques centaines de ms
en 4G, 1 à 2 s sur un réseau faible). 2 s pour le bonus (un tricheur gagne
au plus 2 s de recherche par question) et 3 s avant le temps écoulé (une
réponse donnée à 29 s sur un réseau lent reste valable). Un script ne voit
plus qu'une question à la fois et ne peut plus chercher les réponses avant
de jouer.

Vérification réseau lent (T11, 2026-11-27) : simulateur iPhone 15 Pro (iOS,
Xcode 27.2) + Network Link Conditioner sur le Mac, profil **3G** (~100 ms de
délai, ~780 kbit/s), projet Supabase distant : réponses en moins de 10 s,
**bonus rapidité accordé** par `submit_quiz`, aucun message de refus.
Mesure (T11, 2026-12-01) : simulateur iPhone (Network Link Conditioner) et
émulateur Android 14 (`-netspeed umts -netdelay umts`), réseau lent, projet
distant, 20 réponses : délai réseau **médiane 111 ms, p95 279 ms, pire cas
286 ms**, 0 bonus perdu. Tolérance de 2 s gardée. Même requête pendant le
test fermé (T29) sur les sessions des testeurs, en remplaçant le filtre par
la période voulue (`supabase db query --remote --read-only "…"`) :

```sql
-- Délai réseau par réponse = temps serveur - temps déclaré (sessions < 2 j).
select count(*) as reponses,
       percentile_cont(0.5)  within group (order by elapsed_ms - time_ms) as mediane_ms,
       percentile_cont(0.95) within group (order by elapsed_ms - time_ms) as p95_ms,
       max(elapsed_ms - time_ms) as pire_ms,
       count(*) filter (where time_ms < 10000 and elapsed_ms > 12000) as bonus_perdus
  from public.quiz_session_questions
 where answered_at > now() - interval '1 hour' and time_ms < 30000;
```

Le serveur recalcule score, XP (barème de `CLAUDE.md`), série et gels
(jour calendaire **Europe/Paris**), compteur du jour et `last_quiz_at`, puis
renvoie `{ score, total, xp_gained, xp_capped, duplicate, profile }`. Le
profil renvoyé remplace la progression locale (règle de fusion ci-dessus).
Plafonds conservés : 240 XP par quiz, 3 000 par jour (au-delà : série et
objectif sans XP), 20 quiz validés par heure (`PT429`).

Défi du jour : table `daily_challenges(day, question_ids)`, créée à la
demande par `ensure_daily_challenge(day)` (fonction interne, idempotente,
questions actives seulement, évite si possible les questions des 7 derniers
jours). Identique pour tous. Si une question du défi a disparu ou est
devenue inactive, elle est remplacée (question active tirée au hasard, en
fin de liste) au prochain appel ; les sessions déjà commencées gardent la
leur.

**Ne jamais supprimer une question en base** : la corriger (`update`) ou la
**désactiver** (`active = false`, plus jamais tirée par `start_quiz` ni
`ensure_daily_challenge`). Une question servie dans les 2 derniers jours est
référencée par `quiz_session_questions` (clé étrangère, index
`question_id`) et sa suppression échoue ; une suppression réussie
fausserait le défi du jour et l'historique.

Purge : `purge_quiz_sessions()` (fonction interne) efface les sessions de
plus de 2 jours, réponses comprises ; lancée chaque jour à 03:30 UTC par
`pg_cron` (job `purge-quiz-sessions`, extension activée par la migration ;
`select * from cron.job_run_details order by start_time desc limit 5;` pour
vérifier). `start_quiz` purge aussi les anciennes sessions du joueur.
`quiz_results` n'est pas touché.

Erreurs : `22023` entrée invalide (quiz non servi, expiré, déjà soumis,
question non servie, `next_question` avant réponse ou après la 10e,
`quiz_id` d'un autre joueur), `P0002` profil absent
ou pas assez de questions, `PT429` trop de quiz, `23505` défi du jour déjà
joué (`start_quiz`), `42501` non authentifié. L'app traite
`22023`, `22P02`, `22003`, `23505` et `P0002` comme définitifs (quiz
abandonné, la file n'est jamais bloquée) ; les autres erreurs sont réessayées.

Repli local : hors ligne, serveur lent (plus de 6 s), `PT429`, `P0002` ou
sans session, l'app joue le **lot hors ligne** (`assets/questions.json`,
jamais servi par le serveur ; 3 questions par catégorie : un quiz local par
catégorie n'en a que 3) ; après un
échec (délai, réseau, `PT429`), elle ne rappelle pas `start_quiz` pendant
1 min. Défi déjà joué (`23505`) : pas de repli, l'app affiche « Tu as déjà
joué le défi du jour » et marque le défi comme joué sur l'accueil (avec le
score du serveur). Ces quiz
ne comptent pas au classement et ne sont jamais soumis (un message
l'indique) ; s'ils valident la journée, elle est gardée par
`validate_offline_day` (section Série hors ligne). Si la connexion tombe pendant un quiz servi, la réponse est
gardée et l'app propose « Réessayer » ou « Quitter » ; de même si la
question suivante ne se charge pas (« Question suivante » appelle
`next_question`, le chrono local de 30 s démarre à la réception). Si `submit_quiz`
échoue (réseau), seul l'identifiant du quiz va dans la file locale
(`lib/data/pending_quiz_repository.dart`, clé `pending_quizzes_v2`),
renvoyée au sync suivant ; `AuthService.purgeLocalSession()` la vide.

Tables (RLS activé, aucune policy ni GRANT client sauf mention) :
- `questions` : contenu et bonne réponse ; ni `anon` ni `authenticated` ne
  lisent `correct_index`.
- `daily_challenges`, `quiz_sessions`, `quiz_session_questions` : défi du
  jour, quiz servis et réponses enregistrées.
- `quiz_results` : un quiz validé par ligne (jour, score, XP comptée et
  avant plafond) ; lecture de ses propres lignes, aucune écriture client.
  Alimente le classement hebdo.

Limites connues :
- un quiz joué hors ligne donne de l'XP en local seulement : le profil
  serveur la remplace au sync suivant (voulu : seul le serveur accorde de
  l'XP). La série et le compteur du jour sont conservés par
  `validate_offline_day` (section suivante), dans ses limites ;
- le défi du jour ne se joue qu'une fois par compte et par jour, mais un
  nouveau compte anonyme peut le rejouer (effet borné par les plafonds
  d'XP et le classement) ;
- les bonnes réponses du lot hors ligne restent lisibles dans l'APK (sans
  effet : ces quiz ne sont jamais soumis et ces questions ne sont jamais
  servies) ;
- un quiz dont la dernière réponse arrive après 30 min est perdu (défi du
  jour : après minuit) ;
- défi du jour entièrement répondu mais jamais soumis (app fermée avant
  l'écran Résultats) : la reprise le termine, mais `submit_quiz` le refuse
  si la dernière réponse date de plus de 6 h ;
- défi commencé juste avant minuit et fini après : il compte pour le jour
  de la dernière réponse ;
- reprise du défi : la question affichée au moment de la fermeture garde
  son chrono serveur (`seconds_left`) ; à 0, l'app l'envoie aussitôt en
  temps écoulé ;
- l'XP affichée en fin de quiz est d'abord calculée par l'app, puis
  remplacée par `xp_gained` dès que `submit_quiz` répond (sur un réseau très
  lent, le serveur peut refuser un bonus rapidité ; un message l'indique).
  Si la validation est différée (hors ligne), le profil serveur corrige
  l'XP au sync suivant.

Migration `*_temps_serveur.sql` : supprime les sessions non soumises
créées par l'ancien `start_quiz` (elles avaient reçu leurs 10 énoncés) ; les
joueurs concernés recommencent leur quiz ou leur défi du jour.

## Non-répétition sur 30 jours (T38)

Migration `*_non_repetition.sql`, données dans le schéma `private` (aucun
accès client).

- `private.question_history (user_id, question_id, seen_at)` : dernière fois
  qu'une question a été **servie** à un joueur (heure serveur). Remplie par
  un déclencheur sur `quiz_session_questions` quand `served_at` est
  renseigné (`start_quiz` pour la question 1, `next_question` pour les
  suivantes), défi du jour compris. Une question jamais affichée (quiz
  abandonné avant) n'est pas marquée vue. Une ligne par question, rafraîchie
  à chaque service.
- `start_quiz` (modes mix et catégorie) tire d'abord, au hasard, les
  questions jamais vues ou vues il y a plus de 30 jours. Si le stock est
  épuisé (ex. une catégorie de 80 questions après 8 quiz), il complète avec
  celles vues il y a le plus longtemps : le quiz fait toujours 10 questions.
- Défi du jour inchangé : même quiz pour tous, sans tenir compte de
  l'historique (ses questions comptent comme vues pour les quiz suivants).
- Purge pg_cron `purge-question-history` (03:45 UTC) :
  `private.purge_question_history()` supprime les lignes de plus de 30 jours.
  Historique supprimé avec le compte (cascade).
- Volume : au plus une ligne par joueur et par question vue en 30 jours.

Suivi (SQL Editor) : questions vues par joueur actif, pour savoir quand le
stock devient trop juste.

```sql
select user_id, count(*) as vues_30j from private.question_history
 group by user_id order by vues_30j desc limit 20;
select pg_size_pretty(pg_total_relation_size('private.question_history'));
```

Ordre de grandeur : ~1,5 M lignes (~200 Mo) pour 10 000 joueurs actifs ;
tient sur le plan Pro, pas sur le Free (500 Mo au total).

**Effet sur la récolte des réponses** : sans répétition, un compte voit
les 560 questions (avec la bonne réponse après chaque réponse) en 56 quiz
mix, contre ~390 quiz avec un tirage au hasard. Les limites existantes
(20 quiz validés par heure, 10 abandonnés par jour ; un quiz abandonné
révèle aussi les réponses) imposent environ 2 h 30 à 3 h à un compte. Le volume de questions n'est donc plus la parade principale :
elle passe au repérage des comptes suspects (T15, avec le critère
« volume » de D11) et à l'anti-abus (T14). Décision D11 dans `docs/plan.md`.

## Série hors ligne (`validate_offline_day`)

Migration `*_serie_hors_ligne.sql`. Un quiz local (lot hors ligne, jamais
soumis) qui valide la journée en mode Supabase est mémorisé dans une file
locale (`lib/data/pending_offline_day_repository.dart`, clé
`pending_offline_days_v1` : compte connecté, heure de fin) ; au sync suivant,
l'app appelle `validate_offline_day(played_at)` **avant** d'appliquer le
profil serveur. Les deux files (quiz servis, journées hors ligne) sont
envoyées dans l'ordre joué. Entrée d'un autre compte ou de plus de 6 h :
abandonnée sans envoi. Sans session au moment du quiz : rien n'est mémorisé.
`AuthService.purgeLocalSession()` vide aussi cette file. Mode 100 % local :
inchangé.

`validate_offline_day(played_at timestamptz)` : `security definer`,
`search_path = ''`, EXECUTE pour `authenticated` seulement. Elle appelle
`private.validate_offline_day(uid, played_at, as_of)` avec `auth.uid()` et
`now()` : schéma `private` non exposé par l'API, aucun usage ni EXECUTE
client ; `as_of` permet aux tests de fixer l'heure. Valide le jour
(Europe/Paris) de `played_at` avec les règles de `submit_quiz` (jours
manqués couverts par les gels, sinon série perdue, gels conservés),
incrémente le compteur du jour et avance `last_quiz_at`. **Aucune XP, aucune
ligne dans `quiz_results`** (donc aucun effet sur le classement ni sur les
plafonds d'XP), **aucun gel gagné**. Verrou `for update` sur le profil.
Retour : `{ validated, reason, day, profile }` (profil au format de
`submit_quiz`).

- `22023` (définitif, l'app abandonne l'entrée) : `played_at` manquant, dans
  le futur (au-delà de 5 min de décalage d'horloge), de plus de 6 h, ou jour
  hors de la veille et d'aujourd'hui ; `42501` non authentifié (`anon`
  refusé) ; `P0002` profil absent.
- Refus propres (`validated: false`, profil renvoyé inchangé) :
  `already_validated` si le jour est déjà validé (quiz servi, appel
  précédent : idempotent) ou antérieur au dernier jour validé (le passé
  n'est pas réécrit) ; `limit` si 3 jours ont déjà été validés hors ligne
  sur les 7 jours finissant au jour du quiz (la veille a donc sa propre
  fenêtre). Un jour hors ligne aussi validé par un quiz servi (ligne dans
  `quiz_results`, index `quiz_results_day_user_idx`) ne compte pas.
- Table `offline_days (user_id, day)` : jours validés ainsi (idempotence,
  plafond), RLS sans policy, aucun GRANT client ; lignes de plus de 14 jours
  purgées à chaque validation.

Abus (inhérent au hors ligne) : rien ne prouve qu'un quiz a été joué, un
joueur peut donc valider sa série **sans jouer** en appelant la RPC. Bornes :
1 validation par jour, aujourd'hui ou la veille seulement, jamais de gel ni
d'XP ni de place au classement, et au plus **3 jours sur 7** : une série ne
tient pas durablement sans quiz servi. Un appel refusé n'écrit rien (les
limites de débit de l'API s'appliquent). Piste plus stricte si besoin :
exiger un quiz servi la veille ou l'avant-veille.

Limites :
- sur un même appareil, la journée hors ligne passe toujours avant un quiz
  servi plus récent (même file, ordre joué). Mais si un **autre appareil** a
  déjà validé le lendemain, une veille jouée hors ligne arrive trop tard
  (jour antérieur au dernier jour validé) : elle compte comme manquée (gel
  consommé ou série perdue) ;
- au-delà de 6 h sans connexion, ou au 4e jour hors ligne sur 7, la journée
  n'est plus validée et le profil serveur remplace la série locale ;
- `last_quiz_at` avancé par la RPC : `submit_quiz` date un quiz servi de
  `greatest(dernière réponse, last_quiz_at)`. Un quiz servi fini avant le
  quiz hors ligne mais envoyé après (autre appareil, ou réseau revenu plus
  tard) est donc daté de l'heure du quiz hors ligne, voire d'aujourd'hui
  alors que sa dernière réponse date de la veille (XP du jour, classement
  de la semaine). Effet faible aujourd'hui ; **à revoir avant les badges et
  les ligues** (jour d'un quiz servi = jour de sa dernière réponse) ;
- rattrapage de la veille seulement entre 0 h et 6 h (Paris) : `played_at`
  doit dater de moins de 6 h. Une veille jouée à 23 h et envoyée à 7 h est
  refusée (`22023`) et compte comme manquée. **À revoir avant les badges et
  les ligues** si des séries longues deviennent un enjeu ;
- tant que la migration n'est pas poussée, l'appel échoue (erreur
  passagère) : l'entrée est gardée jusqu'à 6 h, puis abandonnée.

## Source de l'explication (`questions.source`)

Migration `*_source_explication.sql` (décision D2). Colonne `source` :
libellé **court** de la source du fait (« Larousse », « Insee »,
« Britannica », « NASA »), **sans URL** au MVP, jamais ajouté au texte de
l'explication. Double contrôle : `tool/generate_seed.dart`
(`validateSource`) fait échouer la génération du seed avec l'id et la valeur
fautive, et la contrainte `questions_source_check` refuse en base la même
chose : vide, plus de 60 caractères, espace au début ou à la fin, `://`,
caractère de contrôle (saut de ligne, tabulation…). Nullable : sans source, l'app n'affiche rien ; sinon
« Source : Larousse » en petit sous l'explication (quiz et récap des
réponses).

**Jamais envoyée avant la réponse** (elle peut trahir la bonne réponse) :
comme l'explication, elle n'est renvoyée que dans la correction, `source`
de `answer_question` (réponse ou temps écoulé) et de l'objet `answer` des
questions déjà répondues (`served_question_json`, reprise du défi par
`start_quiz`). `start_quiz` (question en cours) et `next_question` ne
l'envoient jamais ; `submit_quiz` ne renvoie aucun contenu de question.
Colonne illisible par l'API (aucun GRANT sur `questions`). Test :
`tests/source_explication_test.sql`.

## Signalements de questions (`report_question`)

Migration `*_question_reports.sql`. Après sa réponse à une question d'un
quiz **servi**, le joueur peut la signaler (lien « Signaler » sous
l'explication ; jamais en quiz local). 4 motifs fixes, pas de texte libre :
`fausse` (Réponse fausse), `ambigue` (Question ambiguë), `faute` (Faute ou
coquille), `autre`.

`report_question(p_quiz_id, p_position, p_reason)` : `security definer`,
EXECUTE pour `authenticated` seulement. L'app n'envoie que la session et la
position (1 à 10) ; le serveur retrouve la question (servie à ce joueur et
**déjà répondue**) et ne renvoie jamais son identifiant. Retour
`{ "reported": true }`, identique pour un doublon (aucune nouvelle ligne,
motif d'origine gardé). Erreurs : `22023` motif invalide ou « question
introuvable » (même erreur pour un quiz d'un autre joueur, purgé, une
position non servie ou sans réponse), `PT429` au-delà de **20 signalements
par joueur et par jour** (Europe/Paris), `42501` non authentifié.
Signalable tant que la session existe (purge après 2 jours).

Table `question_reports` (RLS sans policy, aucun GRANT client, aucun droit
client sur la séquence `question_reports_id_seq`) : `question_id` (clé
étrangère vers `questions`, pas vers la session : le signalement survit à la
purge), `user_id` (`on delete set null` : gardé après suppression du
compte), `reason`, `created_at`, unique `(user_id, question_id)` (les lignes
à `user_id` null ne se gênent pas).

**Conservation (RGPD) : 90 jours rattachés au compte.** Au-delà,
`purge_question_reports()` (fonction interne) met `user_id` à null : motif
et question gardés, joueur oublié. Lancée chaque jour à 03:35 UTC par
`pg_cron` (job `purge-question-reports`, même mécanisme que
`purge-quiz-sessions`). Sans effet sur le plafond (jour en cours) ; un
joueur peut de nouveau signaler une question 90 jours après.

**Aucune question n'est jamais désactivée automatiquement à partir des
signalements** : le tri est manuel (requêtes ci-dessous), la correction
passe par `questions.json`. Un faux compte anonyme ne peut donc rien retirer
du jeu ; si des abus apparaissent, activer le CAPTCHA sur la connexion
anonyme (voir « À faire avant la publication »).

Trier les signalements (SQL Editor du Dashboard, ou `supabase db query`),
d'abord par nombre de joueurs distincts :

```sql
select r.question_id,
       count(distinct r.user_id) as joueurs,
       count(*) as signalements,
       count(*) filter (where r.reason = 'fausse')  as fausse,
       count(*) filter (where r.reason = 'ambigue') as ambigue,
       count(*) filter (where r.reason = 'faute')   as faute,
       count(*) filter (where r.reason = 'autre')   as autre,
       max(r.created_at) as dernier,
       q.active,
       q.question,
       q.answers[q.correct_index + 1] as bonne_reponse,
       q.explanation
  from public.question_reports r
  join public.questions q on q.id = r.question_id
 group by r.question_id, q.active, q.question, q.answers, q.correct_index,
          q.explanation
 order by joueurs desc, signalements desc, dernier desc;
```

`joueurs` ignore les signalements détachés (plus de 90 jours ou compte
supprimé), comptés seulement dans `signalements`. Variante plus fiable :
ne garder que les comptes ayant soumis au moins un quiz (écarte les comptes
anonymes créés pour signaler en masse), en ajoutant avant le `group by` :

```sql
 where exists (select 1 from public.quiz_results qr
                where qr.user_id = r.user_id)
```

Correction : modifier la question dans `supabase/questions/questions.json`
(ou l'en retirer pour la désactiver), régénérer le seed
(`dart run tool/generate_seed.dart`) puis l'exécuter en distant :
`supabase db query --remote -f supabase/seed.sql` (`--include-seed` ne
relance pas un seed modifié). Les signalements traités peuvent ensuite
être supprimés (`delete from public.question_reports where question_id = …`).

## Classement hebdo (`weekly_leaderboard`)

Migration `*_weekly_leaderboard.sql`. Classement **global** de la semaine en
cours, du lundi 00:00 au dimanche 23:59 (Europe/Paris, changement d'heure
compris), calculé uniquement sur l'XP **comptée** de `quiz_results` (après
plafonds) : le score officiel du serveur, jamais une valeur du client.
**Plafond propre au classement** : 1 000 XP par joueur et par jour au plus
(`least(sum(xp), 1000)` par jour, puis somme sur la semaine) ; l'XP du profil
n'est pas touchée (plafond de `submit_quiz` : 3 000 par jour).

`weekly_leaderboard(max_entries default 50)` (1 à 100, ramené dans
l'intervalle), `security definer`, EXECUTE pour `authenticated` seulement
(`anon` refusé, `42501`). Retour :

```json
{ "week_start": "2026-11-23", "week_end": "2026-11-29",
  "ends_at": "2026-11-29T23:00:00+00:00",
  "entries": [{ "rank": 1, "display_name": "Joueur482913", "xp": 630, "is_me": false }],
  "me": { "rank": 12, "xp": 380, "display_name": "Joueur000123" } }
```

- `me` est renvoyé même hors du top ; `rank` y vaut `null` sans XP cette
  semaine. Seuls les joueurs avec au moins 1 XP sont classés.
- Ex-aequo : même rang (1, 2, 2, 4) ; ordre d'affichage stable : XP
  décroissante, puis le premier à avoir atteint ce total (heure serveur du
  dernier quiz rapportant de l'XP), puis identifiant (jamais exposé).
- Aucune donnée personnelle : ni identifiant, ni série, ni date de jeu ;
  `profiles` reste lisible uniquement par son propriétaire.
- `profiles.display_name` : pseudo public **unique** (index unique sur
  `lower(display_name)`, casse ignorée), généré à l'inscription par
  `generate_display_name()` (`Joueur` + 6 chiffres aléatoires, sans lien avec
  l'uid ; 10 essais, puis 10 à 9 chiffres, sinon erreur ; `handle_new_user()`
  réessaie 3 fois en cas de course entre deux inscriptions). Comptes existants
  remplis ligne par ligne par la migration, sans doublon. 3 à 20 caractères : lettres (accents compris),
  chiffres, espace, `_`, `-`, `.`, sans espace au bord. Pas encore
  modifiable par le joueur (future RPC, avec modération).
- Index `quiz_results (day, user_id) include (xp, submitted_at)` : agrégation
  de la semaine en parcours d'index seul. Calcul à chaque appel (suffisant au
  lancement ; à mettre en cache ou matérialiser si le volume grossit).
- `leaderboard_week_start(at)` et `generate_display_name()` : fonctions
  internes, non exposées aux clients.

App (`lib/leaderboard/leaderboard_controller.dart`) : chargé à l'ouverture de
session, rechargé après chaque quiz validé par `submit_quiz` (toujours), par
tirage (ignoré moins de 10 s après un chargement réussi) et à l'ouverture de
l'onglet (s'il date de plus d'une minute). Mode local : message
« Classement indisponible », aucun faux classement. Hors ligne : dernier
classement chargé avec un bandeau, sinon message et « Réessayer ».

### Comptes suspects (T15)

Migration `*_comptes_suspects.sql`, tout dans le schéma `private` (non
exposé par l'API, aucun droit client : un joueur ne peut pas savoir qu'il est
repéré ou masqué).

- `private.quiz_answer_stats` : temps de réponse **mesurés par le serveur**
  (`elapsed_ms`) de chaque quiz validé (médiane, minimum, 90e centile,
  écart-type), rempli par un déclencheur
  sur `quiz_results` (les sessions sont purgées après 2 jours, ce résumé
  reste ; supprimé avec le résultat, donc avec le compte).
- `private.suspicious_players(since, min_quizzes, max_median_ms, max_errors,
  max_quizzes_7d)` : deux critères, un seul suffit, listés dans `reasons`.
  - **`rapide`** (T15 ; par défaut 30 jours, 5 quiz, 2 000 ms, 1 erreur) :
    au moins `min_quizzes` **quiz suspects** depuis `since`. Quiz suspect :
    au plus `max_errors` erreurs et temps médian **inférieur à**
    `max_median_ms`. On compte les quiz suspects au lieu d'exiger que tous
    le soient : un quiz raté exprès ne fait pas sortir de la liste.
  - **`volume`** (D11 ; par défaut 50) : **plus de** `max_quizzes_7d` quiz
    validés sur les 7 derniers jours (plus de 7 par jour, l'objectif du jour
    va de 1 à 3). Vise la récolte des réponses : un récolteur répond au
    hasard et lentement, le critère « rapide » ne le voit pas. Un joueur
    très assidu peut aussi y tomber : à vérifier à la main avant de masquer.

  Colonnes d'examen : motifs, quiz suspects, chronométrés, parfaits, quiz
  sur 7 jours, médiane des médianes, quiz le plus rapide, écart-type médian
  (un bot répond à intervalle quasi fixe), dernier quiz (tous quiz
  confondus, hors fenêtre `since` comprise), déjà masqué. Les colonnes de
  temps sont vides pour un compte listé seulement pour le volume sans quiz
  chronométré. La fenêtre « volume » suit `now()`, pas `since`. Tri :
  deux motifs d'abord. Lecture seule, ne masque rien.
- `private.leaderboard_hidden` : joueurs masqués. `weekly_leaderboard` les
  retire du classement des autres (top et rangs) ; le joueur masqué continue
  de s'y voir, classé parmi les joueurs visibles (masquage discret). Son XP,
  sa série et sa progression ne changent pas.
- **Règle pour tout futur classement** (amis, ligues T35) : exclure les
  joueurs pour qui `private.is_leaderboard_hidden(user_id)` est vrai (sauf
  le joueur qui regarde), avec un test pgTAP par classement.

Procédure (chaque semaine avec le tri des signalements, ou si un score
paraît anormal), dans le SQL Editor du Dashboard ou avec
`supabase db query --remote` (pas `--read-only` : le rôle lecture seule n'a
pas le droit d'exécuter `suspicious_players`) :

```sql
-- 1. Repérer (ajuster les seuils si besoin).
select * from private.suspicious_players();
-- select * from private.suspicious_players(since => now() - interval '7 days', min_quizzes => 10);

-- 2. Vérifier à la main : régularité des temps, heures de jeu, volume.
select qr.submitted_at, qr.score, qr.total, qr.xp,
       s.median_elapsed_ms, s.min_elapsed_ms, s.p90_elapsed_ms, s.stddev_elapsed_ms
  from public.quiz_results qr
  left join private.quiz_answer_stats s on s.quiz_id = qr.id
 where qr.user_id = '<uuid>'
 order by qr.submitted_at desc limit 50;

-- 3. Masquer (motif court, pour s'en souvenir).
insert into private.leaderboard_hidden (user_id, reason)
values ('<uuid>', '100 % en 0,9 s sur 12 quiz')
on conflict (user_id) do update set reason = excluded.reason;

-- Lever le masquage (erreur, contestation).
delete from private.leaderboard_hidden where user_id = '<uuid>';

-- Liste des masqués.
select h.*, p.display_name from private.leaderboard_hidden h
  join public.profiles p on p.id = h.user_id order by h.hidden_at desc;
```

Pas de masquage automatique : un joueur très fort et rapide reste possible,
la décision est humaine. Le temps serveur comprend la latence réseau ; un
tricheur qui attend volontairement 2 s par question passe sous le radar
(le volume de questions freine la récolte des réponses, moins depuis T38 : voir § Non-répétition) ; sa
régularité (écart-type faible) reste visible à l'examen. Limites assumées :
le joueur masqué voit qu'il a disparu depuis un second compte, et supprimer
puis recréer son compte annule le masquage (droit à l'effacement).
Vérifier en distant après `supabase db push --remote` :
`select has_table_privilege('authenticated', 'private.leaderboard_hidden', 'select');`
doit renvoyer une erreur ou `false`.

### À faire avant la publication

- Comptes anonymes en prod : limites de débit vérifiées dans le Dashboard
  (voir « Anti-abus des comptes anonymes », T14) ; captcha seulement si des
  abus apparaissent. Aussi le recours si des signalements de questions
  abusifs apparaissent (plafond actuel : 20 par compte et par jour).
- Classement en cache (table remplie par `pg_cron`, par exemple chaque
  minute) quand le volume de `quiz_results` grossit.
- Politique de confidentialité : indiquer que le classement révèle
  l'activité (pseudo et XP de la semaine) des joueurs du top. Données
  collectées à lister, dont : signalements de questions (motif, question,
  90 jours rattachés au compte).

## Gel par pub récompensée (`grant_rewarded_freeze`)

Migration `*_gel_pub.sql` (T22). L'app appelle `grant_rewarded_freeze()`
(authenticated seulement, `security definer`, sans paramètre) seulement
quand le SDK AdMob signale la récompense (`onUserEarnedReward`, vidéo
regardée jusqu'au bout) ; la logique est dans
`private.grant_rewarded_freeze(uid, as_of)` (heure fixée par les tests).

- Jours manqués appliqués d'abord, jusqu'à la veille (même règle que
  `settleStreak`) : les gels sont « paresseux » côté serveur (consommés au
  quiz suivant), alors que l'appareil les consomme dès l'ouverture. Assez de
  gels : consommés, `last_played_day` passe à la veille ; sinon série à 0,
  gels gardés.
- Puis +1 gel, sauf refus « propre » : `daily_limit` (gel déjà obtenu
  aujourd'hui, Europe/Paris) ou `full` (2 en réserve). Un refus `full`
  n'utilise pas le gel du jour.
- Retour : `{ granted, reason, profile }` (mêmes champs que `submit_quiz`).
- Table `freeze_grants (user_id, day)` : 1 ligne par gel obtenu, RLS sans
  policy, aucun GRANT client ; lignes de plus de 30 jours purgées.

App (`lib/ads/rewarded_ads.dart`, `ProgressSync.grantRewardedFreeze`) : le
profil renvoyé est appliqué comme après un quiz ; si le serveur n'a encore
aucun quiz (`last_quiz_at` null) ou si des quiz attendent d'être envoyés, le
gel est ajouté localement. Sans session, la vidéo n'est pas proposée.

Abus : le serveur ne voit pas la pub, un joueur peut donc appeler la RPC
sans la regarder. Bornes : 1 gel par jour, 2 en réserve, ni XP ni place au
classement (un gel ne fait que protéger un jour sans jeu). Piste plus
stricte : vérification côté serveur AdMob (SSV : callback signé vers une
Edge Function, `custom_data` = identifiant d'octroi), qui demande de vrais
blocs d'annonces.

## Achat « sans pub » (`entitlements`, `claim_weekly_freeze`, webhook RevenueCat)

Migration `*_sans_pub.sql` et Edge Function `functions/revenuecat-webhook`
(T23, ADR 0002).

- `entitlements (user_id, ads_removed)` : droit « sans pub ». Le client lit
  sa ligne (RLS), n'écrit jamais. Écrit seulement par
  `set_ads_removed(uid, ads_removed)` (execute réservé à `service_role`),
  appelée par le webhook.
- Webhook `revenuecat-webhook` (`verify_jwt = false`, voir `config.jsonc`) :
  secret de l'en-tête `Authorization` comparé à temps constant (401 sinon) ;
  comptes concernés = UUID de l'événement (`app_user_id`, `original_app_user_id`, les deux
  côtés d'un transfert ; identifiants anonymes RevenueCat ignorés) ; pour
  chacun, état réel relu dans l'API v2 RevenueCat puis upsert. Idempotent ;
  500 si la relecture échoue (RevenueCat renvoie l'événement).
- `claim_weekly_freeze()` : 1 gel offert par semaine ISO (Europe/Paris) si
  `ads_removed`, 2 en réserve, jours manqués appliqués d'abord (même règle
  que `grant_rewarded_freeze`), pas de rattrapage ; `full` ne consomme pas
  la semaine. Renvoie aussi `ads_removed` : l'app l'appelle à chaque sync
  (files vidées) et garde le droit en cache. Table
  `weekly_freeze_grants (user_id, week)`, aucun accès client.
- Suppression de compte : les deux tables suivent `auth.users` (cascade) ;
  l'app appelle `Purchases.logOut()`. Reste (T13, Edge Function de
  suppression) : supprimer aussi le client RevenueCat
  (`DELETE /v2/projects/{projet}/customers/{id}`, clé avec droit d'écriture).

Mise en service (une fois les comptes stores et RevenueCat créés) :

1. RevenueCat : projet, apps iOS et Android, produit `quizzeo_sans_pub`
   (non consommable / produit unique), droit `sans_pub` lié au produit ;
   réglage « Restore behavior » = *Transfer to new App User ID* (défaut).
2. Clé API v2 secrète **en lecture seule** (`customer_information:customers:read`)
   et identifiant interne du droit (`entl…`).
3. Secrets (jamais dans le dépôt) :
   ```sh
   supabase secrets set REVENUECAT_WEBHOOK_AUTH="Bearer $(openssl rand -hex 32)" \
     REVENUECAT_API_KEY=sk_… REVENUECAT_PROJECT_ID=… REVENUECAT_ENTITLEMENT_ID=entl…
   supabase functions deploy revenuecat-webhook --no-verify-jwt
   ```
4. RevenueCat > Integrations > Webhooks : URL
   `https://<ref>.supabase.co/functions/v1/revenuecat-webhook`, en-tête
   Authorization = la même valeur que `REVENUECAT_WEBHOOK_AUTH` ; envoyer un
   événement de test (réponse 200 attendue).
5. App : clés publiques `REVENUECAT_IOS_KEY` (`appl_…`) et
   `REVENUECAT_ANDROID_KEY` (`goog_…`) dans `config/dev.json` /
   `config/prod.json`. Sans clé, l'entrée « Supprimer les pubs » est masquée.

Test local du webhook : `supabase functions serve --env-file <fichier>` avec
`REVENUECAT_API_URL` pointant vers un faux serveur (variable réservée aux
tests, jamais définie en production).

## Suppression de compte (Edge Function `delete-account`)

T13 (App Store 5.1.1(v), TN3194, Google Play). Code :
`supabase/functions/delete-account/` (logique pure testée par
`deno test supabase/functions/delete-account/`). Appelée par l'app avec la
session du joueur, vérifiée dans la fonction (`auth.getUser`), dans cet
ordre :
1. compte lié à Apple : code d'autorisation Apple (redemandé dans l'app,
   5 min, usage unique, jamais stocké) échangé auprès d'Apple ; le `sub`
   obtenu doit être celui de l'identité liée (sinon 403 `apple_mismatch`,
   rien supprimé, jeton de cet autre identifiant révoqué) ; au plus 5 essais
   Apple par heure et par joueur (`note_delete_attempt`, sinon 429) ;
2. client RevenueCat supprimé (404 accepté) ; l'achat « sans pub » reste
   restaurable depuis le compte store ;
3. jeton Apple révoqué (`/auth/revoke`) ;
4. utilisateur supprimé (API Auth admin) : les données suivent par clé
   étrangère : `profiles`, `quiz_results` (donc le classement),
   `quiz_sessions` et leurs questions, `offline_days`, `freeze_grants`,
   `entitlements`, `weekly_freeze_grants`, sessions Auth
   (`on delete cascade`) ; `question_reports` gardés sans `user_id`
   (`on delete set null`) ;
5. seconde suppression RevenueCat, au mieux (le SDK de l'app, encore
   connecté, a pu recréer le client).

Apple répond 400 `invalid_client` (clé .p8, Key ID ou Team ID faux) :
502 et ligne « Apple token 400 invalid_client » dans les logs de la
fonction.

L'ancienne RPC `delete_account()` est retirée
(`*_suppression_edge_function.sql`) : elle sautait les étapes 1 à 3.

Mise en place (Fares, une fois) :
1. developer.apple.com > Keys : clé avec « Sign in with Apple » (App ID
   `com.pige.app`), télécharger le `.p8` (une seule fois), noter le Key ID.
2. RevenueCat > Project settings > API keys : clé secrète **v2** avec le
   seul droit `customer_information:customers:read_write` (distincte de la
   clé en lecture du webhook).
3. Secrets (sans les afficher, un `read -rs` par valeur) :
   ```sh
   read -rs APPLE_KEY_ID; read -rs REVENUECAT_DELETE_API_KEY
   supabase secrets set APPLE_TEAM_ID=<Team ID> APPLE_CLIENT_ID=com.pige.app \
     APPLE_KEY_ID="$APPLE_KEY_ID" APPLE_PRIVATE_KEY="$(cat ~/Downloads/AuthKey_XXXX.p8)" \
     REVENUECAT_DELETE_API_KEY="$REVENUECAT_DELETE_API_KEY"
   ```
   (`REVENUECAT_PROJECT_ID` est déjà posé pour le webhook.) Le `.p8` reste
   hors du dépôt (`*.p8` ignoré par git) ; ensuite le ranger dans le
   gestionnaire de mots de passe et le supprimer du disque.
4. `supabase functions deploy delete-account` puis
   `supabase db push --remote` aussitôt après (la migration retire
   l'ancienne RPC, qui ne révoque pas Apple, et crée `note_delete_attempt`
   dont la fonction a besoin) ; vérifier ensuite `verify_jwt = false` sur
   `delete-account` (`supabase functions list`). Un build TestFlight déjà
   distribué qui appelle encore `delete_account` échouera sans rien effacer.

App : Profil > « Supprimer mon compte », avec confirmation
(`lib/backend/account_deletion.dart`). Le serveur d'abord : en cas d'échec
(hors ligne, Apple annulé, autre identifiant Apple), rien n'est effacé en
local. Puis purge de la session, des files d'attente et de la progression
locale ; l'app repart au premier lancement et un nouveau compte anonyme
est créé.

Test local : `supabase functions serve --env-file <fichier>` avec
`APPLE_API_URL` et `REVENUECAT_API_URL` pointant vers un faux serveur
(variables lues seulement en local, jamais définies en production).

## Questions (`seed.sql`)

Deux lots **disjoints** :
- **questions du serveur** : `supabase/questions/questions.json`, hors
  bundle (jamais déclaré dans `pubspec.yaml`, jamais copié dans `assets/`).
  Seules elles sont servies (`start_quiz`, défi du jour, classement) ;
- **lot hors ligne** : `assets/questions.json`, embarqué dans l'app (bonnes
  réponses lisibles dans l'APK), joué seulement en local (hors ligne, sans
  session, `P0002`), jamais soumis, hors classement. Ses identifiants sont
  désactivés en base (`active = false`) s'ils y sont encore.

`supabase/seed.sql` est **généré** depuis `supabase/questions/questions.json`
(upsert sur `id`, `active = true`, `updated_at` modifié seulement si la
question change ; toute question absente du fichier est désactivée, jamais
supprimée) :

```sh
dart run tool/generate_seed.dart   # après chaque modification des questions
```

Ajouter une question serveur : l'ajouter à `supabase/questions/questions.json`
(nouvel `id` stable, ex. `his-014`, champs `category`, `question`, 4
`answers`, `correctIndex`, `explanation`, `difficulty`, et `source`
facultatif), régénérer le seed,
puis l'exécuter en distant : `supabase db query --remote -f supabase/seed.sql`.
Format de `source` (facultatif, aussi accepté dans le lot hors ligne
`assets/questions.json`) : texte court sans URL, 1 à 60 caractères, sans
espace au bord, par exemple :

```json
{ "id": "his-014", "category": "histoire", "question": "…",
  "answers": ["…", "…", "…", "…"], "correctIndex": 1,
  "explanation": "…", "difficulty": 2, "source": "Larousse" }
```

Absent : `null` en base (le seed remet `source` à `null` si on l'enlève du
fichier). Changer la source met à jour `updated_at`.

Retirer une question : l'enlever du
fichier puis régénérer et exécuter le seed (il la désactive). Ne jamais copier une question
du serveur dans `assets/`.

Tests Flutter : `test/submit_quiz_test.dart` échoue si `seed.sql` n'est plus
à jour ; `test/questions_test.dart` échoue si un identifiant ou un énoncé est
dans les deux lots, si une question du serveur apparaît dans `assets/`, ou
s'il y a moins de 10 questions serveur par catégorie, ou si une `source`
est vide, trop longue (plus de 60 caractères) ou contient une URL. Seed appliqué
automatiquement par `supabase db reset` en local ; en distant,
`supabase db push --include-seed` ne l'exécute qu'une fois et ne relance pas
un seed modifié : après chaque `dart run tool/generate_seed.dart`, lancer
`supabase db query --remote -f supabase/seed.sql`. Sans seed en distant, tout est joué en
local (hors classement).

Tests SQL : `supabase test db` (pgTAP, `tests/profiles_test.sql`,
`tests/start_quiz_test.sql`, `tests/submit_quiz_test.sql`,
`tests/temps_serveur_test.sql`, `tests/questions_serveur_test.sql`,
`tests/weekly_leaderboard_test.sql`, `tests/serie_hors_ligne_test.sql`,
`tests/question_reports_test.sql`, `tests/source_explication_test.sql`,
`tests/gel_pub_test.sql`, `tests/purge_anonymes_test.sql`).

## Commandes à lancer soi-même

CLI : `brew install supabase/tap/supabase` (ou `npx supabase ...`).

```sh
supabase login                              # ouvre le navigateur
supabase link --project-ref <ref-projet>    # ref = sous-domaine de SUPABASE_URL
supabase db push --remote --dry-run         # vérifier ce qui sera appliqué
supabase db push --remote                   # appliquer les migrations au projet distant
supabase db query --remote -f supabase/seed.sql   # questions (seed.sql), à relancer après chaque génération
```

Pièges du CLI :
- Toujours `--remote` pour viser le projet distant : sans lui, `db push` et
  `db query` visent la base locale (Docker), et échouent ou modifient la
  mauvaise base.
- Seed modifié (`dart run tool/generate_seed.dart`) : `supabase db query
  --remote -f supabase/seed.sql`. `db push --include-seed` ne relance pas un
  seed déjà exécuté.
- Le nom du projet dans le Dashboard peut différer de « Quizzéo » : se fier
  à la ref (sous-domaine de `SUPABASE_URL`) avant `supabase link`.

En local (Docker requis) : `supabase start`, `supabase db reset`, `supabase stop`.

Nouvelle migration : `supabase migration new <nom>`, puis éditer le fichier
dans `migrations/` (RLS activé sur chaque table).

## Sécurité (à respecter dans chaque migration)

- `config.jsonc` ne règle que la stack **locale**. Ne jamais lancer `supabase config push` sans relire ses valeurs ; les réglages de prod (auth, limites de débit, schémas exposés) se font dans le Dashboard du projet Paris.
- Avant tout `flutter build` : `./tool/check_config.sh` (refuse une clé secrète dans `config/*.json`).
- La clé publishable est publique : la protection des données repose uniquement sur RLS, les GRANT et les fonctions serveur.

Règles imposées par la revue sécurité (PR #9) :
1. Chaque `create table` dans `public` : `enable row level security` + policies sur `(select auth.uid())` dans la même migration, GRANT explicites (`auto_expose_new_tables` est à `false`). Jamais de policy `using (true)` en écriture.
2. Contrôle « aucune table sans RLS » :
   `select relname from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity;` doit être vide.
3. Pas d'écriture directe du client sur scores, XP, série, gels : tout passe par `submit_quiz()` (`security definer`) qui recalcule le score côté serveur, vérifie les temps (0,5 s à 30 s par question), plafonne l'XP par quiz et par jour et limite le nombre de quiz par heure.
4. `correct_index` et `explanation` non lisibles via l'API avant la réponse (vue/RPC dédiée ou table sans GRANT pour `anon`).
5. Fonctions `security definer` : `set search_path = ''`, `revoke execute … from public, anon`, grant à `authenticated` seulement si nécessaire.
6. « Sans pub » et gels obtenus par pub récompensée : écrits uniquement côté serveur (webhook RevenueCat, SSV AdMob via Edge Function avec secret de fonction).
7. Auth : session dans le stockage sécurisé (`flutter_secure_storage`), purge locale à la déconnexion, suppression de compte dans l'app ; `site_url` / redirections limitées au schéma de l'app ; limites de débit revues pour l'auth anonyme.
8. `ssl_enforcement` activé ; `supabase db lint` et Security Advisors vérifiés régulièrement.
