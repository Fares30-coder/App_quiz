import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../backend/auth_service.dart';
import '../backend/supabase_progress_source.dart';
import '../backend/supabase_provider.dart';
import '../data/pending_offline_day_repository.dart';
import '../data/pending_quiz_repository.dart';
import '../models/freeze_grant.dart';
import '../models/offline_day.dart';
import '../models/player_progress.dart';
import '../models/quiz_submission.dart';
import '../models/server_profile.dart';
import '../models/streak.dart';
import '../purchases/no_ads_controller.dart';
import 'dates.dart';
import 'progress_controller.dart';

/// Règle de fusion (voir aussi `supabase/README.md`) :
/// - tant que `last_quiz_at` du serveur est `null` (aucun quiz soumis via
///   `submit_quiz()` ni journée validée par `validate_offline_day()`), la
///   progression locale est conservée telle quelle ;
/// - dès qu'il est renseigné, le serveur fait foi pour XP, série, gels et
///   compteur de quiz du jour (il les a recalculés lui-même) ;
/// - l'objectif du jour reste un choix local, jamais remplacé par le serveur
///   (il lui est envoyé via `set_daily_goal`).
/// Les jours affichés de la semaine (joués / gelés) restent ceux de l'appareil.
/// Compteur du jour : le plus grand des deux pour un même jour (les quiz
/// hors ligne suivants du jour ne sont comptés que par l'appareil, le
/// serveur ne valide qu'une fois la journée hors ligne). Si le jour local est
/// postérieur à celui du serveur (journée hors ligne refusée, par exemple
/// au plafond), le compteur local du jour est gardé : la jauge du jour ne
/// retombe pas à 0.
PlayerProgress mergeServerProgress(PlayerProgress local, ServerProfile server) {
  if (server.lastQuizAt == null) return local;
  final localDay = local.quizzesDay;
  final serverDay = server.quizDay;
  final localAhead = localDay != null &&
      (serverDay == null || daysBetween(serverDay, localDay) > 0);
  final serverCount = serverDay == null ? 0 : server.quizCount;
  final sameDay = isSameDay(localDay, serverDay);
  return local.copyWith(
    totalXp: server.xp,
    streak: Streak(
      count: server.streak,
      lastPlayed: server.lastPlayedDay,
      freezes: server.freezes,
      playedDays: local.streak.playedDays,
      frozenDays: local.streak.frozenDays,
    ),
    quizzesDay: localAhead ? localDay : serverDay,
    quizzesCount: localAhead || (sameDay && local.quizzesCount > serverCount)
        ? local.quizzesCount
        : serverCount,
  );
}

/// Synchronisation de la progression avec `profiles`, toujours en
/// arrière-plan et sans jamais lever d'erreur : au lancement (dès qu'une
/// session existe) et au retour au premier plan, au plus une fois par
/// [minInterval]. Sans session ou hors ligne : aucun effet, mode local.
///
/// Les quiz terminés passent par une file locale ([PendingQuizRepository]) :
/// envoyés aussitôt à `submit_quiz`, sinon au sync suivant. Tant que la file
/// n'est pas vide, la progression locale (en avance) n'est pas remplacée.
///
/// Un quiz local (hors ligne) qui valide la journée passe par une seconde
/// file ([PendingOfflineDayRepository]) : `validate_offline_day` est appelée
/// au sync suivant, avant d'appliquer le profil serveur, pour garder la série
/// (ni XP ni classement). Les deux files sont envoyées dans l'ordre joué.
class ProgressSync {
  ProgressSync(
    this._ref,
    this._source,
    this._queue,
    this._days, {
    this.minInterval = const Duration(minutes: 1),
  });

  final Ref _ref;
  final SupabaseProgressSource _source;
  final PendingQuizRepository _queue;
  final PendingOfflineDayRepository _days;
  final Duration minInterval;

  Future<void>? _pending;
  Future<void>? _flushing;
  DateTime? _lastAttempt;

  /// `last_quiz_at` du dernier profil appliqué : une lecture plus ancienne
  /// (partie avant un envoi de quiz) ne l'écrase pas.
  DateTime? _appliedQuizAt;

  /// Envoie les quiz en attente, lit le profil serveur, le fusionne, puis
  /// envoie l'objectif du jour s'il diffère (ce qui réessaie aussi un envoi
  /// précédent échoué). [force] ignore [minInterval] (nouvelle session).
  ///
  /// Un sync lancé pour un autre compte (changement de compte pendant
  /// l'appel, T12) est suivi d'un nouveau sync pour le compte courant.
  Future<void> sync({bool force = false}) {
    final pending = _pending;
    final userId = _ref.read(authUserIdProvider);
    if (pending != null) {
      if (_pendingUserId == userId) return pending;
      return pending.then((_) => sync(force: true));
    }
    _pendingUserId = userId;
    return _pending = _sync(force).whenComplete(() => _pending = null);
  }

  String? _pendingUserId;

  /// Changement de compte (connexion à un compte existant, T12) : le profil
  /// du nouveau compte s'applique quel que soit son `last_quiz_at`.
  void _accountChanged() => _appliedQuizAt = null;

  Future<void> _sync(bool force) async {
    final userId = _ref.read(authUserIdProvider);
    if (userId == null) return;
    final last = _lastAttempt;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < minInterval) {
      return;
    }
    _lastAttempt = DateTime.now();
    try {
      await _flush();
    } catch (e) {
      _log('quiz en attente non envoyés, réessai au prochain sync', e);
    }
    try {
      final server = await _source.fetch(userId);
      // Compte changé pendant la lecture : profil de l'ancien compte ignoré.
      if (server == null || !_sameUser(userId)) return;
      final local = _ref.read(progressControllerProvider);
      if (_queue.isEmpty && _days.isEmpty) _apply(server);
      if (local.onboardingDone && local.dailyGoal != server.dailyGoal) {
        await _source.setDailyGoal(local.dailyGoal);
      }
    } catch (e) {
      _log('synchronisation impossible, mode local', e);
    }
    try {
      await _claimWeeklyFreeze(userId);
    } catch (e) {
      _log('droit « sans pub » non relu, réessai au prochain sync', e);
    }
  }

  /// Droit « sans pub » vu par le serveur (mis en cache) et gel offert de la
  /// semaine (`claim_weekly_freeze`, T23). Seulement files vidées : la RPC
  /// applique les jours manqués (même règle que [grantRewardedFreeze]).
  /// Pour un joueur sans droit, le serveur ne modifie rien.
  Future<void> _claimWeeklyFreeze(String userId) async {
    if (!_queue.isEmpty || !_days.isEmpty) return;
    final result = await _source.claimWeeklyFreeze();
    if (!_sameUser(userId)) return;
    await _ref
        .read(serverAdsRemovedProvider.notifier)
        .record(userId, result.adsRemoved);
    if (!result.adsRemoved) return;
    // Quiz terminé pendant l'appel : le profil renvoyé ne le compte pas
    // encore, il ne doit pas remplacer la progression locale (en avance).
    // Le gel accordé sera repris au prochain profil serveur.
    if (!_queue.isEmpty || !_days.isEmpty) return;
    if (result.profile.lastQuizAt != null) {
      _apply(result.profile);
    } else if (result.granted) {
      _ref.read(progressControllerProvider.notifier).addStreakFreeze();
    }
  }

  /// XP validés par le serveur, par quiz envoyé (lus par [submitQuiz]).
  final _xpGained = <String, int>{};

  /// Quiz terminé (mode Supabase) : mis en file puis envoyé en arrière-plan.
  /// La réponse du serveur remplace la progression locale (règle de fusion).
  /// Sans session ou hors ligne : réessai au prochain [sync].
  /// Un quiz joué sous un autre compte (ou sans compte) est ignoré.
  ///
  /// Renvoie les XP accordés par le serveur pour ce quiz (`xp_gained`), ou
  /// `null` s'il n'a pas pu être validé tout de suite.
  Future<int?> submitQuiz(QuizSubmission submission) async {
    if (submission.userId != _ref.read(authUserIdProvider)) return null;
    await _queue.add(submission);
    try {
      await _flush();
    } catch (e) {
      _log('quiz non envoyé, réessai au prochain sync', e);
    }
    // Joueur « sans pub » : gel de la semaine demandé aussi en fin de quiz.
    if (_ref.read(serverAdsRemovedProvider)) {
      try {
        await _claimWeeklyFreeze(submission.userId);
      } catch (e) {
        _log('gel de la semaine non demandé, réessai au prochain sync', e);
      }
    }
    return _xpGained.remove(submission.id);
  }

  /// Quiz local (hors ligne, lot `assets/`) qui vient de valider la journée
  /// en mode Supabase : mémorisé sous le compte connecté, puis envoyé à
  /// `validate_offline_day` (tout de suite si possible, sinon au prochain
  /// [sync]). Sans session : rien (la progression locale reste celle de
  /// l'appareil tant que le serveur n'a aucun quiz).
  Future<void> recordOfflineDay(DateTime playedAt) async {
    final userId = _ref.read(authUserIdProvider);
    if (userId == null) return;
    await _days.add(OfflineDay(userId: userId, playedAt: playedAt));
    try {
      await _flush();
    } catch (e) {
      _log('journée hors ligne non envoyée, réessai au prochain sync', e);
    }
  }

  /// Avant une pub récompensée : session ouverte et files vidées (quiz et
  /// journées hors ligne envoyés). Sinon, la RPC appliquerait les jours
  /// manqués avant un quiz d'hier encore en attente et casserait la série.
  /// Ne lève jamais : `false` si un gel ne peut pas être enregistré.
  Future<bool> readyForFreezeGrant() async {
    if (_ref.read(authUserIdProvider) == null) return false;
    try {
      await _flush();
    } catch (e) {
      _log('files non envoyées avant le gel', e);
    }
    return _queue.isEmpty && _days.isEmpty;
  }

  /// Gel après une pub récompensée (`grant_rewarded_freeze`), files vidées
  /// d'abord (voir [readyForFreezeGrant]). Le profil renvoyé remplace la
  /// progression locale (règle de fusion) ; si le serveur n'a encore aucun
  /// quiz (`last_quiz_at` null, local conservé), le gel accordé est ajouté
  /// localement. Lève une erreur sans session, si des envois restent en
  /// attente, ou en cas d'échec réseau / serveur.
  Future<FreezeGrantResult> grantRewardedFreeze() async {
    if (!await readyForFreezeGrant()) {
      throw StateError('aucune session ou progression en attente d\'envoi');
    }
    final userId = _ref.read(authUserIdProvider);
    if (userId == null || !_sameUser(userId)) {
      throw StateError('compte changé pendant la préparation du gel');
    }
    final result = await _source.grantRewardedFreeze();
    // Compte changé pendant l'appel : rien d'appliqué au nouveau compte.
    if (!_sameUser(userId)) return result;
    if (result.profile.lastQuizAt != null) {
      _apply(result.profile);
    } else if (result.granted) {
      _ref.read(progressControllerProvider.notifier).addStreakFreeze();
    }
    return result;
  }

  /// Un seul envoi des files à la fois (quiz terminé pendant un sync).
  Future<void> _flush() =>
      _flushing ??= _flushQueue().whenComplete(() => _flushing = null);

  /// Envoie les deux files (quiz servis, journées hors ligne) dans l'ordre
  /// joué : une journée hors ligne de la veille passe avant un quiz servi
  /// aujourd'hui (sinon la veille compterait comme manquée). Une entrée
  /// refusée définitivement est abandonnée ; une erreur passagère arrête
  /// l'envoi (files conservées). Les entrées d'un autre compte et celles trop
  /// anciennes pour le serveur (plus de 6 h) sont abandonnées sans envoi.
  Future<void> _flushQueue() async {
    final userId = _ref.read(authUserIdProvider);
    if (userId == null) return;
    ServerProfile? last;
    var submitted = false;
    while (true) {
      final now = _ref.read(clockProvider)();
      await _queue.removeWhere((s) => s.userId != userId || s.isExpiredAt(now));
      await _days.removeWhere((d) => d.userId != userId || d.isExpiredAt(now));
      final quizzes = _queue.load();
      final days = _days.load();
      if (quizzes.isEmpty && days.isEmpty) break;
      final day = days.isEmpty ? null : days.first;
      final quiz = quizzes.isEmpty ? null : quizzes.first;
      // Compte changé (bascule T12) : rien n'est envoyé avec la session du
      // nouveau compte. Vérifié juste avant chaque appel (aucun await entre
      // les deux) et après chaque réponse.
      if (!_sameUser(userId)) return;
      if (day != null &&
          (quiz == null || !quiz.playedAt.isBefore(day.playedAt))) {
        try {
          final profile = (await _source.validateOfflineDay(day)).profile;
          if (!_sameUser(userId)) return;
          last = profile;
        } catch (e) {
          if (!isRejectedQuiz(e)) rethrow;
          _log('journée hors ligne refusée par le serveur, abandonnée', e);
        }
        await _days.remove(day);
        continue;
      }
      final next = quiz!;
      try {
        final result = await _source.submitQuiz(next);
        if (!_sameUser(userId)) return;
        last = result.profile;
        submitted = true;
        _xpGained[next.id] = result.xpGained;
      } catch (e) {
        if (!isRejectedQuiz(e)) rethrow;
        _log('quiz refusé par le serveur, abandonné', e);
      }
      await _queue.remove(next.id);
    }
    if (last != null && _sameUser(userId)) _apply(last);
    if (submitted) _ref.read(validatedQuizzesProvider.notifier).state++;
  }

  /// Vrai si [userId] est toujours le compte connecté : celui vu par l'app
  /// et celui de la session du client (dont le jeton part avec les appels ;
  /// il change dès la fin de `signInWithIdToken`, avant le flux d'auth).
  /// Sans session côté client, seul l'identifiant de l'app compte (les
  /// appels partent alors sans jeton utilisateur et sont refusés).
  bool _sameUser(String userId) {
    if (_ref.read(authUserIdProvider) != userId) return false;
    final current = _ref.read(supabaseClientProvider)?.auth.currentUser?.id;
    return current == null || current == userId;
  }

  /// Applique le profil serveur selon [mergeServerProgress].
  void _apply(ServerProfile server) {
    final at = server.lastQuizAt;
    final applied = _appliedQuizAt;
    if (at != null && applied != null && at.isBefore(applied)) return;
    if (at != null) _appliedQuizAt = at;
    final local = _ref.read(progressControllerProvider);
    final merged = mergeServerProgress(local, server);
    if (!identical(merged, local)) {
      _ref.read(progressControllerProvider.notifier).replaceFromServer(merged);
    }
  }

  /// Envoie l'objectif du jour qui vient de changer. En cas d'échec, il sera
  /// renvoyé au prochain [sync] (comparaison avec le serveur).
  Future<void> pushDailyGoal(int goal) async {
    if (_ref.read(authUserIdProvider) == null) return;
    try {
      await _source.setDailyGoal(goal);
    } catch (e) {
      _log('envoi de l\'objectif impossible, réessai au prochain sync', e);
    }
  }
}

/// Jamais de données de session : type et code d'erreur seulement.
void _log(String message, Object error) {
  if (!kDebugMode) return;
  final detail = [
    error.runtimeType,
    if (error is PostgrestException) error.code,
  ].whereType<Object>().join(' ');
  debugPrint('Sync : $message ($detail)');
}

/// Nombre de quiz validés par le serveur depuis le lancement (incrémenté
/// après chaque envoi réussi de la file) : le classement s'y abonne pour se
/// recharger.
final validatedQuizzesProvider = StateProvider<int>((ref) => 0);

/// Synchronisation, `null` en mode 100 % local (aucun appel).
/// Lu par `RootGate` : se lance à l'ouverture de session et au premier plan.
final progressSyncProvider = Provider<ProgressSync?>((ref) {
  final client = ref.watch(supabaseClientProvider);
  if (client == null) return null;
  final sync = ProgressSync(
    ref,
    SupabaseProgressSource(client),
    ref.watch(pendingQuizRepositoryProvider),
    ref.watch(pendingOfflineDayRepositoryProvider),
  );

  // Lancement : dès que la connexion (anonyme ou restaurée) aboutit.
  ref.listen<String?>(
    authUserIdProvider,
    (previous, next) {
      if (previous != null && next != previous) sync._accountChanged();
      if (next != null && next != previous) unawaited(sync.sync(force: true));
    },
    fireImmediately: true,
  );
  // Objectif du jour modifié (premier lancement ou profil).
  ref.listen<int>(
    progressControllerProvider.select((p) => p.dailyGoal),
    (previous, next) {
      if (previous != null && previous != next) {
        unawaited(sync.pushDailyGoal(next));
      }
    },
  );
  final lifecycle =
      AppLifecycleListener(onResume: () => unawaited(sync.sync()));
  ref.onDispose(lifecycle.dispose);
  return sync;
});
