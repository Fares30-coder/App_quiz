import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quizzeo/data/progress_repository.dart';
import 'package:quizzeo/engagement/dates.dart';
import 'package:quizzeo/engagement/progress_controller.dart';
import 'package:quizzeo/models/question.dart';
import 'package:quizzeo/quiz/quiz_controller.dart';
import 'package:quizzeo/screens/result_screen.dart';
import 'package:quizzeo/share/share_service.dart';
import 'package:quizzeo/sound/sound_service.dart';
import 'package:quizzeo/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';
import 'fonts.dart';

final _questions = [
  for (var i = 1; i <= 2; i++)
    Question(
      id: 'q-$i',
      category: 'divers',
      question: 'Question $i ?',
      answers: const ['bonne', 'b', 'c', 'd'],
      correctIndex: 0,
      explanation: 'Explication',
      difficulty: 1,
    ),
];

void main() {
  setUpAll(loadFonts);

  // T40 : date affichée et partage viennent du jour figé de la session
  // (`s.day`), pas de l'horloge locale.
  testWidgets('Résultats : date et partage sur le jour de la session',
      (tester) async {
    tester.view.physicalSize = const Size(390, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // Joueur aux Antilles : encore le 11 chez lui, déjà le 12 à Paris.
    final local = DateTime(2026, 12, 11, 20);
    final sessionDay = DateTime(2026, 12, 12);
    SharedPreferences.setMockInitialValues(
        {'progress_v1': '{"onboardingDone":true}'});
    final prefs = await SharedPreferences.getInstance();
    final share = FakeShareService();
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      clockProvider.overrideWithValue(() => local),
      soundServiceProvider.overrideWithValue(const SilentSoundService()),
      shareServiceProvider.overrideWithValue(share),
    ]);
    addTearDown(c.dispose);

    final quiz = c.read(quizControllerProvider.notifier);
    quiz.start(_questions, mode: QuizMode.dailyChallenge, day: sessionDay);
    for (var i = 0; i < _questions.length; i++) {
      await tester.runAsync(() => quiz.answer(0));
      quiz.next();
    }
    final s = c.read(quizControllerProvider);
    expect(s.isFinished, isTrue);
    expect(s.day, sessionDay);
    expect(dayOf(local), isNot(sessionDay), reason: 'jours bien distincts');

    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(theme: AppTheme.light, home: const ResultScreen()),
    ));
    await tester.pump(const Duration(seconds: 2));

    // Date affichée : 12 déc. (jour de la session), pas 11 déc.
    expect(find.textContaining('Sam. 12 déc.'), findsOneWidget);
    expect(find.textContaining('11 déc.'), findsNothing);

    await tester.ensureVisible(find.text('Partager mon score'));
    await tester.tap(find.text('Partager mon score'));
    await tester.pump();
    final shared = share.shared.single;
    expect(shared.overline, 'DÉFI DU JOUR · 12 DÉC.');
    expect(shared.message, startsWith('Quizzéo · Défi n° 12 · 2/2'));
  });
}
