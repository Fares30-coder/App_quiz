# ADR 0002 — Option « sans pub » : modèle, prix, outil d'achat

- Statut : **accepté** (PR #52 mergée par Fares le 2026-11-30)
- Date : 2026-11-30
- Portée : T23 (achat « sans pub »), gel offert chaque semaine aux joueurs « sans pub », `adsRemovedProvider`

## Contexte

Les pubs sont en place côté code : bannières (T20), interstitiel plafonné (T21), pub récompensée → gel (T22), toutes derrière `adsReadyProvider` et `adsRemovedProvider` (aujourd'hui toujours `false`, `lib/ads/banner_ads.dart`). L'offre de gel par pub est déjà masquée quand `adsRemovedProvider` est vrai (`lib/ads/rewarded_ads.dart`).

Règles déjà validées (CLAUDE.md) :
- pas d'abonnement classique : pubs + option payante pour les retirer ;
- joueurs « sans pub » : 1 gel offert par semaine (ils n'ont plus la pub récompensée) ;
- promesse « sans pub = zéro pub imposée » (`marketing/strategie-produit.md`, piste D).

Ce que fait le marché (`marketing/concurrence.md` § 4) :

| App | Modèle | Prix |
|---|---|---|
| QuizzLand | Achat unique | 2,99 $ / 6,29 $ |
| Quiz Culture Générale Français | Achat unique | 4,99 € |
| Culture G | Achat unique « à vie » | 2,99 € |
| Trivia Crack | App « No Ads » séparée | 9,99 £ |
| DuelQuiz | Pass 30 jours | 1,09 € / 30 j |

Les abonnements du secteur (Trivia Crack Prime, DuelQuiz VIP 3,99–4,99 €/mois) vendent un ensemble (monnaie, avantages), pas seulement le retrait des pubs. Plainte récurrente chez les leaders : « j'ai payé et j'ai encore des pubs ».

Trois choses à trancher : le modèle, le prix, l'outil (RevenueCat ou achats natifs).

## 1. Modèle

| Option | Pour | Contre |
|---|---|---|
| **A. Achat unique non consommable** | Norme du marché pour « sans pub » ; argument simple (« un seul achat, rien à renouveler ») ; cohérent avec la décision « pas d'abonnement » ; restauration native des stores ; pas de gestion d'expiration | Revenu une seule fois par joueur ; le gel hebdo offert reste dû sans revenu récurrent (coût serveur négligeable) |
| B. Abonnement auto-renouvelable (ex. 0,99 €/mois) | Revenu récurrent ; 15 % de commission dès le 1er paiement chez Google | Contraire à la décision prise ; mal perçu pour un simple retrait des pubs ; gestion des expirations, du délai de grâce, des relances ; plus de texte obligatoire sur l'écran d'achat (Apple 3.1.2) |
| C. Pass temporaire (30 jours, non renouvelable) | Prix d'appel bas | Rachats manuels, frustration à l'expiration, peu de revenu ; ressemble à un abonnement sans en avoir le confort |
| D. A + B | Choix pour le joueur | Deux produits, deux parcours, plus de tests, pour un gain incertain au lancement |

**Décision : A, achat unique non consommable.**

## 2. Prix

- **3,99 €** (palier standard Apple en zone euro ; prix fixé à l'identique sur Google Play). Les stores convertissent pour les autres pays.
- Milieu de la fourchette du marché (2,99–4,99 €) ; au-dessus de 2,99 € car la promesse est plus forte (aucune pub imposée, gel offert chaque semaine).
- Revenu net estimé par vente en France : 3,99 € TTC → 3,33 € HT (TVA 20 %) → **≈ 2,83 €** après 15 % de commission.
- Ajustable plus tard sans mise à jour de l'app (prix géré dans les consoles). Pas de promo au lancement ; une baisse temporaire pourra être testée après le test fermé.

Commission de 15 % à obtenir :
- Apple : **s'inscrire au Small Business Program** (non automatique) avant la publication.
- Google : 15 % sur le premier million de dollars annuel ; vérifier l'inscription / le groupe de comptes dans la Play Console.

## 3. Outil : RevenueCat ou achats natifs

| Critère | RevenueCat (`purchases_flutter`) | Natif (`in_app_purchase`) |
|---|---|---|
| Validation des reçus | Faite par RevenueCat (App Store Server API, Google Play Developer API) | À écrire : Edge Function qui appelle les deux API, clés Apple et compte de service Google à gérer |
| Statut côté serveur (gel hebdo) | Webhook → Edge Function → table Supabase | À construire entièrement, plus les notifications de remboursement (App Store Server Notifications, Google RTDN via Pub/Sub) |
| Restauration | `restorePurchases()` | `restorePurchases()` + revalidation serveur |
| Comptes anonymes | `app_user_id` = id Supabase ; à la restauration sur un nouvel appareil, l'achat est transféré au nouvel id (comportement par défaut) | Lien reçu ↔ compte à gérer soi-même |
| Coût | Gratuit jusqu'à 2 500 $ de revenu mensuel suivi, puis 1 % du total | 0 €, mais plusieurs jours de dev et de maintenance |
| Dépendance | Un service tiers de plus (société US) | Aucune |

**Décision : RevenueCat.** À 3,99 €, il faudrait plus de 880 ventes par mois pour payer quoi que ce soit ; le temps gagné sur la validation, les remboursements et la restauration compte plus pour un dev solo.

## Décision

**Achat unique non consommable « Sans pub » à 3,99 €, géré avec RevenueCat, droit vérifié côté Supabase.**

Ce que l'achat retire : bannières et interstitiels. Ce qu'il apporte en plus : 1 gel offert par semaine (2 en réserve au maximum, comme aujourd'hui). La pub récompensée disparaît (déjà le cas dans le code).

## Mise en œuvre (T23)

Produits et droit :
- Identifiant produit `quizzeo_sans_pub` (Apple : non consommable ; Google : produit unique) ; droit RevenueCat `sans_pub`.
- **Partage familial Apple désactivé** au lancement : une fois activé sur un produit, il ne peut plus être retiré. À reconsidérer plus tard.

Serveur (migration + Edge Function) :
- Table `entitlements(user_id uuid primary key references auth.users on delete cascade, ads_removed, updated_at)` : RLS, policy select `using ((select auth.uid()) = user_id)` pour `authenticated` ; `revoke insert, update, delete` pour `anon` et `authenticated`. Seule l'Edge Function (clé service role) ou une fonction `private` (execute révoqué) écrit.
- Edge Function `revenuecat-webhook`, `verify_jwt = false` (RevenueCat n'envoie pas de JWT Supabase) :
  - le secret de l'en-tête `Authorization` (configuré dans RevenueCat, stocké par `supabase secrets set`, jamais dans le dépôt) est la seule barrière : comparaison à temps constant, avant tout traitement ; sinon 401 sans détail ;
  - `app_user_id` accepté seulement si c'est un UUID présent dans `auth.users` ; les `$RCAnonymousID:*` sont journalisés, jamais écrits ;
  - pour chaque compte concerné, **relecture de l'état réel** via l'API REST RevenueCat (clé secrète v2 en lecture seule), jamais le contenu de l'événement ; upsert `updated_at = now()`. Le traitement est donc idempotent et indépendant de l'ordre des événements ; réponse 200 même pour un événement déjà traité (sinon RevenueCat le renvoie en boucle) ;
  - **transfert** (`TRANSFER`, restauration sur un autre compte) : relire et mettre à jour **les deux côtés** (`transferred_from` → droit retiré, `transferred_to` → relu), sinon un seul achat donnerait « sans pub » et un gel hebdo à plusieurs comptes. Garder le réglage RevenueCat par défaut « Transfer to new App User ID » : seul le titulaire du compte store peut déclencher un transfert ;
  - remboursement : droit retiré par la même relecture.
- Gel hebdo : table `weekly_freeze_grants(user_id, week)` unique (comme `freeze_grants`), semaine ISO en `Europe/Paris`. Fonction publique sans paramètre (`auth.uid()`, `now()`) qui délègue à `private.claim_weekly_freeze(uid, as_of)` : lit `ads_removed` dans `entitlements` (jamais un paramètre client), verrouille `profiles … for update`, applique les jours manqués comme `grant_rewarded_freeze`, plafond de 2, **pas de rattrapage** des semaines passées. Appelée à chaque synchronisation (lancement, retour au premier plan) et en fin de quiz ; nommée `claim_weekly_freeze` (renvoie aussi le droit).
- Suppression de compte : `delete_account` supprime `entitlements` et `weekly_freeze_grants` (cascade) et le client RevenueCat (`DELETE /subscribers/{id}`) ; le client appelle `Purchases.logOut()`. À mentionner dans la politique de confidentialité.

Client :
- `Purchases.logIn(<id Supabase>)` après la connexion anonyme ; jamais d'achat sans session.
- `adsRemovedProvider` = droit `sans_pub` actif dans `CustomerInfo` (effet immédiat après l'achat, en cache hors ligne) **ou** `entitlements.ads_removed`. Le client écoute les mises à jour de `CustomerInfo` pour que les pubs reviennent dès un remboursement. Les pubs se coupent côté client ; le gel hebdo ne dépend que du serveur.
- Écran `design/maquettes/sans-pub.html` : prix localisé lu dans le store (jamais en dur), bouton **« Restaurer mes achats »** visible (exigé par Apple), texte exact de la promesse : « Plus aucune pub imposée. La pub pour gagner un gel est remplacée par 1 gel offert chaque semaine. »
- Seules les clés publiques RevenueCat (`appl_…`, `goog_…`) passent par `--dart-define` (comme les ID AdMob) ; `tool/check_config.sh` refuse toute clé `sk_` dans le dépôt ou la config client.

Tests : sandbox iOS (compte testeur) et licence de test Google ; cas achat, restauration sur un autre appareil, remboursement (droit retiré, pubs revenues), hors ligne.

## Conséquences

- Pas de revenu récurrent par joueur payant : le revenu principal reste la pub.
- Nouveau sous-traitant (RevenueCat, US) : à ajouter à la politique de confidentialité (`site/public/confidentialite/`) et aux fiches de confidentialité des stores (T27).
- Le gel hebdo des joueurs « sans pub » devient une fonction serveur à écrire et à auditer (T23, revue `securite`).
- CLAUDE.md : décision ajoutée, question ouverte retirée.

## Risques et parades

- **Client modifié qui se déclare « sans pub »** : il ne perd que les pubs (manque à gagner limité) ; le gel offert, lui, n'est accordé que par le serveur.
- **Faux webhook** : secret dans l'en-tête + relecture de l'état via l'API RevenueCat, donc un appel forgé ne peut rien accorder.
- **Remboursement** : le droit est retiré via le webhook ; les gels déjà accordés restent (au plus 1 gel la semaine du remboursement, coût négligeable).
- **Restaurations en va-et-vient** : un même compte store peut restaurer sur un compte A, recevoir le gel de la semaine, puis restaurer sur B et le recevoir à nouveau. Au plus 1 gel par compte et par semaine : accepté.
- **Achats sandbox** (TestFlight, licence de test Google) : ils donnent un vrai droit en production. Accepté (la revue Apple en a besoin) ; comptes testeurs limités aux proches.
- **Prix mal calibré** : modifiable dans les consoles sans mise à jour ; suivre la conversion de l'écran « sans pub » (T24).
- **RevenueCat indisponible ou change ses tarifs** : les achats restent dans les stores ; migration vers `in_app_purchase` possible plus tard (les reçus restent valides).

## Ce qui ferait changer d'avis

- Ajout d'un vrai contenu premium (packs thématiques, statistiques, ligues avancées) : on pourrait alors proposer un abonnement « Quizzéo+ », en gardant les avantages des acheteurs existants.
- Conversion très faible à 3,99 € après le test fermé : tester 2,99 €.
- Refus d'un service tiers pour les achats : passer en natif (prévoir 3 à 5 jours de plus sur T23).

## Sources (consultées le 2026-11-30)

- Repères de prix concurrents : `marketing/concurrence.md` § 4
- Tarifs RevenueCat : https://www.revenuecat.com/pricing
- Apple Small Business Program : https://developer.apple.com/app-store/small-business-program/
- Commissions des stores : https://www.revenuecat.com/blog/engineering/app-store-fees/
- Apple, achats intégrés et restauration (règles 3.1.1 et 3.1.2) : https://developer.apple.com/app-store/review/guidelines/#in-app-purchase

Les montants sont indicatifs et à revérifier avant la publication (tarifs, commissions, TVA).
