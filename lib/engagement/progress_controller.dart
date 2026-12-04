import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/progress_repository.dart';
import '../models/player_progress.dart';
import 'dates.dart';
import 'paris_day.dart';
import 'streak_rules.dart';
import 'xp.dart';

/// Horloge injectable (tests).
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Ce que le quiz qui vient de se terminer a changé (écran Résultats, Série).
class QuizOutcome {
  const QuizOutcome({
    required this.xp,
    required this.levelBefore,
    required this.levelAfter,
    required this.streakValidatedNow,
    required this.streakCount,
    required this.quizzesToday,
    required this.dailyGoal,
    required this.goalReachedNow,
  });

  final QuizXp xp;
  final LevelProgress levelBefore;
  final LevelProgress levelAfter;

  /// Premier quiz de la journée : afficher l'écran « Série validée ».
  final bool streakValidatedNow;
  final int streakCount;
  final int quizzesToday;
  final int dailyGoal;

  /// L'objectif du jour vient d'être atteint avec ce quiz.
  final bool goalReachedNow;

  bool get leveledUp => levelAfter.level > levelBefore.level;
  bool get goalReached => quizzesToday >= dailyGoal;
}

/// Applique un quiz terminé à la progression (fonction pure).
({PlayerProgress progress, QuizOutcome outcome}) applyQuizCompleted(
  PlayerProgress p,
  QuizXp xp, {
  required DateTime now,
  required bool isDailyChallenge,
  required int score,
  required int total,
  DateTime? challengeDay,
}) {
  final today = dayOf(now);
  final cDay = dayOf(challengeDay ?? parisDayOf(now));
  final played = recordQuizPlayed(p.streak, today);
  final quizzesBefore = p.quizzesOn(today);
  final quizzesToday = quizzesBefore + 1;
  final totalXp = p.totalXp + xp.total;
  var next = p.copyWith(
    totalXp: totalXp,
    streak: played.streak,
    quizzesDay: today,
    quizzesCount: quizzesToday,
  );
  if (isDailyChallenge && !p.challengePlayedOn(cDay)) {
    next = next.copyWith(
      challengeDay: cDay,
      challengeScore: score,
      challengeTotal: total,
    );
  }
  return (
    progress: next,
    outcome: QuizOutcome(
      xp: xp,
      levelBefore: levelFor(p.totalXp),
      levelAfter: levelFor(totalXp),
      streakValidatedNow: played.validatedNow,
      streakCount: played.streak.count,
      quizzesToday: quizzesToday,
      dailyGoal: p.dailyGoal,
      goalReachedNow:
          quizzesBefore < p.dailyGoal && quizzesToday >= p.dailyGoal,
    ),
  );
}

/// L'écran « Série en danger » doit-il s'afficher à l'ouverture ?
/// Une fois par jour au plus, après l'heure du rappel (20 h 30 si aucun),
/// si la série n'est pas validée aujourd'hui et qu'aucun gel n'est en réserve.
bool shouldShowStreakDanger(PlayerProgress p, DateTime now) {
  final today = dayOf(now);
  if (!streakAtRisk(p.streak, today)) return false;
  if (p.streak.freezes > 0) return false;
  if (isSameDay(p.dangerShownDay, today)) return false;
  final minutes = now.hour * 60 + now.minute;
  return minutes >= (p.reminderMinutes ?? defaultReminderMinutes);
}

class ProgressController extends Notifier<PlayerProgress> {
  ProgressRepository get _repo => ref.read(progressRepositoryProvider);
  DateTime _now() => ref.read(clockProvider)();

  @override
  PlayerProgress build() {
    final loaded = _repo.load();
    // Applique les jours manqués (gels / perte de série) dès l'ouverture.
    final settled = loaded.copyWith(
      streak: settleStreak(loaded.streak, dayOf(_now())),
    );
    if (settled.streak != loaded.streak) _repo.save(settled);
    return settled;
  }

  void _set(PlayerProgress next) {
    state = next;
    _repo.save(next);
  }

  /// Progression fusionnée avec le serveur (`ProgressSync`) : les jours
  /// manqués sont appliqués comme à l'ouverture, puis le cache local est mis
  /// à jour.
  void replaceFromServer(PlayerProgress merged) => _set(merged.copyWith(
        streak: settleStreak(merged.streak, dayOf(_now())),
      ));

  /// Fin du premier lancement (consentement + objectif).
  void finishOnboarding({required int dailyGoal, required int? reminder}) {
    _set(state.copyWith(
      onboardingDone: true,
      dailyGoal: dailyGoal.clamp(1, 3),
      reminderMinutes: () => reminder,
    ));
    // Le rappel est programmé par reminderSchedulerProvider (lib/reminder/).
  }

  void setGoalAndReminder({required int dailyGoal, required int? reminder}) {
    _set(state.copyWith(
      dailyGoal: dailyGoal.clamp(1, 3),
      reminderMinutes: () => reminder,
    ));
  }

  /// Heure du rappel (minutes depuis minuit) ; null = pas de rappel.
  void setReminder(int? minutes) =>
      _set(state.copyWith(reminderMinutes: () => minutes));

  QuizOutcome completeQuiz(
    QuizXp xp, {
    required bool isDailyChallenge,
    required int score,
    required int total,
    DateTime? challengeDay,
  }) {
    final result = applyQuizCompleted(
      state,
      xp,
      now: _now(),
      isDailyChallenge: isDailyChallenge,
      score: score,
      total: total,
      challengeDay: challengeDay,
    );
    _set(result.progress);
    return result.outcome;
  }

  /// Défi du jour déjà joué selon le serveur (autre appareil, cache local
  /// effacé) : l'accueil l'affiche comme joué, avec le score s'il est connu.
  /// XP, série et compteur du jour viennent du sync avec le serveur.
  void markChallengePlayed({int? score, int? total}) {
    final today = parisDayOf(_now());
    if (state.challengePlayedOn(today)) return;
    _set(state.copyWith(
      challengeDay: today,
      challengeScore: score ?? 0,
      challengeTotal: total ?? 0,
    ));
  }

  void setSoundEnabled(bool enabled) =>
      _set(state.copyWith(soundEnabled: enabled));

  void markDangerShown() => _set(state.copyWith(dangerShownDay: dayOf(_now())));

  /// Suppression du compte : progression effacée, retour au premier
  /// lancement (`AccountDeletion`).
  void reset() => _set(const PlayerProgress());

  /// Connexion à un autre compte existant (`AccountLink.switchTo`) : la
  /// progression du compte quitté (XP, série, quiz du jour) est oubliée, le
  /// profil du nouveau compte arrive par la synchronisation. Gardés : les
  /// réglages de l'appareil et le défi du jour déjà joué ici (pas de
  /// seconde partie du même défi en changeant de compte).
  void resetForNewAccount() => _set(PlayerProgress(
        onboardingDone: state.onboardingDone,
        dailyGoal: state.dailyGoal,
        reminderMinutes: state.reminderMinutes,
        soundEnabled: state.soundEnabled,
        challengeDay: state.challengeDay,
        challengeScore: state.challengeScore,
        challengeTotal: state.challengeTotal,
        dangerShownDay: state.dangerShownDay,
      ));

  /// Gel obtenu (pub récompensée à l'étape 3, ou offert aux joueurs « sans pub »).
  void addStreakFreeze() =>
      _set(state.copyWith(streak: addFreeze(state.streak)));
}

final progressControllerProvider =
    NotifierProvider<ProgressController, PlayerProgress>(
  ProgressController.new,
);
