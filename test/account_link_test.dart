import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quizzeo/backend/account_link.dart';
import 'package:quizzeo/purchases/no_ads_controller.dart';
import 'package:quizzeo/backend/auth_service.dart';
import 'package:quizzeo/backend/identity_sign_in.dart';
import 'package:quizzeo/backend/supabase_provider.dart';
import 'package:quizzeo/data/pending_quiz_repository.dart';
import 'package:quizzeo/data/progress_repository.dart';
import 'package:quizzeo/engagement/progress_controller.dart';
import 'package:quizzeo/models/player_progress.dart';
import 'package:quizzeo/models/quiz_submission.dart';
import 'package:quizzeo/models/streak.dart';
import 'package:quizzeo/screens/account_link_section.dart';
import 'package:quizzeo/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _url = 'https://exemple.supabase.co';

/// Jeton factice (pas de signature vérifiée côté client), expire en 2100.
final _jwt = [
  base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}')),
  base64Url.encode(utf8.encode('{"exp":4102444800,"sub":"u"}')),
  'sig',
].join('.').replaceAll('=', '');

Map<String, dynamic> _session(String userId,
        {bool apple = false, String? provider}) =>
    _sessionFor(userId, apple ? 'apple' : provider);

Map<String, dynamic> _sessionFor(String userId, String? provider) => {
      'access_token': _jwt,
      'expires_in': 3600,
      'refresh_token': 'refresh-$userId',
      'token_type': 'bearer',
      'user': {
        'id': userId,
        'aud': 'authenticated',
        'app_metadata': {
          'providers': [if (provider != null) provider],
        },
        'user_metadata': <String, dynamic>{},
        'created_at': '2026-11-26T00:00:00Z',
        'is_anonymous': provider == null,
        'identities': [
          if (provider != null)
            {
              'id': '$provider-sub',
              'user_id': userId,
              'provider': provider,
              'identity_id': 'identite-1',
            },
        ],
      },
    };

/// Faux serveur GoTrue : connexion anonyme, liaison et connexion par jeton
/// d'identité (`grant_type=id_token`).
class _FakeServer {
  final requests = <http.Request>[];
  bool offline = false;

  /// L'identité Apple appartient déjà à `apple-existant`.
  bool identityTaken = false;

  /// Connexion au compte existant refusée (jeton expiré).
  bool signInRejected = false;

  late final client = MockClient((request) async {
    requests.add(request);
    if (offline) throw const SocketException('hors ligne');
    final path = request.url.path;
    if (path.endsWith('/signup')) {
      return http.Response(jsonEncode(_session('anonyme-1')), 200);
    }
    if (path.endsWith('/token') &&
        request.url.queryParameters['grant_type'] == 'id_token') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (body['link_identity'] == true) {
        if (identityTaken) {
          return http.Response(
            jsonEncode({
              'code': 422,
              'error_code': 'identity_already_exists',
              'msg': 'Identity is already linked to another user',
            }),
            422,
          );
        }
        return http.Response(
            jsonEncode(
                _session('anonyme-1', provider: body['provider'] as String)),
            200);
      }
      if (signInRejected) {
        return http.Response(
          jsonEncode({
            'code': 400,
            'error_code': 'bad_jwt',
            'msg': 'Bad ID token',
          }),
          400,
        );
      }
      return http.Response(
          jsonEncode(_session('${body['provider']}-existant',
              provider: body['provider'] as String)),
          200);
    }
    return http.Response('{}', 200, request: request);
  });

  List<Map<String, dynamic>> get idTokenBodies => [
        for (final r in requests)
          if (r.url.queryParameters['grant_type'] == 'id_token')
            jsonDecode(r.body) as Map<String, dynamic>,
      ];
}

/// Faux Sign in with Apple : renvoie un jeton, annule ou échoue.
class _FakeAppleSignIn implements IdentitySignIn {
  int calls = 0;
  bool cancel = false;
  Object? error;

  @override
  Future<IdTokenCredential?> request() async {
    calls++;
    if (error != null) throw error!;
    if (cancel) return null;
    return const IdTokenCredential(
      provider: OAuthProvider.apple,
      idToken: 'jeton-apple',
      nonce: 'nonce-brut',
    );
  }
}

/// Faux Google : jeton d'identité, ou annulation.
class _FakeGoogleSignIn implements IdentitySignIn {
  int calls = 0;
  bool cancel = false;

  @override
  Future<IdTokenCredential?> request() async {
    calls++;
    if (cancel) return null;
    return const IdTokenCredential(
      provider: OAuthProvider.google,
      idToken: 'jeton-google',
      nonce: 'nonce-brut',
    );
  }
}

GoTrueClient _auth(_FakeServer server) => GoTrueClient(
      url: '$_url/auth/v1',
      headers: {'apikey': 'sb_publishable_test'},
      httpClient: server.client,
      autoRefreshToken: false,
    );

void main() {
  group('AppleSignIn', () {
    test('SHA-256 du nonce envoyé à Apple, nonce brut renvoyé', () async {
      String? sent;
      final signIn = AppleSignIn(
        nonceGenerator: () => 'abc',
        requestCredential: ({required hashedNonce}) async {
          sent = hashedNonce;
          return const AuthorizationCredentialAppleID(
            userIdentifier: 'u',
            givenName: null,
            familyName: null,
            authorizationCode: 'code',
            email: null,
            identityToken: 'jeton',
            state: null,
          );
        },
      );
      final credential = await signIn.request();

      expect(sent,
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
      expect(credential!.nonce, 'abc');
      expect(credential.idToken, 'jeton');
      expect(credential.provider, OAuthProvider.apple);
      expect(credential.toString(), isNot(contains('jeton')));
    });

    test('nonce par défaut : aléatoire, différent à chaque demande', () async {
      final nonces = <String>[];
      final signIn = AppleSignIn(
        requestCredential: ({required hashedNonce}) async =>
            const AuthorizationCredentialAppleID(
          userIdentifier: 'u',
          givenName: null,
          familyName: null,
          authorizationCode: 'code',
          email: null,
          identityToken: 'jeton',
          state: null,
        ),
      );
      for (var i = 0; i < 2; i++) {
        nonces.add((await signIn.request())!.nonce!);
      }
      expect(nonces[0], isNot(nonces[1]));
      expect(nonces[0].length, greaterThanOrEqualTo(32));
    });

    test('annulation : null, sans erreur', () async {
      final signIn = AppleSignIn(
        requestCredential: ({required hashedNonce}) async =>
            throw const SignInWithAppleAuthorizationException(
                code: AuthorizationErrorCode.canceled, message: 'annulé'),
      );
      expect(await signIn.request(), isNull);
    });

    test('autre erreur Apple : remontée', () async {
      final signIn = AppleSignIn(
        requestCredential: ({required hashedNonce}) async =>
            throw const SignInWithAppleAuthorizationException(
                code: AuthorizationErrorCode.failed, message: 'échec'),
      );
      expect(signIn.request(),
          throwsA(isA<SignInWithAppleAuthorizationException>()));
    });
  });

  group('AccountLink', () {
    late _FakeServer server;
    late GoTrueClient auth;
    late int switched;
    late List<int> clearedAt;

    AccountLink link() => AccountLink(
          auth,
          ensureSignedIn: () async {
            if (auth.currentSession != null) return;
            try {
              await auth.signInAnonymously();
            } catch (_) {}
          },
          onAccountSwitched: () async => switched++,
          beforeSwitch: () async => clearedAt.add(server.idTokenBodies.length),
        );

    setUp(() async {
      server = _FakeServer();
      auth = _auth(server);
      switched = 0;
      clearedAt = [];
      await auth.signInAnonymously();
    });

    test('liaison : même compte, jeton et nonce brut envoyés', () async {
      final outcome = await link().link(_FakeAppleSignIn());

      expect(outcome, isA<LinkDone>());
      expect(auth.currentUser!.id, 'anonyme-1', reason: 'UUID inchangé');
      expect(linkedProviders(auth.currentUser), contains('apple'));
      final body = server.idTokenBodies.single;
      expect(body['provider'], 'apple');
      expect(body['id_token'], 'jeton-apple');
      expect(body['nonce'], 'nonce-brut');
      expect(body['link_identity'], isTrue);
      final request = server.requests.last;
      expect(request.headers['Authorization'], 'Bearer $_jwt',
          reason: 'liaison faite sur le compte anonyme courant');
      expect(switched, 0);
    });

    test('Google : liaison sur le même compte', () async {
      final outcome = await link().link(_FakeGoogleSignIn());

      expect(outcome, isA<LinkDone>());
      expect(auth.currentUser!.id, 'anonyme-1');
      expect(linkedIdentity(auth.currentUser), OAuthProvider.google);
      final body = server.idTokenBodies.single;
      expect(body['provider'], 'google');
      expect(body['id_token'], 'jeton-google');
      expect(body['nonce'], 'nonce-brut');
    });

    test('déjà lié : seconde liaison refusée, fournisseur non sollicité',
        () async {
      await link().link(_FakeAppleSignIn());
      final google = _FakeGoogleSignIn();
      await expectLater(
          link().link(google),
          throwsA(isA<AccountLinkException>()
              .having((e) => e.network, 'network', isFalse)));
      expect(google.calls, 0);
      expect(server.idTokenBodies, hasLength(1));
    });

    test('Google déjà lié à un autre compte : bascule', () async {
      server.identityTaken = true;
      final outcome = await link().link(_FakeGoogleSignIn());
      expect(outcome, isA<LinkConflict>());
      await link().switchTo((outcome as LinkConflict).credential);
      expect(auth.currentUser!.id, 'google-existant');
      expect(switched, 1);
    });

    test('annulation : rien envoyé, silencieux', () async {
      final apple = _FakeAppleSignIn()..cancel = true;
      expect(await link().link(apple), isA<LinkCancelled>());
      expect(server.idTokenBodies, isEmpty);
    });

    test('erreur Apple : échec non réseau', () async {
      final apple = _FakeAppleSignIn()
        ..error = const SignInWithAppleAuthorizationException(
            code: AuthorizationErrorCode.failed, message: 'échec');
      await expectLater(
          link().link(apple),
          throwsA(isA<AccountLinkException>()
              .having((e) => e.network, 'network', isFalse)));
    });

    test('hors ligne : échec réseau, compte gardé', () async {
      server.offline = true;
      await expectLater(
          link().link(_FakeAppleSignIn()),
          throwsA(isA<AccountLinkException>()
              .having((e) => e.network, 'network', isTrue)));
      expect(auth.currentUser!.id, 'anonyme-1');
    });

    test('sans session et hors ligne : échec réseau, Apple pas ouvert',
        () async {
      auth = _auth(server);
      server.offline = true;
      final apple = _FakeAppleSignIn();
      await expectLater(
          link().link(apple),
          throwsA(isA<AccountLinkException>()
              .having((e) => e.network, 'network', isTrue)));
      expect(apple.calls, 0);
    });

    test('identité déjà liée : conflit, rien changé avant confirmation',
        () async {
      server.identityTaken = true;
      final outcome = await link().link(_FakeAppleSignIn());

      expect(outcome, isA<LinkConflict>());
      expect(auth.currentUser!.id, 'anonyme-1');
      expect(switched, 0);
    });

    test('conflit puis confirmation : compte existant ouvert', () async {
      server.identityTaken = true;
      final l = link();
      final outcome = await l.link(_FakeAppleSignIn()) as LinkConflict;
      await l.switchTo(outcome.credential);

      expect(auth.currentUser!.id, 'apple-existant');
      final body = server.idTokenBodies.last;
      expect(body['link_identity'], isNull, reason: 'connexion, pas liaison');
      expect(body['nonce'], 'nonce-brut');
      expect(switched, 1);
      expect(clearedAt, [1], reason: 'files vidées avant signInWithIdToken');
    });

    test('bascule refusée : compte courant gardé, rien effacé', () async {
      server
        ..identityTaken = true
        ..signInRejected = true;
      final l = link();
      final outcome = await l.link(_FakeAppleSignIn()) as LinkConflict;
      await expectLater(
          l.switchTo(outcome.credential),
          throwsA(isA<AccountLinkException>()
              .having((e) => e.network, 'network', isFalse)));
      expect(auth.currentUser!.id, 'anonyme-1');
      expect(switched, 0);
    });
  });

  test('linkedProviders : identités et app_metadata', () {
    final anonymous =
        User.fromJson(_session('a')['user'] as Map<String, dynamic>)!;
    final apple = User.fromJson(
        _session('b', apple: true)['user'] as Map<String, dynamic>)!;
    expect(linkedProviders(null), isEmpty);
    expect(linkedProviders(anonymous), isEmpty);
    expect(linkedProviders(apple), {'apple'});
    final google = User.fromJson(
        _session('c', provider: 'google')['user'] as Map<String, dynamic>)!;
    expect(linkedIdentity(null), isNull);
    expect(linkedIdentity(anonymous), isNull);
    expect(linkedIdentity(apple), OAuthProvider.apple);
    expect(linkedIdentity(google), OAuthProvider.google);
  });

  group('providers', () {
    late _FakeServer server;

    Future<ProviderContainer> container() async {
      SharedPreferences.setMockInitialValues({
        'progress_v1': jsonEncode(PlayerProgress(
          onboardingDone: true,
          dailyGoal: 3,
          reminderMinutes: 600,
          soundEnabled: false,
          totalXp: 450,
          streak: Streak(count: 5, lastPlayed: DateTime(2026, 12, 3)),
          quizzesDay: DateTime(2026, 12, 3),
          quizzesCount: 2,
          challengeDay: DateTime(2026, 12, 3),
          challengeScore: 8,
          challengeTotal: 10,
        ).toJson()),
      });
      final prefs = await SharedPreferences.getInstance();
      server = _FakeServer();
      final client = SupabaseClient(
        _url,
        'sb_publishable_test',
        httpClient: server.client,
        authOptions: const AuthClientOptions(autoRefreshToken: false),
      );
      addTearDown(client.dispose);
      final c = ProviderContainer(overrides: [
        supabaseClientProvider.overrideWithValue(client),
        sharedPreferencesProvider.overrideWithValue(prefs),
      ]);
      addTearDown(c.dispose);
      c.listen(appleLinkedProvider, (_, __) {});
      await c.read(authServiceProvider)!.ensureSignedIn();
      await pumpEventQueue();
      return c;
    }

    test('mode local : aucune liaison possible', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      expect(c.read(accountLinkProvider), isNull);
      expect(c.read(appleSignInSupportedProvider), isFalse);
    });

    test('Apple seulement sur iOS', () async {
      final c = await container();
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(c.refresh(appleSignInSupportedProvider), isFalse);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(c.refresh(appleSignInSupportedProvider), isTrue);
    });

    test('liaison : état « lié », progression intacte', () async {
      final c = await container();
      expect(c.read(appleLinkedProvider), isFalse);

      await c.read(accountLinkProvider)!.link(_FakeAppleSignIn());
      await pumpEventQueue();

      expect(c.read(appleLinkedProvider), isTrue);
      expect(c.read(authUserIdProvider), 'anonyme-1');
      expect(c.read(progressControllerProvider).totalXp, 450);
    });

    test(
        'bascule : progression et files du compte quitté effacées, '
        'réglages gardés', () async {
      final c = await container();
      server.identityTaken = true;
      await c.read(pendingQuizRepositoryProvider).add(QuizSubmission(
            id: 'quiz-1',
            userId: 'anonyme-1',
            playedAt: DateTime(2026, 12, 3),
          ));
      final l = c.read(accountLinkProvider)!;
      final outcome = await l.link(_FakeAppleSignIn()) as LinkConflict;
      await l.switchTo(outcome.credential);
      await pumpEventQueue();

      expect(c.read(authUserIdProvider), 'apple-existant');
      expect(c.read(appleLinkedProvider), isTrue);
      final p = c.read(progressControllerProvider);
      expect(p.totalXp, 0);
      expect(p.streak.count, 0);
      expect(p.quizzesCount, 0);
      expect(p.onboardingDone, isTrue);
      expect(p.dailyGoal, 3);
      expect(p.reminderMinutes, 600);
      expect(p.soundEnabled, isFalse);
      expect(p.challengeDay, DateTime(2026, 12, 3),
          reason: 'défi non rejouable sur l\'appareil');
      expect(p.challengeTotal, 0, reason: 'score du compte quitté masqué');
      expect(p.challengeScore, 0);
      expect(c.read(pendingQuizRepositoryProvider).isEmpty, isTrue);
    });

    test('bascule : droit « sans pub » du compte quitté oublié', () async {
      final c = await container();
      server.identityTaken = true;
      await c.read(serverAdsRemovedProvider.notifier).record('anonyme-1', true);
      expect(c.read(serverAdsRemovedProvider), isTrue);

      final l = c.read(accountLinkProvider)!;
      final outcome = await l.link(_FakeAppleSignIn()) as LinkConflict;
      await l.switchTo(outcome.credential);
      await pumpEventQueue();

      expect(c.read(authUserIdProvider), 'apple-existant');
      expect(c.read(serverAdsRemovedProvider), isFalse);
      expect(
          c
              .read(sharedPreferencesProvider)
              .getString(ServerAdsRemoved.storageKey),
          isNull,
          reason: 'pas de droit gardé si la session du nouveau compte tombe');
    });
  });

  group('écran Profil', () {
    late _FakeServer server;
    late _FakeAppleSignIn apple;

    late _FakeGoogleSignIn google;

    Future<void> pump(WidgetTester tester,
        {bool supported = true, bool googleSupported = false}) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      server = _FakeServer();
      apple = _FakeAppleSignIn();
      google = _FakeGoogleSignIn();
      final auth = _auth(server);
      await tester.runAsync(auth.signInAnonymously);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          appleSignInProvider.overrideWithValue(apple),
          appleSignInSupportedProvider.overrideWithValue(supported),
          googleSignInProvider.overrideWithValue(google),
          googleSignInSupportedProvider.overrideWithValue(googleSupported),
          accountLinkProvider.overrideWithValue(AccountLink(
            auth,
            ensureSignedIn: () async {},
            onAccountSwitched: () async {},
          )),
          authUserProvider.overrideWith((ref) async* {
            yield auth.currentUser;
            yield* auth.onAuthStateChange.map((s) => s.session?.user);
          }),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: const Scaffold(body: AccountLinkSection()),
        ),
      ));
      await tester.pump();
    }

    Future<void> tapApple(WidgetTester tester) async {
      await tester.tap(find.byType(SignInWithAppleButton));
      // Réponses du faux serveur (MockClient) hors de l'horloge simulée.
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
    }

    testWidgets('hors iOS : section masquée', (tester) async {
      await pump(tester, supported: false);
      expect(find.text('Sauvegarder ma progression'), findsNothing);
      expect(find.byType(SignInWithAppleButton), findsNothing);
    });

    testWidgets('Android : Google seul', (tester) async {
      await pump(tester, supported: false, googleSupported: true);
      expect(find.text('Continuer avec Google'), findsOneWidget);
      expect(find.byType(SignInWithAppleButton), findsNothing);
    });

    testWidgets('iOS : Apple et Google', (tester) async {
      await pump(tester, googleSupported: true);
      expect(find.text('Continuer avec Apple'), findsOneWidget);
      expect(find.text('Continuer avec Google'), findsOneWidget);
    });

    testWidgets('liaison Google : état lié, plus aucun bouton', (tester) async {
      await pump(tester, googleSupported: true);
      await tester.tap(find.text('Continuer avec Google'));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();

      expect(google.calls, 1);
      expect(find.text('Liée à ton compte Google'), findsOneWidget);
      expect(find.text('Progression sauvegardée avec ton compte Google.'),
          findsOneWidget);
      expect(find.text('Continuer avec Google'), findsNothing);
      expect(find.byType(SignInWithAppleButton), findsNothing);
    });

    testWidgets('conflit Google : titre adapté', (tester) async {
      await pump(tester, supported: false, googleSupported: true);
      server.identityTaken = true;
      await tester.tap(find.text('Continuer avec Google'));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(
          find.text('Ce compte Google a déjà une progression'), findsOneWidget);
    });

    testWidgets('iOS : bouton Apple officiel', (tester) async {
      await pump(tester);
      expect(find.text('Sauvegarder ma progression'), findsOneWidget);
      expect(find.text('Continuer avec Apple'), findsOneWidget);
    });

    testWidgets('liaison réussie : état lié, sans e-mail', (tester) async {
      await pump(tester);
      await tapApple(tester);

      expect(find.text('Progression sauvegardée'), findsOneWidget);
      expect(find.text('Liée à ton compte Apple'), findsOneWidget);
      expect(find.byType(SignInWithAppleButton), findsNothing);
    });

    testWidgets('annulation : aucun message', (tester) async {
      await pump(tester);
      apple.cancel = true;
      await tapApple(tester);

      expect(find.byType(SnackBar), findsNothing);
      expect(find.byType(SignInWithAppleButton), findsOneWidget);
    });

    testWidgets('hors ligne : message court', (tester) async {
      await pump(tester);
      server.offline = true;
      await tapApple(tester);

      expect(find.textContaining('Vérifie ta connexion'), findsOneWidget);
    });

    testWidgets('conflit : confirmation obligatoire, Annuler ne change rien',
        (tester) async {
      await pump(tester);
      server.identityTaken = true;
      await tapApple(tester);

      expect(
          find.text('Ce compte Apple a déjà une progression'), findsOneWidget);
      expect(find.textContaining('sera remplacée'), findsOneWidget);
      await tester.tap(find.text('Annuler'));
      await tester.pumpAndSettle();

      expect(server.idTokenBodies, hasLength(1), reason: 'liaison seulement');
      expect(find.byType(SignInWithAppleButton), findsOneWidget);
    });

    testWidgets('conflit puis « Récupérer » : compte existant ouvert',
        (tester) async {
      await pump(tester);
      server.identityTaken = true;
      await tapApple(tester);
      await tester.tap(find.text('Récupérer'));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();

      expect(server.idTokenBodies, hasLength(2));
      expect(find.text('Progression récupérée.'), findsOneWidget);
      expect(find.text('Progression sauvegardée'), findsOneWidget);
    });
  });
}
