import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/pending_offline_day_repository.dart';
import '../data/pending_quiz_repository.dart';
import '../engagement/progress_controller.dart';
import '../purchases/no_ads_controller.dart';
import 'auth_service.dart';
import 'supabase_provider.dart';

/// Suppression du compte (T13, App Store 5.1.1(v) et Google Play).
///
/// 1. Compte serveur, s'il y a une session : `delete_account()` supprime
///    l'utilisateur et ses données (cascade, voir
///    `supabase/migrations/*_delete_account.sql`). En cas d'échec (hors
///    ligne…), l'exception remonte et rien n'est effacé en local.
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
        // TODO(T13) : compte lié à Apple (T12) → révoquer aussi le jeton
        // Apple côté serveur (TN3194), voir `AppleSignIn.request`.
        await client.rpc<void>('delete_account');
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
