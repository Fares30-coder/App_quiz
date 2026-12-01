import 'dart:async';

import 'package:sentry_flutter/sentry_flutter.dart';

/// DSN Sentry (région UE, `…ingest.de.sentry.io`), par `--dart-define` ou
/// `config/*.json`. Vide : aucun rapport.
const sentryDsn = String.fromEnvironment('SENTRY_DSN');

/// Rapports de plantage (Sentry, région UE). Rien n'est envoyé sans DSN
/// ([sentryDsn]) ni si le joueur a coupé « Statistiques anonymes » au
/// lancement ; s'il le coupe en cours de route, [CrashReports.disable] ferme
/// Sentry tout de suite.
class CrashReports {
  CrashReports._();

  static bool _enabled = false;

  /// Lance [appRunner] sous Sentry si un DSN est fourni et si [enabled],
  /// sinon directement.
  static Future<void> run(
    FutureOr<void> Function() appRunner, {
    required bool enabled,
  }) async {
    _enabled = enabled && sentryDsn.isNotEmpty;
    if (!_enabled) {
      await appRunner();
      return;
    }
    await SentryFlutter.init(configure, appRunner: appRunner);
  }

  /// Réglages : plantages et erreurs seulement, sans donnée personnelle.
  static void configure(SentryFlutterOptions options) {
    options
      ..dsn = sentryDsn
      ..sendDefaultPii = false
      // Pas de mesure de performance ni de capture d'écran.
      ..tracesSampleRate = null
      ..enableAutoPerformanceTracing = false
      ..attachScreenshot = false
      ..attachViewHierarchy = false
      // Aucun fil d'actions (libellés touchés, requêtes, journaux natifs).
      ..enableUserInteractionBreadcrumbs = false
      ..enableAutoNativeBreadcrumbs = false
      ..maxBreadcrumbs = 0
      // Pas d'URL ni de réponse des requêtes en échec (Supabase, RevenueCat).
      ..captureFailedRequests = false
      ..reportPackages = false
      ..beforeSend = (event, hint) => _enabled ? scrub(event) : null;
  }

  /// Ne garde que le type d'erreur et la pile d'appels : les messages
  /// d'exception (Supabase, RevenueCat…) peuvent contenir un identifiant de
  /// compte, un pseudo ou une URL.
  static SentryEvent scrub(SentryEvent event) {
    for (final e in event.exceptions ?? const <SentryException>[]) {
      e.value = null;
    }
    return event
      ..message = null
      ..user = null
      ..request = null
      ..breadcrumbs = null;
  }

  /// Le joueur coupe la mesure : plus aucun envoi pendant cette session.
  static Future<void> disable() async {
    if (!_enabled) return;
    _enabled = false;
    await Sentry.close();
  }
}
