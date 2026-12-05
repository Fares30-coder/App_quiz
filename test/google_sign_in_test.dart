import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:quizzeo/backend/identity_sign_in.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Faux `google_sign_in` : enregistre l'initialisation, renvoie un jeton.
class _FakeApi implements GoogleSignInApi {
  final inits = <Map<String, String?>>[];
  int authCalls = 0;
  Object? initError;
  Object? authError;
  String? idToken = 'jeton-google';

  @override
  Future<void> initialize(
      {String? clientId, String? serverClientId, String? nonce}) async {
    inits.add({'clientId': clientId, 'server': serverClientId, 'nonce': nonce});
    final e = initError;
    if (e != null) throw e;
  }

  @override
  Future<String?> authenticate() async {
    authCalls++;
    final e = authError;
    if (e != null) throw e;
    return idToken;
  }
}

const _ids = GoogleClientIds(
  web: 'web-123.apps.googleusercontent.com',
  ios: 'ios-456.apps.googleusercontent.com',
);

void main() {
  late _FakeApi api;
  var nonces = 0;

  GoogleIdentitySignIn signIn(TargetPlatform platform) => GoogleIdentitySignIn(
        clientIds: _ids,
        platform: platform,
        api: api,
        nonceGenerator: () => 'nonce-${++nonces}',
      );

  setUp(() {
    api = _FakeApi();
    nonces = 0;
  });

  test('Android : client Web seul, SHA-256 du nonce à Google, brut à Supabase',
      () async {
    final credential = await signIn(TargetPlatform.android).request();

    expect(api.inits.single, {
      'clientId': null,
      'server': _ids.web,
      'nonce': sha256OfNonce('nonce-1'),
    });
    expect(credential!.provider, OAuthProvider.google);
    expect(credential.idToken, 'jeton-google');
    expect(credential.nonce, 'nonce-1');
    expect(credential.accessToken, isNull);
  });

  test('iOS : client iOS en plus', () async {
    await signIn(TargetPlatform.iOS).request();
    expect(api.inits.single['clientId'], _ids.ios);
    expect(api.inits.single['server'], _ids.web);
  });

  test('initialisé une seule fois, même nonce pour le lancement', () async {
    final s = signIn(TargetPlatform.android);
    final a = await s.request();
    final b = await s.request();
    expect(api.inits, hasLength(1));
    expect(api.authCalls, 2);
    expect(a!.nonce, b!.nonce);
  });

  test('échec d\'initialisation : nouvel essai à la demande suivante',
      () async {
    final s = signIn(TargetPlatform.android);
    api.initError = const GoogleSignInException(
        code: GoogleSignInExceptionCode.clientConfigurationError);
    await expectLater(s.request(), throwsA(isA<GoogleSignInException>()));
    api.initError = null;
    expect(await s.request(), isNotNull);
    expect(api.inits, hasLength(2));
  });

  test('annulation : null, sans erreur', () async {
    api.authError =
        const GoogleSignInException(code: GoogleSignInExceptionCode.canceled);
    expect(await signIn(TargetPlatform.android).request(), isNull);
  });

  test('autre erreur ou jeton absent : erreur', () async {
    api.authError = const GoogleSignInException(
        code: GoogleSignInExceptionCode.interrupted);
    await expectLater(signIn(TargetPlatform.android).request(),
        throwsA(isA<GoogleSignInException>()));
    api
      ..authError = null
      ..idToken = null;
    await expectLater(signIn(TargetPlatform.android).request(),
        throwsA(isA<GoogleSignInException>()));
  });

  test('GoogleClientIds : identifiants requis selon la plateforme', () {
    expect(_ids.supports(TargetPlatform.android), isTrue);
    expect(_ids.supports(TargetPlatform.iOS), isTrue);
    expect(_ids.supports(TargetPlatform.macOS), isFalse);
    const webOnly =
        GoogleClientIds(web: 'w.apps.googleusercontent.com', ios: '');
    expect(webOnly.supports(TargetPlatform.android), isTrue);
    expect(webOnly.supports(TargetPlatform.iOS), isFalse);
    const empty = GoogleClientIds(web: '', ios: '');
    expect(empty.supports(TargetPlatform.android), isFalse);
    const example = GoogleClientIds(
        web: 'remplacer-web.apps.googleusercontent.com',
        ios: 'remplacer-ios.apps.googleusercontent.com');
    expect(example.supports(TargetPlatform.android), isFalse,
        reason: 'valeur de config/dev.example.json');
  });
}
