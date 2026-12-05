import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quizzeo/ads/banner_ads.dart';
import 'package:quizzeo/ads/consent_service.dart';
import 'package:quizzeo/analytics/analytics.dart';
import 'package:quizzeo/backend/auth_service.dart';
import 'package:quizzeo/data/progress_repository.dart';
import 'package:quizzeo/purchases/no_ads_controller.dart';
import 'package:quizzeo/purchases/purchase_backend.dart';
import 'package:quizzeo/screens/no_ads_screen.dart';
import 'package:quizzeo/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

/// Faux SDK d'achat : droit en mémoire, résultat d'achat réglable.
class FakePurchaseBackend implements PurchaseBackend {
  bool owned = false;
  bool ownedOnStore = false;
  PurchaseOutcome outcome = PurchaseOutcome.success;
  NoAdsOffer? product = const NoAdsOffer(priceString: '3,99 €');
  bool failIdentify = false;
  final identified = <String>[];
  int purchases = 0;
  int logOuts = 0;
  void Function(bool)? _listener;

  /// Simule une mise à jour poussée par le SDK (remboursement, autre appareil).
  void push(bool removed) {
    owned = removed;
    _listener?.call(removed);
  }

  @override
  Future<bool> identify(String apiKey, String appUserId) async {
    if (failIdentify) throw Exception('store indisponible');
    identified.add(appUserId);
    return owned;
  }

  @override
  void Function() listen(void Function(bool adsRemoved) onChange) {
    _listener = onChange;
    // Comme le vrai SDK : appel immédiat si des infos sont en cache.
    if (cachedOnListen) onChange(owned);
    return () => _listener = null;
  }

  /// Le SDK a déjà des infos client en cache (après un changement de compte).
  bool cachedOnListen = false;

  @override
  Future<NoAdsOffer?> offer() async => product;

  /// Si non nul, la feuille de paiement reste ouverte jusqu'à sa complétion.
  Completer<void>? purchaseGate;

  @override
  Future<PurchaseOutcome> purchase() async {
    purchases++;
    await purchaseGate?.future;
    if (outcome == PurchaseOutcome.success) owned = true;
    return outcome;
  }

  @override
  Future<bool> restore() async {
    owned = owned || ownedOnStore;
    return owned;
  }

  @override
  Future<void> logOut() async => logOuts++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakePurchaseBackend backend;
  late FakeAnalyticsBackend analytics;

  Future<ProviderContainer> container({
    String? key = 'appl_test',
    String? userId = 'joueur-1',
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      purchaseBackendProvider.overrideWithValue(backend),
      revenueCatKeyProvider.overrideWithValue(key),
      authUserIdProvider.overrideWithValue(userId),
      adsReadyProvider.overrideWithValue(true),
      analyticsBackendProvider.overrideWithValue(analytics),
    ]);
    addTearDown(c.dispose);
    c.listen(noAdsControllerProvider, (_, __) {});
    await pumpEventQueue();
    return c;
  }

  setUp(() {
    backend = FakePurchaseBackend();
    analytics = FakeAnalyticsBackend();
  });

  group('clé RevenueCat', () {
    test('clé publique de la bonne plateforme seulement', () {
      // Sans --dart-define dans les tests : aucune clé.
      expect(revenueCatApiKey(platform: TargetPlatform.iOS), isNull);
      expect(revenueCatApiKey(platform: TargetPlatform.android), isNull);
      expect(revenueCatApiKey(platform: TargetPlatform.macOS), isNull);
    });
  });

  group('NoAdsController', () {
    test(
        'SDK avec infos en cache : écouteur appelé pendant build, sans plantage',
        () async {
      backend
        ..cachedOnListen = true
        ..owned = true;
      final c = await container();
      expect(c.read(noAdsControllerProvider).purchased, isTrue);
      expect(c.read(adsRemovedProvider), isTrue);
    });

    test('sans clé : achat non proposé, SDK jamais configuré', () async {
      final c = await container(key: null);
      expect(c.read(noAdsControllerProvider).available, isFalse);
      expect(backend.identified, isEmpty);
      expect(c.read(adsRemovedProvider), isFalse);
    });

    test('sans session : jamais d\'achat anonyme', () async {
      final c = await container(userId: null);
      expect(c.read(noAdsControllerProvider).available, isFalse);
      expect(backend.identified, isEmpty);
    });

    test('identifié avec l\'id Supabase, prix du store chargé', () async {
      final c = await container();
      final s = c.read(noAdsControllerProvider);
      expect(backend.identified, ['joueur-1']);
      expect(s.available, isTrue);
      expect(s.offer?.priceString, '3,99 €');
      expect(c.read(bannerAllowedProvider), isTrue);
    });

    test('déjà acheté : pubs coupées dès le lancement', () async {
      backend.owned = true;
      final c = await container();
      expect(c.read(adsRemovedProvider), isTrue);
      expect(c.read(bannerAllowedProvider), isFalse);
    });

    test('store indisponible : rien de proposé, pas d\'erreur', () async {
      backend.failIdentify = true;
      final c = await container();
      expect(c.read(noAdsControllerProvider).available, isFalse);
    });

    test('store injoignable au lancement : nouvel essai au premier plan',
        () async {
      backend.failIdentify = true;
      final c = await container();
      expect(c.read(noAdsControllerProvider).available, isFalse);

      backend.failIdentify = false;
      final binding = TestWidgetsFlutterBinding.instance;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(c.read(noAdsControllerProvider).available, isTrue);
      expect(c.read(noAdsControllerProvider).offer?.priceString, '3,99 €');
    });

    test('changement de compte pendant l\'achat : rien d\'écrit', () async {
      final user = StateProvider<String?>((ref) => 'joueur-1');
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final c = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        purchaseBackendProvider.overrideWithValue(backend),
        revenueCatKeyProvider.overrideWithValue('appl_test'),
        authUserIdProvider.overrideWith((ref) => ref.watch(user)),
      ]);
      addTearDown(c.dispose);
      c.listen(noAdsControllerProvider, (_, __) {});
      await pumpEventQueue();

      backend.purchaseGate = Completer<void>();
      final buying = c.read(noAdsControllerProvider.notifier).purchase();
      c.read(user.notifier).state = 'joueur-2';
      c.read(noAdsControllerProvider);
      await pumpEventQueue();
      backend.purchaseGate!.complete();
      await buying;
      await pumpEventQueue();
      expect(backend.identified, ['joueur-1', 'joueur-2']);
      expect(c.read(noAdsControllerProvider).purchased, isFalse,
          reason: 'droit du nouveau compte relu, pas celui de l\'achat');
    });

    test('achat réussi : pubs coupées tout de suite', () async {
      final c = await container();
      final outcome = await c.read(noAdsControllerProvider.notifier).purchase();
      expect(outcome, PurchaseOutcome.success);
      expect(c.read(adsRemovedProvider), isTrue);
      expect(c.read(noAdsControllerProvider).busy, isFalse);
      expect(analytics.names, ['purchase']);
      expect(analytics.events.single.$2, {'product': 'sans_pub'});
    });

    test('achat annulé : pubs gardées', () async {
      backend.outcome = PurchaseOutcome.cancelled;
      final c = await container();
      await c.read(noAdsControllerProvider.notifier).purchase();
      expect(c.read(adsRemovedProvider), isFalse);
      expect(analytics.events, isEmpty, reason: 'achat annulé : rien mesuré');
    });

    test('double appui : un seul achat', () async {
      final c = await container();
      final n = c.read(noAdsControllerProvider.notifier);
      await Future.wait([n.purchase(), n.purchase()]);
      expect(backend.purchases, 1);
    });

    test('remboursement poussé par le SDK : pubs de retour', () async {
      backend.owned = true;
      final c = await container();
      expect(c.read(adsRemovedProvider), isTrue);
      backend.push(false);
      expect(c.read(adsRemovedProvider), isFalse);
    });

    test('restauration : droit retrouvé sur le compte store', () async {
      backend.ownedOnStore = true;
      final c = await container();
      expect(await c.read(noAdsControllerProvider.notifier).restore(), isTrue);
      expect(c.read(adsRemovedProvider), isTrue);
    });

    test('restauration sans achat : faux', () async {
      final c = await container();
      expect(await c.read(noAdsControllerProvider.notifier).restore(), isFalse);
      expect(c.read(adsRemovedProvider), isFalse);
    });

    test('droit serveur seul (autre appareil) : pubs coupées', () async {
      final c = await container();
      await c.read(serverAdsRemovedProvider.notifier).record('joueur-1', true);
      expect(c.read(adsRemovedProvider), isTrue);
      await c.read(serverAdsRemovedProvider.notifier).clear();
      expect(c.read(adsRemovedProvider), isFalse);
    });
  });

  group('écran « sans pub »', () {
    Future<void> pumpScreen(WidgetTester tester, ProviderContainer c) async {
      // Écran de téléphone haut : toute la liste est construite.
      tester.view.physicalSize = const Size(390, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(theme: AppTheme.light, home: const NoAdsScreen()),
      ));
      await tester.pump();
    }

    testWidgets('prix du store affiché, achat puis message', (tester) async {
      final c = await tester.runAsync(container);
      await pumpScreen(tester, c!);
      expect(find.text('3,99 €'), findsOneWidget);
      expect(find.text('Restaurer mes achats'), findsOneWidget);

      await tester.tap(find.text('Supprimer les pubs'));
      await tester.pump();
      await tester.pump();
      expect(backend.purchases, 1);
      expect(find.text('Merci ! Les pubs sont supprimées.'), findsOneWidget);
      expect(find.text('Pubs supprimées'), findsOneWidget);
    });

    testWidgets('sans produit : bouton d\'achat désactivé', (tester) async {
      backend.product = null;
      final c = await tester.runAsync(container);
      await pumpScreen(tester, c!);
      expect(find.text('—'), findsOneWidget);
      final button = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(button.onPressed, isNull);
    });

    testWidgets('restauration sans achat : message', (tester) async {
      final c = await tester.runAsync(container);
      await pumpScreen(tester, c!);
      await tester.ensureVisible(find.text('Restaurer mes achats'));
      await tester.tap(find.text('Restaurer mes achats'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Aucun achat « sans pub » trouvé sur ce compte store.'),
          findsOneWidget);
    });
  });
}
