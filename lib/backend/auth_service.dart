import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/pending_offline_day_repository.dart';
import '../data/pending_quiz_repository.dart';
import 'supabase_provider.dart';

/// Connexion anonyme Supabase, toujours en arrière-plan.
///
/// Une session existante (restaurée du stockage sécurisé) est réutilisée ;
/// sinon un compte anonyme est créé. Hors ligne ou en cas d'erreur, l'app
/// reste jouable en local et une nouvelle tentative a lieu au retour au
/// premier plan (au plus une fois par [retryDelay]) ou au prochain lancement.
///
/// Rafraîchissement refusé : GoTrue efface la session pour **toute** erreur
/// 4xx (limite de débit 429 comprise) et émet `signedOut` avec une raison
/// autre que `userInitiated`. Le service garde la dernière session connue
/// et la retente ([_signInIfNeeded]) :
/// - réussite : même compte, rien de perdu ;
/// - erreur passagère (429, réseau, 5xx, voir [_isTransient]) : le compte est
///   gardé (session remise dans le stockage pour le prochain lancement),
///   l'app reste en local et retente au premier plan (au plus une fois par
///   [retryDelay]) ;
/// - autre refus (compte purgé, T14 : `refresh_token_not_found`,
///   `session_not_found`, `user_not_found`…) : nouveau compte anonyme.
/// Rien n'est retenté ni recréé pendant une suppression de compte
/// ([suspendAutoSignIn]) ni après une déconnexion volontaire.
class AuthService {
  AuthService(
    this._auth, {
    LocalStorage? sessionStorage,
    Future<void> Function()? clearLocalData,
    Session? initialSession,
    this.retryDelay = const Duration(minutes: 1),
  })  : _sessionStorage = sessionStorage,
        _clearLocalData = clearLocalData,
        _lastSession = initialSession;

  final GoTrueClient _auth;
  final LocalStorage? _sessionStorage;

  /// Données locales liées au compte à effacer à la purge (files des quiz
  /// et des journées hors ligne non envoyés).
  final Future<void> Function()? _clearLocalData;
  final Duration retryDelay;

  Future<void>? _pending;
  DateTime? _lastFailure;
  AppLifecycleListener? _lifecycle;
  StreamSubscription<AuthState>? _debugSubscription;
  StreamSubscription<AuthState>? _expiredSubscription;
  bool _autoSignInSuspended = false;

  /// Dernière session valide vue (lancement ou événement d'auth).
  Session? _lastSession;

  /// Session à récupérer après un rafraîchissement refusé.
  Session? _rescue;

  /// Jeton refusé définitivement : jamais retenté.
  String? _deadRefreshToken;

  /// Pas de nouveau compte automatique jusqu'à [resumeAutoSignIn] ou la fin
  /// de [purgeLocalSession] : appelée avant `delete_account`, pour qu'un
  /// rafraîchissement refusé entre-temps ne recrée pas de compte.
  void suspendAutoSignIn() => _autoSignInSuspended = true;
  void resumeAutoSignIn() => _autoSignInSuspended = false;

  /// Identifiant de l'utilisateur connecté, ou `null`.
  String? get userId => _auth.currentUser?.id;

  /// Lance la connexion sans l'attendre et la retente au premier plan.
  void start() {
    final current = _auth.currentSession;
    if (current != null) {
      _lastSession = current;
    } else if (_lastSession != null) {
      // Session restaurée au lancement puis perdue avant ce point (premier
      // rafraîchissement refusé) : on la retente.
      _rescue = _lastSession;
    }
    unawaited(ensureSignedIn());
    _lifecycle ??= AppLifecycleListener(
      onResume: () => unawaited(ensureSignedIn()),
    );
    _expiredSubscription ??= _auth.onAuthStateChange.listen(
      (state) {
        final session = state.session;
        if (session != null) {
          _lastSession = session;
          _rescue = null;
          return;
        }
        final reason = state.signOutReason;
        if (state.event == AuthChangeEvent.signedOut &&
            reason == SignOutReason.userInitiated) {
          _lastSession = null;
          _rescue = null;
          return;
        }
        if (!_autoSignInSuspended &&
            state.event == AuthChangeEvent.signedOut &&
            reason != null &&
            reason != SignOutReason.userInitiated) {
          final last = _lastSession;
          final token = last?.refreshToken;
          if (last != null && token != null && token != _deadRefreshToken) {
            _rescue = last;
            // supabase_flutter vient d'effacer la session du stockage : on la
            // remet pour le prochain lancement. Repose sur l'ordre des
            // écouteurs (supabase_flutter abonné dans `initialize`, avant ce
            // service) et sur la file série de flutter_secure_storage.
            // Refus définitif : la session morte peut être réécrite une fois
            // (le refus arrive après cet événement) ; elle sera retentée et
            // écartée au lancement suivant (un /token de plus).
            unawaited(_persist(last));
          }
          unawaited(ensureSignedIn());
        }
      },
      onError: (Object _) {},
    );
    if (kDebugMode) {
      String? lastId;
      _debugSubscription ??= _auth.onAuthStateChange.listen(
        (state) {
          final id = state.session?.user.id;
          if (id != lastId) debugPrint('Auth : utilisateur ${id ?? 'aucun'}');
          lastId = id;
        },
        onError: (Object _) {},
      );
    }
  }

  /// Garantit une session (existante ou anonyme). Ne lève jamais d'erreur.
  Future<void> ensureSignedIn() =>
      _pending ??= _signInIfNeeded().whenComplete(() => _pending = null);

  Future<void> _signInIfNeeded() async {
    if (_auth.currentSession != null) {
      _rescue = null;
      return;
    }
    final lastFailure = _lastFailure;
    if (lastFailure != null &&
        DateTime.now().difference(lastFailure) < retryDelay) {
      return;
    }
    final rescue = _rescue;
    final token = rescue?.refreshToken;
    if (rescue != null && token != null && token != _deadRefreshToken) {
      try {
        await _auth.setSession(token);
        if (_auth.currentSession != null) {
          _rescue = null;
          _lastFailure = null;
          return;
        }
        // Résultat écarté par GoTrue (session changée pendant l'appel) :
        // on garde la session à récupérer.
        _lastFailure = DateTime.now();
        return;
      } catch (e) {
        if (_isTransient(e)) {
          // Compte gardé : nouvel essai au premier plan ou au lancement.
          _lastFailure = DateTime.now();
          _logError('session non rafraîchie, compte gardé, mode local', e);
          return;
        }
        _deadRefreshToken = token;
        _rescue = null;
        _logError('session refusée, nouveau compte anonyme', e);
      }
    }
    try {
      await _auth.signInAnonymously();
      _lastFailure = null;
    } catch (e) {
      _lastFailure = DateTime.now();
      _logError('connexion anonyme impossible, mode local', e);
    }
  }

  /// Vrai si une session refusée temporairement attend d'être récupérée
  /// (pas de session active) : le compte existe sans doute encore.
  bool get hasPendingRecovery =>
      _rescue != null && _auth.currentSession == null;

  /// Avant une suppression de compte : récupère la session en attente, sans
  /// jamais créer de compte (appeler [suspendAutoSignIn] avant).
  Future<RecoveryOutcome> recoverForDeletion() async {
    await _pending;
    if (_auth.currentSession != null) return RecoveryOutcome.recovered;
    final token = _rescue?.refreshToken;
    if (token == null) return RecoveryOutcome.none;
    try {
      await _auth.setSession(token);
    } on AuthApiException catch (e) {
      // Seuls ces refus prouvent que le compte (ou la session) n'existe
      // plus : rien à supprimer sur le serveur.
      if (_goneCodes.contains(e.code)) {
        _deadRefreshToken = token;
        _rescue = null;
        return RecoveryOutcome.gone;
      }
      return RecoveryOutcome.retryLater;
    } catch (_) {
      return RecoveryOutcome.retryLater;
    }
    return _auth.currentSession != null
        ? RecoveryOutcome.recovered
        : RecoveryOutcome.retryLater;
  }

  /// Purge locale : déconnexion et effacement de la session du stockage
  /// sécurisé, puis des données locales du compte (quiz en attente).
  /// Appelée par `AccountDeletion` après la suppression côté serveur.
  Future<void> purgeLocalSession() async {
    _lastSession = null;
    _rescue = null;
    try {
      // Efface la session en mémoire avant l'appel réseau (qui peut échouer).
      await _auth.signOut(scope: SignOutScope.local);
    } catch (e) {
      _logError('déconnexion serveur impossible', e);
    }
    try {
      await _sessionStorage?.removePersistedSession();
    } catch (e) {
      _logError('effacement de la session impossible', e);
    }
    try {
      await _clearLocalData?.call();
    } catch (e) {
      _logError('effacement des données locales impossible', e);
    }
    _autoSignInSuspended = false;
  }

  Future<void> _persist(Session session) async {
    try {
      await _sessionStorage?.persistSession(jsonEncode(session.toJson()));
    } catch (e) {
      _logError('session non remise dans le stockage', e);
    }
  }

  void dispose() {
    _lifecycle?.dispose();
    unawaited(_debugSubscription?.cancel());
    unawaited(_expiredSubscription?.cancel());
  }
}

/// Issue de [AuthService.recoverForDeletion].
enum RecoveryOutcome {
  /// Session active (récupérée ou déjà là).
  recovered,

  /// Aucune session en attente : jamais connecté.
  none,

  /// Compte ou session introuvable sur le serveur.
  gone,

  /// Refus passager ou inattendu : réessayer plus tard.
  retryLater,
}

/// Codes GoTrue qui prouvent que le compte ou la session n'existe plus.
const _goneCodes = {
  'refresh_token_not_found',
  'session_not_found',
  'user_not_found',
};

/// Erreur passagère : le compte existe sans doute encore, on le garde.
/// Limite de débit (429), réseau ou serveur (5xx), erreur inattendue.
/// Tout autre refus de l'API d'auth (jeton ou compte introuvable, session
/// révoquée…) est définitif.
bool _isTransient(Object error) {
  if (error is AuthRetryableFetchException) return true;
  if (error is AuthApiException) {
    return error.statusCode == '429' ||
        error.code == 'over_request_rate_limit';
  }
  return error is! AuthException;
}

/// Jamais de jeton : message d'erreur d'auth ou type d'erreur seulement.
void _logError(String message, Object error) {
  if (!kDebugMode) return;
  final detail = [
    error.runtimeType,
    if (error is AuthException) ...[error.statusCode, error.code],
  ].whereType<Object>().join(' ');
  debugPrint('Auth : $message ($detail)');
}

/// Stockage de la session (sécurisé), fourni dans `main()`.
final sessionStorageProvider = Provider<LocalStorage?>((ref) => null);

/// Session restaurée au lancement, lue dans `main()` juste après
/// `initBackend` (avant tout rafraîchissement réseau) : si le premier
/// rafraîchissement échoue avant la création du service, il peut encore la
/// retenter.
final initialSessionProvider = Provider<Session?>((ref) => null);

/// Service d'auth, `null` en mode 100 % local. Sa création lance la
/// connexion en arrière-plan (lu par `RootGate` au premier affichage).
final authServiceProvider = Provider<AuthService?>((ref) {
  final client = ref.watch(supabaseClientProvider);
  if (client == null) return null;
  final service = AuthService(
    client.auth,
    sessionStorage: ref.watch(sessionStorageProvider),
    initialSession: ref.watch(initialSessionProvider),
    // Lu seulement à la purge : quiz et journées hors ligne en attente du
    // compte effacé.
    clearLocalData: () async {
      await ref.read(pendingQuizRepositoryProvider).clear();
      await ref.read(pendingOfflineDayRepositoryProvider).clear();
    },
  )..start();
  ref.onDispose(service.dispose);
  return service;
});

/// Utilisateur Supabase courant (suit `onAuthStateChange`), `null` en mode
/// local ou sans session.
final authUserProvider = StreamProvider<User?>((ref) {
  final client = ref.watch(supabaseClientProvider);
  if (client == null) return Stream.value(null);
  return client.auth.onAuthStateChange
      .map((state) => state.session?.user)
      // Erreurs de rafraîchissement hors ligne : on garde l'état précédent.
      .handleError((Object _) {});
});

/// Identifiant de l'utilisateur, `null` en mode local ou sans session.
final authUserIdProvider = Provider<String?>(
  (ref) => ref.watch(authUserProvider).valueOrNull?.id,
);
