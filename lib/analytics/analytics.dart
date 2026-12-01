import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:posthog_flutter/posthog_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/progress_repository.dart';
import 'crash_reports.dart';

/// Mesure d'audience (PostHog UE) et rapports de plantage (Sentry UE), voir
/// `docs/decisions/0003-analytics.md`.
///
/// Cadre : exemption de consentement de la CNIL pour la mesure d'audience.
/// Donc : 4 événements seulement ([AnalyticsEvent]), aucun identifiant de
/// compte, aucun profil, pas d'autocapture ni de replay, pas de géolocalisation
/// par IP ; le joueur peut tout couper dans Profil ([analyticsEnabledProvider]).

/// Clé PostHog (clé de projet publique `phc_…`), par `--dart-define` ou
/// `config/*.json`. Vide : aucune mesure (dev, tests).
const postHogApiKey = String.fromEnvironment('POSTHOG_API_KEY');

/// Instance PostHog de l'UE (Francfort).
const postHogHost = 'https://eu.i.posthog.com';

/// Les seuls événements envoyés.
enum AnalyticsEvent {
  quizStart('quiz_start'),
  quizEnd('quiz_end'),
  streakDay('streak_day'),
  purchase('purchase');

  const AnalyticsEvent(this.name);

  final String name;
}

/// Envoi réel des événements. Remplacé par un faux dans les tests.
abstract class AnalyticsBackend {
  void capture(String event, Map<String, Object> properties);

  /// Active ou coupe la collecte (choix du joueur).
  Future<void> setEnabled(bool enabled);
}

/// Aucun envoi : sans clé PostHog, et par défaut dans les tests.
class NoopAnalyticsBackend implements AnalyticsBackend {
  const NoopAnalyticsBackend();

  @override
  void capture(String event, Map<String, Object> properties) {}

  @override
  Future<void> setEnabled(bool enabled) async {}
}

/// Réglages PostHog limités à la mesure d'audience (exemption CNIL).
PostHogConfig postHogConfig({required bool enabled}) =>
    PostHogConfig(postHogApiKey)
      ..host = postHogHost
      ..optOut = !enabled
      // Aucun profil : événements anonymes, jamais rattachés à un compte.
      ..personProfiles = PostHogPersonProfiles.never
      // Pas de localisation déduite de l'adresse IP.
      ..disableGeoIp = true
      // Ouverture / installation / mise à jour de l'app : utile à la
      // rétention, sans contenu.
      ..captureApplicationLifecycleEvents = true
      ..sessionReplay = false
      ..surveys = false
      ..preloadFeatureFlags = false
      ..sendFeatureFlagEvent = false
      ..capturePushNotificationSubscriptions = false
      ..capturePushNotificationOpened = false
      ..debug = kDebugMode
      ..rageClickConfig.enabled = false;

class PostHogAnalyticsBackend implements AnalyticsBackend {
  const PostHogAnalyticsBackend();

  /// À appeler une fois au démarrage (`main`), avant `runApp`.
  static Future<void> setup({required bool enabled}) =>
      Posthog().setup(postHogConfig(enabled: enabled));

  @override
  void capture(String event, Map<String, Object> properties) {
    Posthog().capture(eventName: event, properties: properties);
  }

  @override
  Future<void> setEnabled(bool enabled) =>
      enabled ? Posthog().optIn() : Posthog().optOut();
}

final analyticsBackendProvider =
    Provider<AnalyticsBackend>((ref) => const NoopAnalyticsBackend());

const _enabledKey = 'analytics_enabled_v1';

/// Valeur enregistrée du choix « Statistiques anonymes » (vrai par défaut),
/// lisible avant `runApp`.
bool analyticsEnabledIn(SharedPreferences prefs) =>
    prefs.getBool(_enabledKey) ?? true;

/// Choix du joueur : mesure d'audience et rapports de plantage activés
/// (par défaut) ou coupés. Persisté.
class AnalyticsEnabledController extends Notifier<bool> {
  @override
  bool build() => analyticsEnabledIn(ref.watch(sharedPreferencesProvider));

  Future<void> set(bool enabled) async {
    if (enabled == state) return;
    state = enabled;
    await ref.read(sharedPreferencesProvider).setBool(_enabledKey, enabled);
    await ref.read(analyticsBackendProvider).setEnabled(enabled);
    // Rapports de plantage : coupés tout de suite ; réactivés au prochain
    // lancement.
    if (!enabled) await CrashReports.disable();
  }
}

final analyticsEnabledProvider =
    NotifierProvider<AnalyticsEnabledController, bool>(
        AnalyticsEnabledController.new);

/// Point d'entrée de l'app : n'envoie rien si le joueur a coupé la mesure.
class Analytics {
  const Analytics(this._ref);

  final Ref _ref;

  void track(AnalyticsEvent event,
      [Map<String, Object> properties = const {}]) {
    final backend = _ref.read(analyticsBackendProvider);
    // Sans clé (dev, tests) : rien à envoyer, réglage non lu.
    if (backend is NoopAnalyticsBackend) return;
    if (!_ref.read(analyticsEnabledProvider)) return;
    try {
      backend.capture(event.name, properties);
    } catch (e) {
      // Jamais bloquant pour le jeu.
      debugPrint('Analytics : envoi impossible ($e)');
    }
  }
}

final analyticsProvider = Provider<Analytics>(Analytics.new);
