import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:posthog_flutter/posthog_flutter.dart';
import 'package:quizzeo/analytics/analytics.dart';
import 'package:quizzeo/analytics/crash_reports.dart';
import 'package:quizzeo/data/progress_repository.dart';
import 'package:quizzeo/engagement/progress_controller.dart';
import 'package:quizzeo/models/question.dart';
import 'package:quizzeo/quiz/quiz_controller.dart';
import 'package:quizzeo/sound/sound_service.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

final _questions = [
  for (var i = 1; i <= 2; i++)
    Question(
      id: 'q-$i',
      category: 'histoire',
      question: 'Question $i ?',
      answers: const ['bonne', 'b', 'c', 'd'],
      correctIndex: 0,
      explanation: 'Explication',
      difficulty: 1,
    ),
];

void main() {
  late FakeAnalyticsBackend analytics;

  Future<ProviderContainer> container(
      {Map<String, Object> prefs = const {}}) async {
    SharedPreferences.setMockInitialValues(prefs);
    final instance = await SharedPreferences.getInstance();
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(instance),
      clockProvider.overrideWithValue(() => DateTime(2026, 12, 1, 10)),
      soundServiceProvider.overrideWithValue(const SilentSoundService()),
      analyticsBackendProvider.overrideWithValue(analytics),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  Future<void> play(ProviderContainer c,
      {QuizMode mode = QuizMode.category}) async {
    final quiz = c.read(quizControllerProvider.notifier)
      ..start(_questions, mode: mode, category: 'histoire');
    for (var i = 0; i < _questions.length; i++) {
      await quiz.answer(i == 0 ? 0 : 1);
      quiz.next();
    }
  }

  setUp(() => analytics = FakeAnalyticsBackend());

  test('quiz joué : début, fin, puis jour de série (1er quiz du jour)',
      () async {
    final c = await container();
    await play(c);
    expect(analytics.names, ['quiz_start', 'quiz_end', 'streak_day']);
    expect(analytics.events[0].$2, {
      'mode': 'category',
      'category': 'histoire',
      'served': false,
      'resumed': false,
    });
    expect(analytics.events[1].$2,
        {'mode': 'category', 'score': 1, 'total': 2, 'served': false});
    expect(analytics.events[2].$2, {'streak': 1});

    // 2e quiz du même jour : la série est déjà validée.
    analytics.events.clear();
    await play(c);
    expect(analytics.names, ['quiz_start', 'quiz_end']);
  });

  test('aucun identifiant de compte ni contenu de question envoyé', () async {
    final c = await container();
    await play(c, mode: QuizMode.dailyChallenge);
    for (final (_, props) in analytics.events) {
      expect(
          props.keys,
          everyElement(isIn([
            'mode',
            'category',
            'served',
            'resumed',
            'score',
            'total',
            'streak'
          ])));
    }
  });

  test('statistiques coupées : choix gardé, SDK coupé, plus aucun envoi',
      () async {
    final c = await container();
    expect(c.read(analyticsEnabledProvider), isTrue, reason: 'par défaut');
    await c.read(analyticsEnabledProvider.notifier).set(false);
    expect(analytics.enabledCalls, [false]);
    await play(c);
    expect(analytics.events, isEmpty);

    final prefs = await SharedPreferences.getInstance();
    expect(analyticsEnabledIn(prefs), isFalse);

    await c.read(analyticsEnabledProvider.notifier).set(true);
    expect(analytics.enabledCalls, [false, true]);
    await play(c);
    expect(analytics.names, contains('quiz_end'));
  });

  test('choix déjà coupé au lancement : rien envoyé', () async {
    final c = await container(prefs: {'analytics_enabled_v1': false});
    await play(c);
    expect(analytics.events, isEmpty);
  });

  test('réglages PostHog : UE, sans profil, sans géolocalisation ni replay',
      () {
    final config = postHogConfig(enabled: true);
    expect(config.host, 'https://eu.i.posthog.com');
    expect(config.personProfiles, PostHogPersonProfiles.never);
    expect(config.disableGeoIp, isTrue);
    expect(config.sessionReplay, isFalse);
    expect(config.surveys, isFalse);
    expect(config.preloadFeatureFlags, isFalse);
    expect(config.rageClickConfig.enabled, isFalse);
    expect(config.optOut, isFalse);
    expect(postHogConfig(enabled: false).optOut, isTrue);
  });

  test('réglages Sentry : sans donnée perso, capture ni fil d\'actions', () {
    final options = SentryFlutterOptions();
    CrashReports.configure(options);
    expect(options.sendDefaultPii, isFalse);
    expect(options.attachScreenshot, isFalse);
    expect(options.attachViewHierarchy, isFalse);
    expect(options.enableUserInteractionBreadcrumbs, isFalse);
    expect(options.enableAutoNativeBreadcrumbs, isFalse);
    expect(options.maxBreadcrumbs, 0);
    expect(options.captureFailedRequests, isFalse);
    expect(options.tracesSampleRate, isNull);
  });

  test('rapport de plantage : message, compte et requête retirés', () {
    final event = SentryEvent(
      message: SentryMessage('pseudo Zébulon'),
      user: SentryUser(id: 'uuid-du-compte'),
      request:
          SentryRequest(url: 'https://x.supabase.co/rest/v1/profiles?id=1'),
      exceptions: [
        SentryException(
            type: 'PostgrestException', value: 'id uuid-du-compte introuvable'),
      ],
    );
    final scrubbed = CrashReports.scrub(event);
    expect(scrubbed.message, isNull);
    expect(scrubbed.user, isNull);
    expect(scrubbed.request, isNull);
    expect(scrubbed.exceptions!.single.type, 'PostgrestException');
    expect(scrubbed.exceptions!.single.value, isNull);
  });
}
