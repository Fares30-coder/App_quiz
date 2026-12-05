import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/pending_offline_day_repository.dart';
import '../data/pending_quiz_repository.dart';
import '../engagement/progress_controller.dart';
import '../purchases/no_ads_controller.dart';
import 'auth_service.dart';
import 'identity_sign_in.dart';
import 'supabase_provider.dart';

/// Issue de [AccountLink.link].
sealed class LinkOutcome {
  const LinkOutcome();
}

/// Identité liée au compte courant : même compte, progression gardée.
class LinkDone extends LinkOutcome {
  const LinkDone();
}

/// Feuille du fournisseur fermée par le joueur : rien à afficher.
class LinkCancelled extends LinkOutcome {
  const LinkCancelled();
}

/// Identité déjà liée à un autre compte (réinstallation, nouveau
/// téléphone) : on peut basculer dessus avec [AccountLink.switchTo], après
/// confirmation du joueur (la progression actuelle sera remplacée).
class LinkConflict extends LinkOutcome {
  const LinkConflict(this.credential);

  final IdTokenCredential credential;
}

/// Échec de liaison ou de bascule.
class AccountLinkException implements Exception {
  const AccountLinkException({required this.network});

  /// Vrai si l'échec vient sans doute du réseau (message « Vérifie ta
  /// connexion »).
  final bool network;

  @override
  String toString() => 'AccountLinkException(network: $network)';
}

/// Liaison du compte anonyme à Apple (T12) ou Google (T12b).
///
/// Une seule identité par compte (décision du 2026-12-05) : un compte lié à
/// Apple ne s'ouvre jamais sur Android, où Apple ne peut pas être redemandé
/// pour révoquer son jeton à la suppression (T13). Pas de déliaison.
///
/// - [link] : `linkIdentityWithIdToken` sur le compte **courant** ; l'UUID ne
///   change pas, rien n'est perdu (progression, classement, achat).
/// - [switchTo] : si l'identité appartient déjà à un autre compte,
///   `signInWithIdToken` ouvre ce compte. Avant, [_beforeSwitch] vide les
///   files d'envoi ; ensuite [_onAccountSwitched] efface la progression
///   locale du compte quitté ; le reste suit le
///   changement d'utilisateur comme au démarrage (`progressSyncProvider`
///   relit le profil, `noAdsControllerProvider` refait `Purchases.logIn`,
///   le cache « sans pub » est lié à l'UUID). Les analytics n'ont aucun
///   identifiant de compte : rien à faire.
///
/// Le compte anonyme quitté reste sur le serveur jusqu'à la purge des
/// comptes anonymes inactifs (T14).
class AccountLink {
  AccountLink(
    this._auth, {
    required Future<void> Function() ensureSignedIn,
    required Future<void> Function() onAccountSwitched,
    Future<void> Function()? beforeSwitch,
  })  : _ensureSignedIn = ensureSignedIn,
        _onAccountSwitched = onAccountSwitched,
        _beforeSwitch = beforeSwitch ?? _noop;

  final GoTrueClient _auth;
  final Future<void> Function() _ensureSignedIn;
  final Future<void> Function() _beforeSwitch;
  final Future<void> Function() _onAccountSwitched;

  /// Demande l'identité au fournisseur puis la lie au compte courant.
  /// Lève [AccountLinkException] en cas d'échec.
  Future<LinkOutcome> link(IdentitySignIn signIn) async {
    // Hors ligne au lancement : on tente d'abord d'ouvrir la session (le
    // compte anonyme), sinon la liaison n'aurait aucun compte à compléter.
    await _ensureSignedIn();
    if (_auth.currentSession == null) {
      throw const AccountLinkException(network: true);
    }
    if (linkedIdentity(_auth.currentUser) != null) {
      throw const AccountLinkException(network: false);
    }
    final IdTokenCredential? credential;
    try {
      credential = await signIn.request();
    } catch (e) {
      _log('fournisseur', e);
      throw const AccountLinkException(network: false);
    }
    if (credential == null) return const LinkCancelled();
    try {
      await _auth.linkIdentityWithIdToken(
        provider: credential.provider,
        idToken: credential.idToken,
        nonce: credential.nonce,
        accessToken: credential.accessToken,
      );
      return const LinkDone();
    } on AuthApiException catch (e) {
      if (e.code == ErrorCode.identityAlreadyExists.code) {
        return LinkConflict(credential);
      }
      _log('liaison refusée', e);
      throw AccountLinkException(network: _isNetwork(e));
    } catch (e) {
      _log('liaison impossible', e);
      throw AccountLinkException(network: _isNetwork(e));
    }
  }

  /// Ouvre le compte qui possède déjà l'identité ([LinkConflict]), à
  /// appeler seulement après confirmation du joueur. En cas d'échec, le
  /// compte courant est gardé tel quel. Lève [AccountLinkException].
  Future<void> switchTo(IdTokenCredential credential) async {
    // Le joueur a confirmé : files du compte quitté vidées avant d'ouvrir
    // l'autre compte (jamais envoyées avec sa session).
    await _beforeSwitch();
    try {
      await _auth.signInWithIdToken(
        provider: credential.provider,
        idToken: credential.idToken,
        nonce: credential.nonce,
        accessToken: credential.accessToken,
      );
    } catch (e) {
      // Jeton expiré (dialogue resté ouvert longtemps), réseau… : le joueur
      // recommence depuis le bouton.
      _log('bascule impossible', e);
      throw AccountLinkException(network: _isNetwork(e));
    }
    await _onAccountSwitched();
  }
}

Future<void> _noop() async {}

bool _isNetwork(Object error) {
  if (error is AuthRetryableFetchException) return true;
  if (error is AuthApiException) {
    final status = int.tryParse(error.statusCode ?? '');
    return status != null && status >= 500;
  }
  return error is! AuthException;
}

/// Jamais de jeton : type et code d'erreur seulement.
void _log(String message, Object error) {
  if (!kDebugMode) return;
  final detail = [
    error.runtimeType,
    if (error is AuthException) ...[error.statusCode, error.code],
  ].whereType<Object>().join(' ');
  debugPrint('Liaison : $message ($detail)');
}

/// Identités liées au compte (`apple`, `google`…), d'après les identités ou
/// `app_metadata.providers` de la session.
Set<String> linkedProviders(User? user) {
  if (user == null) return const {};
  final providers = user.appMetadata['providers'];
  return {
    for (final identity in user.identities ?? const <UserIdentity>[])
      identity.provider,
    if (providers is List) ...providers.whereType<String>(),
  };
}

/// Fournisseurs proposés pour la liaison (T12, T12b).
const linkableProviders = [OAuthProvider.apple, OAuthProvider.google];

/// Identité liée au compte (Apple ou Google), `null` si le compte est
/// anonyme. Une seule par compte.
OAuthProvider? linkedIdentity(User? user) {
  final providers = linkedProviders(user);
  for (final p in linkableProviders) {
    if (providers.contains(p.name)) return p;
  }
  return null;
}

/// Identité liée au compte courant, `null` si anonyme.
final linkedIdentityProvider = Provider<OAuthProvider?>(
    (ref) => linkedIdentity(ref.watch(authUserProvider).valueOrNull));

/// Vrai si le compte courant est lié à Apple.
final appleLinkedProvider = Provider<bool>((ref) =>
    linkedProviders(ref.watch(authUserProvider).valueOrNull)
        .contains(OAuthProvider.apple.name));

/// `null` en mode 100 % local.
final accountLinkProvider = Provider<AccountLink?>((ref) {
  final client = ref.watch(supabaseClientProvider);
  if (client == null) return null;
  return AccountLink(
    client.auth,
    ensureSignedIn: () async => ref.read(authServiceProvider)?.ensureSignedIn(),
    // Files du compte quitté : jamais envoyées sous le nouveau compte.
    beforeSwitch: () async {
      await ref.read(pendingQuizRepositoryProvider).clear();
      await ref.read(pendingOfflineDayRepositoryProvider).clear();
    },
    // Progression et droit « sans pub » du compte quitté oubliés tout de
    // suite (profil et droit du compte ouvert arrivent par la
    // synchronisation ou RevenueCat) ; réglages gardés.
    onAccountSwitched: () async {
      ref.read(progressControllerProvider.notifier).resetForNewAccount();
      await ref.read(serverAdsRemovedProvider.notifier).clear();
    },
  );
});
