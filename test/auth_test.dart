import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quizzeo/ads/banner_ads.dart';
import 'package:quizzeo/backend/account_deletion.dart';
import 'package:quizzeo/backend/auth_service.dart';
import 'package:quizzeo/backend/backend_config.dart';
import 'package:quizzeo/backend/identity_sign_in.dart';
import 'package:quizzeo/backend/secure_session_storage.dart';
import 'package:quizzeo/backend/supabase_provider.dart';
import 'package:quizzeo/data/pending_quiz_repository.dart';
import 'package:quizzeo/data/progress_repository.dart';
import 'package:quizzeo/engagement/progress_controller.dart';
import 'package:quizzeo/models/quiz_submission.dart';
import 'package:quizzeo/purchases/no_ads_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _url = 'https://exemple.supabase.co';
const _key = 'sb-exemple-auth-token';

/// Jeton factice (pas de signature vérifiée côté client), expire en 2100.
final _jwt = [
  base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}')),
  base64Url.encode(utf8.encode('{"exp":4102444800,"sub":"u"}')),
  'sig',
].join('.').replaceAll('=', '');

Map<String, dynamic> _session(String userId, {bool apple = false}) => {
      'access_token': _jwt,
      'expires_in': 3600,
      'refresh_token': 'refresh',
      'token_type': 'bearer',
      'user': {
        'id': userId,
        'aud': 'authenticated',
        'app_metadata': <String, dynamic>{
          if (apple) 'providers': ['apple'],
        },
        'user_metadata': <String, dynamic>{},
        'created_at': '2026-11-26T00:00:00Z',
        'is_anonymous': !apple,
      },
    };

/// Faux serveur GoTrue : compte les appels, répond ou simule une panne.
class _FakeServer {
  final requests = <http.Request>[];
  bool offline = false;

  /// Utilisateur supprimé côté serveur : refresh refusé.
  bool refreshRejected = false;

  /// Limite de débit atteinte : refresh refusé en 429.
  bool rateLimited = false;

  /// Compte lié à Apple (sessions renvoyées).
  bool apple = false;

  /// Réponse de l'Edge Function `delete-account` (statut, corps).
  (int, Map<String, dynamic>) deleteResponse = (200, {'ok': true});

  late final client = MockClient((request) async {
    requests.add(request);
    if (offline) throw const SocketException('hors ligne');
    if (rateLimited && request.url.path.endsWith('/token')) {
      return http.Response(
        jsonEncode({
          'code': 429,
          'error_code': 'over_request_rate_limit',
          'msg': 'Request rate limit reached',
        }),
        429,
      );
    }
    if (refreshRejected && request.url.path.endsWith('/token')) {
      return http.Response(
        jsonEncode({
          'code': 400,
          'error_code': 'refresh_token_not_found',
          'msg': 'Invalid Refresh Token: Refresh Token Not Found',
        }),
        400,
      );
    }
    if (request.url.path.endsWith('/token')) {
      return http.Response(jsonEncode(_session('existant', apple: apple)), 200);
    }
    if (request.url.path.endsWith('/signup')) {
      return http.Response(
          jsonEncode(_session('anonyme-1', apple: apple)), 200);
    }
    if (request.url.path == '/functions/v1/delete-account') {
      final (status, body) = deleteResponse;
      return http.Response(jsonEncode(body), status,
          headers: {'content-type': 'application/json'});
    }
    return http.Response('', 204, request: request);
  });

  int get signUps =>
      requests.where((r) => r.url.path.endsWith('/signup')).length;

  int get refreshes =>
      requests.where((r) => r.url.path.endsWith('/token')).length;
}

/// Faux Sign in with Apple : code d'autorisation, ou annulation.
class _FakeAppleSignIn implements IdentitySignIn {
  int calls = 0;
  bool cancel = false;

  @override
  Future<IdTokenCredential?> request() async {
    calls++;
    if (cancel) return null;
    return const IdTokenCredential(
      provider: OAuthProvider.apple,
      idToken: 'jeton-apple',
      nonce: 'nonce-brut',
      authorizationCode: 'code-apple',
    );
  }
}

/// Stockage sécurisé en panne (Keychain verrouillé, Keystore défaillant).
class _BrokenStorage extends FlutterSecureStorage {
  const _BrokenStorage();

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) =>
      throw Exception('stockage sécurisé indisponible');
}

GoTrueClient _auth(_FakeServer server) => GoTrueClient(
      url: '$_url/auth/v1',
      headers: {'apikey': 'sb_publishable_test'},
      httpClient: server.client,
      autoRefreshToken: false,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AuthService', () {
    test('session existante : réutilisée, aucun sign-in', () async {
      final server = _FakeServer();
      final auth = _auth(server);
      await auth.setInitialSession(jsonEncode(_session('existant')));

      await AuthService(auth).ensureSignedIn();

      expect(server.signUps, 0);
      expect(auth.currentUser?.id, 'existant');
    });

    test('pas de session : connexion anonyme', () async {
      final server = _FakeServer();
      final auth = _auth(server);
      final service = AuthService(auth);

      await Future.wait([service.ensureSignedIn(), service.ensureSignedIn()]);

      expect(server.signUps, 1, reason: 'appels simultanés regroupés');
      expect(service.userId, 'anonyme-1');
      // Session obtenue : plus aucun appel ensuite.
      await service.ensureSignedIn();
      expect(server.signUps, 1);
    });

    test('hors ligne : pas de crash, mode local, nouvel essai plus tard',
        () async {
      final server = _FakeServer()..offline = true;
      final auth = _auth(server);
      final service = AuthService(auth, retryDelay: const Duration(hours: 1));

      await service.ensureSignedIn();
      expect(service.userId, isNull);
      expect(server.signUps, 1);

      // Retour au premier plan juste après : pas de nouvel appel (délai).
      await service.ensureSignedIn();
      expect(server.signUps, 1);
    });

    test('hors ligne puis réseau revenu : connexion au nouvel essai', () async {
      final server = _FakeServer()..offline = true;
      final service = AuthService(_auth(server), retryDelay: Duration.zero);

      await service.ensureSignedIn();
      expect(service.userId, isNull);

      server.offline = false;
      await service.ensureSignedIn();
      expect(service.userId, 'anonyme-1');
    });

    test('purge locale : déconnexion et stockage effacé, même hors ligne',
        () async {
      FlutterSecureStorage.setMockInitialValues({_key: 'session'});
      final storage = SecureSessionStorage(key: _key);
      final server = _FakeServer();
      final auth = _auth(server);
      await auth.setInitialSession(jsonEncode(_session('existant')));
      server.offline = true;

      await AuthService(auth, sessionStorage: storage).purgeLocalSession();

      expect(auth.currentSession, isNull);
      expect(await storage.hasAccessToken(), isFalse);
    });

    test('compte purgé côté serveur : nouveau compte anonyme', () async {
      final server = _FakeServer();
      final auth = _auth(server);
      await auth.setInitialSession(jsonEncode(_session('purgé')));
      final service = AuthService(auth)..start();
      addTearDown(service.dispose);
      server.refreshRejected = true;

      // Jeton de rafraîchissement refusé (utilisateur supprimé, T14).
      await expectLater(auth.refreshSession(), throwsA(isA<AuthException>()));
      await pumpEventQueue();

      expect(server.signUps, 1);
      expect(service.userId, 'anonyme-1');
    });

    test('limite de débit (429) : compte gardé, récupéré au nouvel essai',
        () async {
      FlutterSecureStorage.setMockInitialValues({});
      final storage = SecureSessionStorage(key: _key);
      final server = _FakeServer();
      final auth = _auth(server);
      await auth.setInitialSession(jsonEncode(_session('existant')));
      final service =
          AuthService(auth, sessionStorage: storage, retryDelay: Duration.zero)
            ..start();
      addTearDown(service.dispose);
      server.rateLimited = true;

      await expectLater(auth.refreshSession(), throwsA(isA<AuthException>()));
      await pumpEventQueue();

      expect(server.signUps, 0, reason: 'pas de nouveau compte sur un 429');
      expect(service.userId, isNull, reason: 'mode local en attendant');
      expect(await storage.accessToken(), contains('existant'),
          reason: 'session remise dans le stockage pour le prochain lancement');

      // Retour au premier plan, limite levée : même compte.
      server.rateLimited = false;
      await service.ensureSignedIn();
      expect(service.userId, 'existant');
      expect(server.signUps, 0);
    });

    test('429 puis nouvel essai trop tôt : pas d\'appel, compte gardé',
        () async {
      final server = _FakeServer();
      final auth = _auth(server);
      await auth.setInitialSession(jsonEncode(_session('existant')));
      final service = AuthService(auth, retryDelay: const Duration(hours: 1))
        ..start();
      addTearDown(service.dispose);
      server.rateLimited = true;

      await expectLater(auth.refreshSession(), throwsA(isA<AuthException>()));
      await pumpEventQueue();
      final refreshes = server.refreshes;

      await service.ensureSignedIn();
      expect(server.refreshes, refreshes, reason: 'délai entre deux essais');
      expect(server.signUps, 0);
    });

    test('session perdue avant le démarrage du service : retentée', () async {
      final server = _FakeServer();
      final auth = _auth(server);
      final restored = Session.fromJson(_session('existant'))!;

      final service = AuthService(auth, initialSession: restored)..start();
      addTearDown(service.dispose);
      await pumpEventQueue();

      expect(service.userId, 'existant');
      expect(server.signUps, 0);
    });

    test('session perdue avant le démarrage, compte purgé : nouveau compte',
        () async {
      final server = _FakeServer()..refreshRejected = true;
      final auth = _auth(server);
      final restored = Session.fromJson(_session('purgé'))!;

      final service = AuthService(auth, initialSession: restored)..start();
      addTearDown(service.dispose);
      await pumpEventQueue();

      expect(service.userId, 'anonyme-1');
      expect(server.signUps, 1);
    });

    test('suppression en cours : refresh refusé, pas de nouveau compte',
        () async {
      final server = _FakeServer();
      final auth = _auth(server);
      await auth.setInitialSession(jsonEncode(_session('supprimé')));
      final service = AuthService(auth)..start();
      addTearDown(service.dispose);
      server.refreshRejected = true;

      service.suspendAutoSignIn();
      await expectLater(auth.refreshSession(), throwsA(isA<AuthException>()));
      await pumpEventQueue();
      expect(server.signUps, 0);

      // Purge locale terminée : la reconnexion automatique est rétablie.
      await service.purgeLocalSession();
      await service.ensureSignedIn();
      expect(server.signUps, 1);
    });

    test('déconnexion volontaire : pas de nouveau compte automatique',
        () async {
      final server = _FakeServer();
      final auth = _auth(server);
      await auth.setInitialSession(jsonEncode(_session('existant')));
      final service = AuthService(auth)..start();
      addTearDown(service.dispose);

      await service.purgeLocalSession();
      await pumpEventQueue();

      expect(server.signUps, 0);
    });

    test('purge locale : file des quiz en attente vidée', () async {
      SharedPreferences.setMockInitialValues({});
      final queue =
          PendingQuizRepository(await SharedPreferences.getInstance());
      await queue.add(QuizSubmission(
        id: 'quiz-1',
        userId: 'existant',
        playedAt: DateTime.utc(2026, 11, 26),
      ));
      final server = _FakeServer();
      final auth = _auth(server);
      await auth.setInitialSession(jsonEncode(_session('existant')));

      await AuthService(auth, clearLocalData: queue.clear).purgeLocalSession();

      expect(queue.isEmpty, isTrue);
    });
  });

  group('SecureSessionStorage', () {
    test('clé identique à celle de supabase_flutter', () {
      expect(SecureSessionStorage.sessionKeyFor(_url), _key);
    });

    test('lit, écrit et efface la session', () async {
      FlutterSecureStorage.setMockInitialValues({});
      final storage = SecureSessionStorage(key: _key);
      expect(await storage.hasAccessToken(), isFalse);

      await storage.persistSession('session');
      expect(await storage.accessToken(), 'session');

      await storage.removePersistedSession();
      expect(await storage.hasAccessToken(), isFalse);
    });

    test('migration : session SharedPreferences déplacée puis effacée',
        () async {
      SharedPreferences.setMockInitialValues({_key: 'ancienne', 'xp': 120});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = SecureSessionStorage(key: _key);

      await storage.initialize();

      expect(await storage.accessToken(), 'ancienne');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(_key), isFalse);
      expect(prefs.getInt('xp'), 120, reason: 'progression intacte');
    });

    test('lecture en erreur : l’erreur remonte, pas de session vide', () async {
      final storage =
          SecureSessionStorage(key: _key, storage: const _BrokenStorage());

      await expectLater(storage.accessToken(), throwsA(isA<Exception>()));
      await expectLater(storage.hasAccessToken(), throwsA(isA<Exception>()));
    });

    test('lecture en erreur : mode local (aucun client, donc aucun /signup)',
        () async {
      SharedPreferences.setMockInitialValues({});
      final client = await initBackend(
        const BackendConfig(url: _url, publishableKey: 'sb_publishable_test'),
        sessionStorage:
            SecureSessionStorage(key: _key, storage: const _BrokenStorage()),
      );

      expect(client, isNull);
    });

    test('migration : session sécurisée déjà présente conservée', () async {
      SharedPreferences.setMockInitialValues({_key: 'ancienne'});
      FlutterSecureStorage.setMockInitialValues({_key: 'actuelle'});
      final storage = SecureSessionStorage(key: _key);

      await storage.initialize();

      expect(await storage.accessToken(), 'actuelle');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(_key), isFalse);
    });
  });

  group('providers', () {
    test('mode local : aucun service, aucun utilisateur', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(container.read(authServiceProvider), isNull);
      expect(await container.read(authUserProvider.future), isNull);
      expect(container.read(authUserIdProvider), isNull);
    });

    test('client configuré : connexion lancée, id exposé', () async {
      final server = _FakeServer();
      final client = SupabaseClient(
        _url,
        'sb_publishable_test',
        httpClient: server.client,
        authOptions: const AuthClientOptions(autoRefreshToken: false),
      );
      addTearDown(client.dispose);
      final container = ProviderContainer(
        overrides: [supabaseClientProvider.overrideWithValue(client)],
      );
      addTearDown(container.dispose);
      container.listen(authUserIdProvider, (_, __) {});

      final service = container.read(authServiceProvider)!;
      await service.ensureSignedIn();
      await pumpEventQueue();

      expect(server.signUps, 1);
      expect(container.read(authUserIdProvider), 'anonyme-1');
    });
  });

  group('suppression de compte', () {
    late _FakeAppleSignIn appleSignIn;

    Future<(ProviderContainer, SupabaseClient, _FakeServer)> setUp(
        {bool apple = false}) async {
      SharedPreferences.setMockInitialValues(
          {'progress_v1': '{"onboardingDone":true,"totalXp":50}'});
      final prefs = await SharedPreferences.getInstance();
      final server = _FakeServer()..apple = apple;
      appleSignIn = _FakeAppleSignIn();
      final client = SupabaseClient(
        _url,
        'sb_publishable_test',
        httpClient: server.client,
        authOptions: const AuthClientOptions(autoRefreshToken: false),
      );
      addTearDown(client.dispose);
      final container = ProviderContainer(overrides: [
        supabaseClientProvider.overrideWithValue(client),
        sharedPreferencesProvider.overrideWithValue(prefs),
        appleSignInProvider.overrideWithValue(appleSignIn),
      ]);
      addTearDown(container.dispose);
      await container.read(authServiceProvider)!.ensureSignedIn();
      return (container, client, server);
    }

    List<http.Request> deleteRequests(_FakeServer server) => [
          for (final r in server.requests)
            if (r.url.path == '/functions/v1/delete-account') r
        ];

    test('delete-account appelée, puis session et progression effacées',
        () async {
      final (container, client, server) = await setUp();
      await container.read(accountDeletionProvider).deleteAccount();

      final paths = [for (final r in server.requests) r.url.path];
      expect(
          paths,
          containsAllInOrder(
              ['/functions/v1/delete-account', '/auth/v1/logout']));
      final call = deleteRequests(server).single;
      expect(call.headers['authorization'], 'Bearer $_jwt');
      expect(jsonDecode(call.body), isEmpty, reason: 'pas de code Apple');
      expect(appleSignIn.calls, 0);
      expect(client.auth.currentSession, isNull);
      final progress = container.read(progressControllerProvider);
      expect(progress.totalXp, 0);
      expect(progress.onboardingDone, isFalse);
    });

    test('compte Apple : connexion Apple redemandée, code envoyé', () async {
      final (container, client, server) = await setUp(apple: true);
      await container.read(accountDeletionProvider).deleteAccount();

      expect(appleSignIn.calls, 1);
      expect(jsonDecode(deleteRequests(server).single.body),
          {'appleAuthorizationCode': 'code-apple'});
      expect(client.auth.currentSession, isNull);
      expect(container.read(progressControllerProvider).totalXp, 0);
    });

    test('compte Apple, connexion annulée : rien supprimé', () async {
      final (container, client, server) = await setUp(apple: true);
      appleSignIn.cancel = true;
      await expectLater(container.read(accountDeletionProvider).deleteAccount(),
          throwsA(isA<AccountDeletionCancelled>()));

      expect(deleteRequests(server), isEmpty);
      expect(client.auth.currentSession, isNotNull);
      expect(container.read(progressControllerProvider).totalXp, 50);
    });

    test('compte Apple, autre identifiant Apple : erreur dédiée', () async {
      final (container, client, server) = await setUp(apple: true);
      server.deleteResponse = (403, {'error': 'apple_mismatch'});
      await expectLater(container.read(accountDeletionProvider).deleteAccount(),
          throwsA(isA<AccountDeletionAppleMismatch>()));

      expect(client.auth.currentSession, isNotNull);
      expect(container.read(progressControllerProvider).totalXp, 50);
    });

    test('erreur serveur : rien effacé en local', () async {
      final (container, client, server) = await setUp();
      server.deleteResponse = (502, {'error': 'retry'});
      await expectLater(container.read(accountDeletionProvider).deleteAccount(),
          throwsA(isA<FunctionException>()));

      expect(client.auth.currentSession, isNotNull);
      expect(container.read(progressControllerProvider).totalXp, 50);
    });

    test('hors ligne : erreur, rien effacé en local', () async {
      final (container, client, server) = await setUp();
      server.offline = true;
      await expectLater(container.read(accountDeletionProvider).deleteAccount(),
          throwsA(anything));

      expect(client.auth.currentSession, isNotNull);
      expect(container.read(progressControllerProvider).totalXp, 50);
    });

    // Session refusée en 429 : le compte attend d'être récupéré.
    Future<void> rateLimit(SupabaseClient client, _FakeServer server) async {
      server.rateLimited = true;
      await expectLater(
          client.auth.refreshSession(), throwsA(isA<AuthException>()));
      await pumpEventQueue();
    }

    int deleteCalls(_FakeServer server) => deleteRequests(server).length;

    test('429 : acheteur « sans pub », pubs toujours coupées', () async {
      final (container, client, server) = await setUp();
      container.listen(adsRemovedProvider, (_, __) {});
      await pumpEventQueue();
      final userId = container.read(authUserIdProvider)!;
      await container
          .read(serverAdsRemovedProvider.notifier)
          .record(userId, true);
      expect(container.read(adsRemovedProvider), isTrue);

      await rateLimit(client, server);
      expect(container.read(authUserIdProvider), isNull);
      expect(container.read(adsRemovedProvider), isTrue,
          reason: 'droit en cache gardé, session en attente');

      // Suppression (limite levée) : droit effacé, pubs de retour.
      server.rateLimited = false;
      await container.read(accountDeletionProvider).deleteAccount();
      expect(container.read(adsRemovedProvider), isFalse);
    });

    test('429 puis suppression, limite toujours là : erreur, rien effacé',
        () async {
      final (container, client, server) = await setUp();
      await rateLimit(client, server);
      expect(container.read(authServiceProvider)!.hasPendingRecovery, isTrue);

      await expectLater(container.read(accountDeletionProvider).deleteAccount(),
          throwsA(isA<AccountDeletionRetryLater>()));

      expect(deleteCalls(server), 0);
      expect(container.read(progressControllerProvider).totalXp, 50,
          reason: 'progression locale gardée');
      expect(server.signUps, 1, reason: 'aucun nouveau compte');
      expect(container.read(authServiceProvider)!.hasPendingRecovery, isTrue);
    });

    test('429 puis suppression, limite levée : compte récupéré et supprimé',
        () async {
      final (container, client, server) = await setUp();
      await rateLimit(client, server);
      server.rateLimited = false;

      await container.read(accountDeletionProvider).deleteAccount();

      expect(deleteCalls(server), 1);
      expect(container.read(progressControllerProvider).totalXp, 0);
    });

    test('429 puis suppression, compte introuvable : rien à supprimer',
        () async {
      final (container, client, server) = await setUp();
      await rateLimit(client, server);
      server
        ..rateLimited = false
        ..refreshRejected = true;

      await container.read(accountDeletionProvider).deleteAccount();

      expect(deleteCalls(server), 0);
      expect(server.signUps, 1, reason: 'pas de compte créé pendant');
      expect(container.read(progressControllerProvider).totalXp, 0);
    });
  });
}
