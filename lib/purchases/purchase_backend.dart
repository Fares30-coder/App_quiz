import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:purchases_flutter/purchases_flutter.dart';

/// Identifiant du produit dans App Store Connect et la Play Console
/// (non consommable / produit unique), ADR 0002.
const noAdsProductId = 'quizzeo_sans_pub';

/// Nom (lookup key) du droit dans RevenueCat.
const noAdsEntitlement = 'sans_pub';

/// Clé publique RevenueCat de la plateforme (`appl_…` sur iOS, `goog_…` sur
/// Android), passée par `--dart-define` (config/*.json, ignoré par git).
/// `null` si absente ou mal formée : l'achat n'est pas proposé.
/// Jamais de clé secrète (`sk_…`) : refusée ici et par tool/check_config.sh.
String? revenueCatApiKey({TargetPlatform? platform}) {
  const ios = String.fromEnvironment('REVENUECAT_IOS_KEY');
  const android = String.fromEnvironment('REVENUECAT_ANDROID_KEY');
  return switch (platform ?? defaultTargetPlatform) {
    TargetPlatform.iOS => ios.startsWith('appl_') ? ios : null,
    TargetPlatform.android => android.startsWith('goog_') ? android : null,
    _ => null,
  };
}

/// Produit tel que le store le présente (prix localisé, jamais en dur).
class NoAdsOffer {
  const NoAdsOffer({required this.priceString});

  final String priceString;
}

enum PurchaseOutcome {
  /// Droit actif après l'achat.
  success,

  /// Le joueur a fermé la feuille de paiement.
  cancelled,

  /// Paiement en attente (Google : paiement différé, contrôle parental).
  pending,

  /// Achats désactivés sur l'appareil (contrôle parental iOS…).
  notAllowed,

  /// Réseau, store indisponible…
  failed,
}

/// Accès au SDK d'achat. Remplacé par un faux dans les tests.
abstract class PurchaseBackend {
  /// Configure le SDK pour [appUserId] (identifiant Supabase), ou change
  /// d'utilisateur s'il l'est déjà. Renvoie le droit actuel (cache du SDK
  /// hors ligne).
  Future<bool> identify(String apiKey, String appUserId);

  /// Suit les changements de droit (achat, remboursement, autre appareil).
  /// Renvoie la fonction qui arrête le suivi.
  void Function() listen(void Function(bool adsRemoved) onChange);

  Future<NoAdsOffer?> offer();

  Future<PurchaseOutcome> purchase();

  /// Restaure les achats du compte store. Renvoie le droit après coup.
  Future<bool> restore();

  /// Suppression de compte : détache l'utilisateur du SDK.
  Future<void> logOut();
}

bool _hasNoAds(CustomerInfo info) =>
    info.entitlements.active[noAdsEntitlement]?.isActive ?? false;

class RevenueCatBackend implements PurchaseBackend {
  bool _configured = false;
  String? _userId;
  StoreProduct? _product;

  /// Identifications exécutées l'une après l'autre : jamais deux
  /// `configure` en parallèle (changements de compte rapprochés).
  Future<void> _chain = Future<void>.value();

  @override
  Future<bool> identify(String apiKey, String appUserId) {
    final run = _chain.then((_) => _identify(apiKey, appUserId));
    _chain = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  Future<bool> _identify(String apiKey, String appUserId) async {
    if (!_configured) {
      if (kDebugMode) await Purchases.setLogLevel(LogLevel.info);
      // Toujours avec l'identifiant Supabase : jamais d'utilisateur anonyme
      // RevenueCat (un achat doit être rattaché à un compte du serveur).
      await Purchases.configure(
        PurchasesConfiguration(apiKey)..appUserID = appUserId,
      );
      _configured = true;
      _userId = appUserId;
    } else if (_userId != appUserId) {
      await Purchases.logIn(appUserId);
      _userId = appUserId;
    }
    return _hasNoAds(await Purchases.getCustomerInfo());
  }

  @override
  void Function() listen(void Function(bool adsRemoved) onChange) {
    void listener(CustomerInfo info) => onChange(_hasNoAds(info));
    Purchases.addCustomerInfoUpdateListener(listener);
    return () => Purchases.removeCustomerInfoUpdateListener(listener);
  }

  @override
  Future<NoAdsOffer?> offer() async {
    final products = await Purchases.getProducts(
      [noAdsProductId],
      productCategory: ProductCategory.nonSubscription,
    );
    _product = products.isEmpty ? null : products.first;
    final p = _product;
    return p == null ? null : NoAdsOffer(priceString: p.priceString);
  }

  @override
  Future<PurchaseOutcome> purchase() async {
    final product = _product;
    if (product == null) return PurchaseOutcome.failed;
    try {
      final result =
          await Purchases.purchase(PurchaseParams.storeProduct(product));
      return _hasNoAds(result.customerInfo)
          ? PurchaseOutcome.success
          : PurchaseOutcome.failed;
    } on PlatformException catch (e) {
      final code = PurchasesErrorHelper.getErrorCode(e);
      if (kDebugMode) debugPrint('Achat : $code');
      return switch (code) {
        PurchasesErrorCode.purchaseCancelledError => PurchaseOutcome.cancelled,
        PurchasesErrorCode.paymentPendingError => PurchaseOutcome.pending,
        PurchasesErrorCode.purchaseNotAllowedError =>
          PurchaseOutcome.notAllowed,
        // Déjà acheté sur ce compte store : la restauration le rattache.
        PurchasesErrorCode.productAlreadyPurchasedError =>
          await restore() ? PurchaseOutcome.success : PurchaseOutcome.failed,
        _ => PurchaseOutcome.failed,
      };
    }
  }

  @override
  Future<bool> restore() async => _hasNoAds(await Purchases.restorePurchases());

  @override
  Future<void> logOut() async {
    if (!_configured || _userId == null) return;
    await Purchases.logOut();
    _userId = null;
  }
}
