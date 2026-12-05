import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/pending_offline_day_repository.dart';
import '../data/pending_quiz_repository.dart';
import '../engagement/progress_controller.dart';
import '../purchases/no_ads_controller.dart';
import 'account_link.dart';
import 'auth_service.dart';
import 'identity_sign_in.dart';
import 'supabase_provider.dart';

/// Suppression du compte (T13, App Store 5.1.1(v) et Google Play).
///
/// 1. Compte serveur, s'il y a une session : l'Edge Function
///    `delete-account` supprime le client RevenueCat, révoque le jeton Apple
///    d'un compte lié (TN3194 : connexion Apple redemandée juste avant, son
///    code d'autorisation part à la fonction), puis l'utilisateur et ses
///    données (cascade). En cas d'échec (hors ligne, Apple annulé…),
///    l'exception remonte et rien n'est effacé en local.
/// 2. Session locale (Keychain / Keystore) et files d'attente.
/// 3. Progression locale : l'app repart au premier lancement ; un nouveau
///    compte anonyme sera créé en arrière-plan.
/// 4. Achat « sans pub » : SDK RevenueCat détaché, cache du droit effacé.
class AccountDeletion {
  AccountDeletion({
    required Future<void> Function() deleteRemote,
    required Future<void> Function() clearLocal,
  })  : _deleteRemote = deleteRemote,
        _clearLocal = clearLocal;

  final Future<void> Function() _deleteRemote;
  final Future<void> Function() _clearLocal;

  Future<void> deleteAccount() async {
    await _deleteRemote();
    await _clearLocal();
  }
}

/// Connexion Apple fermée par le joueur : suppression abandonnée, sans
/// message d'erreur.
class AccountDeletionCancelled implements Exception {
  const AccountDeletionCancelled();
}

/// Connexion Apple avec un autre identifiant Apple que celui lié au compte.
class AccountDeletionAppleMismatch implements Exception {
  const AccountDeletionAppleMismatch();
}

/// Compte impossible à joindre pour l'instant (session refusée
/// temporairement) : rien n'est effacé, réessayer plus tard.
class AccountDeletionRetryLater implements Exception {
  const AccountDeletionRetryLater();
}

final accountDeletionProvider = Provider<AccountDeletion>((ref) {
  return AccountDeletion(
    deleteRemote: () async {
      final client = ref.read(supabaseClientProvider);
      // Mode local : rien sur le serveur.
      if (client == null) return;
      final auth = ref.read(authServiceProvider);
      // Pas de nouveau compte avant la purge locale (qui rétablit la
      // reconnexion) : ni sur un rafraîchissement refusé juste après la
      // suppression, ni pendant la récupération ci-dessous.
      auth?.suspendAutoSignIn();
      try {
        if (client.auth.currentSession == null) {
          // Session refusée temporairement (429…) : le compte existe sans
          // doute encore, il faut le récupérer pour le supprimer.
          final outcome = auth != null && auth.hasPendingRecovery
              ? await auth.recoverForDeletion()
              : RecoveryOutcome.none;
          switch (outcome) {
            case RecoveryOutcome.none: // jamais connecté
            case RecoveryOutcome.gone: // déjà supprimé côté serveur
              return;
            case RecoveryOutcome.retryLater:
              throw const AccountDeletionRetryLater();
            case RecoveryOutcome.recovered:
              break;
          }
        }
        // Compte lié à Apple : le jeton Apple est révoqué côté serveur, avec
        // un code d'autorisation tout frais (5 min, usage unique).
        String? appleCode;
        if (linkedProviders(client.auth.currentUser)
            .contains(OAuthProvider.apple.name)) {
          final credential = await ref.read(appleSignInProvider).request();
          if (credential == null) throw const AccountDeletionCancelled();
          appleCode = credential.authorizationCode;
        }
        try {
          await client.functions.invoke('delete-account', body: {
            if (appleCode != null) 'appleAuthorizationCode': appleCode,
          });
        } on FunctionException catch (e) {
          final details = e.details;
          if (details is Map && details['error'] == 'apple_mismatch') {
            throw const AccountDeletionAppleMismatch();
          }
          rethrow;
        }
      } catch (_) {
        auth?.resumeAutoSignIn();
        rethrow;
      }
    },
    clearLocal: () async {
      await ref.read(authServiceProvider)?.purgeLocalSession();
      await ref.read(pendingQuizRepositoryProvider).clear();
      await ref.read(pendingOfflineDayRepositoryProvider).clear();
      ref.read(progressControllerProvider.notifier).reset();
      // Achat « sans pub » : détache le compte du SDK RevenueCat et oublie
      // le droit serveur en cache. L'achat reste lié au compte store : il
      // pourra être restauré sur le nouveau compte.
      await ref.read(serverAdsRemovedProvider.notifier).clear();
      try {
        await ref.read(purchaseBackendProvider).logOut();
      } catch (_) {
        // SDK non configuré ou hors ligne : sans effet sur la suppression.
      }
    },
  );
});
