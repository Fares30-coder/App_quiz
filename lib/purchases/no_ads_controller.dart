import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../analytics/analytics.dart';
import '../backend/auth_service.dart';
import '../data/progress_repository.dart';
import '../engagement/progress_sync.dart';
import 'purchase_backend.dart';

/// Achat « sans pub » (T23, ADR 0002).
///
/// Deux sources pour couper les pubs (`adsRemovedProvider`) :
/// - le droit RevenueCat de l'appareil ([NoAdsState.purchased]) : effet
///   immédiat après l'achat, suivi en continu (remboursement) ;
/// - le droit enregistré par le serveur ([serverAdsRemovedProvider]), mis
///   en cache local. Le gel offert chaque semaine ne dépend que du serveur.
class NoAdsState {
  const NoAdsState({
    this.available = false,
    this.offer,
    this.purchased = false,
    this.busy = false,
  });

  /// SDK configuré pour le compte connecté (clé présente, session ouverte).
  final bool available;

  /// Produit chargé depuis le store (prix localisé), `null` sinon.
  final NoAdsOffer? offer;

  /// Droit actif d'après RevenueCat.
  final bool purchased;

  /// Achat ou restauration en cours.
  final bool busy;

  NoAdsState copyWith({
    bool? available,
    NoAdsOffer? offer,
    bool? purchased,
    bool? busy,
  }) =>
      NoAdsState(
        available: available ?? this.available,
        offer: offer ?? this.offer,
        purchased: purchased ?? this.purchased,
        busy: busy ?? this.busy,
      );
}

final purchaseBackendProvider =
    Provider<PurchaseBackend>((ref) => RevenueCatBackend());

/// Clé publique RevenueCat de la plateforme, `null` : achat non proposé.
final revenueCatKeyProvider = Provider<String?>((ref) => revenueCatApiKey());

/// Délai avant de relire le serveur après un achat (le webhook RevenueCat
/// arrive en général en quelques secondes) : gel de la semaine offert.
const serverRecheckDelay = Duration(seconds: 15);

class NoAdsController extends Notifier<NoAdsState> {
  /// Incrémenté à chaque changement de compte : une identification, un
  /// achat ou une mise à jour lancés pour l'ancien compte sont ignorés.
  int _generation = 0;

  /// Identification en cours (une seule à la fois).
  Future<void>? _identifying;

  PurchaseBackend get _backend => ref.read(purchaseBackendProvider);

  @override
  NoAdsState build() {
    final key = ref.watch(revenueCatKeyProvider);
    final userId = ref.watch(authUserIdProvider);
    final generation = ++_generation;
    _identifying = null;
    if (key == null || userId == null) return const NoAdsState();
    var disposed = false;
    var building = true;
    void apply(bool removed) {
      if (!disposed && generation == _generation && state.available) {
        state = state.copyWith(purchased: removed);
      }
    }

    final stopListening = _backend.listen((removed) {
      // Le SDK RevenueCat appelle l'écouteur tout de suite s'il a des infos
      // en cache (cas d'un changement de compte) : on est encore dans
      // build(), l'état n'existe pas encore. Mise à jour reportée.
      building ? scheduleMicrotask(() => apply(removed)) : apply(removed);
    });
    // Lancement hors ligne ou store indisponible : nouvel essai au retour
    // au premier plan, sinon achat et restauration resteraient impossibles.
    final lifecycle = AppLifecycleListener(onResume: () {
      if (generation == _generation && !state.available) {
        _identify(key, userId, generation);
      }
    });
    ref.onDispose(() {
      disposed = true;
      stopListening();
      lifecycle.dispose();
    });
    _identify(key, userId, generation);
    building = false;
    return const NoAdsState();
  }

  void _identify(String key, String userId, int generation) {
    _identifying ??= _doIdentify(key, userId, generation).whenComplete(() {
      if (generation == _generation) _identifying = null;
    });
  }

  Future<void> _doIdentify(String key, String userId, int generation) async {
    try {
      final purchased = await _backend.identify(key, userId);
      if (generation != _generation) return;
      state = state.copyWith(available: true, purchased: purchased);
      final offer = await _backend.offer();
      if (generation != _generation || offer == null) return;
      state = state.copyWith(offer: offer);
    } catch (e) {
      // Store indisponible, hors ligne… : réessai au retour au premier plan.
      // Jamais l'identifiant dans les logs.
      if (kDebugMode) {
        debugPrint('Achats : configuration impossible (${e.runtimeType})');
      }
    }
  }

  /// Ouvre la feuille de paiement du store. Un double appui est ignoré.
  Future<PurchaseOutcome> purchase() async {
    if (!state.available || state.busy) return PurchaseOutcome.failed;
    final generation = _generation;
    state = state.copyWith(busy: true);
    try {
      final outcome = await _backend.purchase();
      if (outcome == PurchaseOutcome.success) {
        ref
            .read(analyticsProvider)
            .track(AnalyticsEvent.purchase, {'product': 'sans_pub'});
      }
      if (generation != _generation) return outcome;
      if (outcome == PurchaseOutcome.success) {
        state = state.copyWith(purchased: true);
        _recheckServer();
      }
      return outcome;
    } catch (e) {
      if (kDebugMode) debugPrint('Achat impossible (${e.runtimeType})');
      return PurchaseOutcome.failed;
    } finally {
      if (generation == _generation) state = state.copyWith(busy: false);
    }
  }

  /// « Restaurer mes achats » (exigé par Apple). Renvoie le droit après coup,
  /// `null` en cas d'échec (réseau, store).
  Future<bool?> restore() async {
    if (!state.available || state.busy) return null;
    final generation = _generation;
    state = state.copyWith(busy: true);
    try {
      final restored = await _backend.restore();
      if (generation != _generation) return restored;
      state = state.copyWith(purchased: restored);
      if (restored) _recheckServer();
      return restored;
    } catch (e) {
      if (kDebugMode) debugPrint('Restauration impossible (${e.runtimeType})');
      return null;
    } finally {
      if (generation == _generation) state = state.copyWith(busy: false);
    }
  }

  /// Le webhook met à jour le serveur peu après l'achat : on relit alors le
  /// droit serveur (et le gel de la semaine) via la synchronisation.
  void _recheckServer() {
    final sync = ref.read(progressSyncProvider);
    if (sync == null) return;
    unawaited(
        Future<void>.delayed(serverRecheckDelay, () => sync.sync(force: true)));
  }
}

final noAdsControllerProvider =
    NotifierProvider<NoAdsController, NoAdsState>(NoAdsController.new);

/// Droit « sans pub » enregistré par le serveur (réponse de
/// `claim_weekly_freeze`), gardé en cache pour l'utilisateur concerné :
/// les pubs restent coupées hors ligne.
///
/// Sans compte connecté (session refusée temporairement, 429…, ou avant le
/// premier événement d'auth au lancement), le droit du dernier acheteur vu
/// est gardé : un acheteur ne voit pas de pub le temps que sa session
/// revienne. Un autre compte connecté n'en profite pas (comparaison des
/// UUID). Le cache est vidé à la suppression et à la bascule de compte.
class ServerAdsRemoved extends Notifier<bool> {
  static const storageKey = 'ads_removed_user';

  @override
  bool build() {
    final userId = ref.watch(authUserIdProvider);
    final stored = ref.watch(sharedPreferencesProvider).getString(storageKey);
    if (stored == null) return false;
    return userId == null || stored == userId;
  }

  /// Droit lu sur le serveur pour [userId].
  Future<void> record(String userId, bool adsRemoved) async {
    final prefs = ref.read(sharedPreferencesProvider);
    if (adsRemoved) {
      await prefs.setString(storageKey, userId);
    } else if (prefs.getString(storageKey) == userId) {
      await prefs.remove(storageKey);
    }
    if (ref.read(authUserIdProvider) == userId) state = adsRemoved;
  }

  /// Suppression de compte.
  Future<void> clear() async {
    await ref.read(sharedPreferencesProvider).remove(storageKey);
    state = false;
  }
}

final serverAdsRemovedProvider =
    NotifierProvider<ServerAdsRemoved, bool>(ServerAdsRemoved.new);
