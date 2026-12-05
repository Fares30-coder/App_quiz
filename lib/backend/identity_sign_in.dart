import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'supabase_provider.dart';

/// Jeton d'identité obtenu d'un fournisseur (Apple, plus tard Google), à
/// passer à Supabase (`linkIdentityWithIdToken` / `signInWithIdToken`).
/// Jamais journalisé.
class IdTokenCredential {
  const IdTokenCredential({
    required this.provider,
    required this.idToken,
    this.nonce,
    this.accessToken,
    this.authorizationCode,
  });

  final OAuthProvider provider;
  final String idToken;

  /// Nonce **brut** : Supabase le hache et le compare à celui signé dans
  /// [idToken].
  final String? nonce;

  /// Inutilisé : Supabase accepte le jeton d'identité Google seul.
  final String? accessToken;

  /// Apple seulement : code d'autorisation (5 min, usage unique), envoyé à
  /// l'Edge Function `delete-account` pour révoquer le jeton Apple (T13).
  /// Jamais stocké.
  final String? authorizationCode;

  @override
  String toString() => 'IdTokenCredential(${provider.name})';
}

/// Connexion native auprès d'un fournisseur d'identité ([AppleSignIn],
/// [GoogleIdentitySignIn]). Un faux la remplace dans les tests.
abstract class IdentitySignIn {
  /// Ouvre la feuille du fournisseur. `null` si le joueur annule.
  /// Lève une erreur en cas d'échec (réseau, fournisseur indisponible…).
  Future<IdTokenCredential?> request();
}

/// Fonction de `sign_in_with_apple`, remplaçable dans les tests.
typedef AppleCredentialRequest = Future<AuthorizationCredentialAppleID>
    Function({required String hashedNonce});

Future<AuthorizationCredentialAppleID> _requestAppleCredential(
        {required String hashedNonce}) =>
    SignInWithApple.getAppleIDCredential(
      // Aucune donnée demandée (ni e-mail, ni nom) : la politique de
      // confidentialité promet de ne pas en collecter. Côté Supabase, le
      // fournisseur Apple doit accepter les comptes sans e-mail.
      scopes: const [],
      nonce: hashedNonce,
    );

/// Hachage SHA-256 (hexadécimal) du nonce, envoyé à Apple.
String sha256OfNonce(String rawNonce) =>
    sha256.convert(utf8.encode(rawNonce)).toString();

/// Sign in with Apple natif (iOS seulement, voir [appleSignInSupportedProvider]).
///
/// Nonce aléatoire (générateur sécurisé) à chaque demande : son SHA-256 part
/// chez Apple, qui le signe dans le jeton ; le nonce brut part chez Supabase.
class AppleSignIn implements IdentitySignIn {
  AppleSignIn({
    AppleCredentialRequest? requestCredential,
    String Function()? nonceGenerator,
  })  : _requestCredential = requestCredential ?? _requestAppleCredential,
        _nonceGenerator = nonceGenerator ?? generateNonce;

  final AppleCredentialRequest _requestCredential;
  final String Function() _nonceGenerator;

  @override
  Future<IdTokenCredential?> request() async {
    final rawNonce = _nonceGenerator();
    final AuthorizationCredentialAppleID credential;
    try {
      credential =
          await _requestCredential(hashedNonce: sha256OfNonce(rawNonce));
    } on SignInWithAppleAuthorizationException catch (e) {
      // Feuille fermée par le joueur : rien à signaler.
      if (e.code == AuthorizationErrorCode.canceled) return null;
      rethrow;
    }
    final idToken = credential.identityToken;
    if (idToken == null) {
      throw const SignInWithAppleCredentialsException(
          message: 'jeton d\'identité absent');
    }
    return IdTokenCredential(
      provider: OAuthProvider.apple,
      idToken: idToken,
      nonce: rawNonce,
      authorizationCode: credential.authorizationCode,
    );
  }
}

final appleSignInProvider = Provider<IdentitySignIn>((ref) => AppleSignIn());

/// Bouton Apple affiché seulement sur iOS (D3 : pas d'Apple sur Android) et
/// avec le back-end (en mode local, rien à sauvegarder sur le serveur).
final appleSignInSupportedProvider = Provider<bool>((ref) =>
    defaultTargetPlatform == TargetPlatform.iOS &&
    ref.watch(backendAvailableProvider));

/// Identifiants OAuth Google (T12b), lus à la compilation
/// (`config/dev.json`). Ce ne sont pas des secrets (ils sont dans l'app).
/// - `GOOGLE_WEB_CLIENT_ID` : client « Application Web », audience du jeton
///   vérifiée par Supabase (Android et iOS) ;
/// - `GOOGLE_IOS_CLIENT_ID` : client iOS (son ID inversé va aussi dans
///   `ios/Flutter/GoogleSignIn.xcconfig`).
class GoogleClientIds {
  const GoogleClientIds({required this.web, required this.ios});

  const GoogleClientIds.fromEnvironment()
      : web = const String.fromEnvironment('GOOGLE_WEB_CLIENT_ID'),
        ios = const String.fromEnvironment('GOOGLE_IOS_CLIENT_ID');

  final String web;
  final String ios;

  /// ID plausible, jamais la valeur d'exemple de `config/dev.example.json`.
  static bool _valid(String id) =>
      id.trim().endsWith('.apps.googleusercontent.com') &&
      !id.startsWith('remplacer');

  /// Vrai si la plateforme a ce qu'il lui faut.
  bool supports(TargetPlatform platform) => switch (platform) {
        TargetPlatform.android => _valid(web),
        TargetPlatform.iOS => _valid(web) && _valid(ios),
        _ => false,
      };
}

final googleClientIdsProvider =
    Provider<GoogleClientIds>((ref) => const GoogleClientIds.fromEnvironment());

/// Fonctions de `google_sign_in`, remplaçables dans les tests.
abstract class GoogleSignInApi {
  Future<void> initialize(
      {String? clientId, String? serverClientId, String? nonce});

  /// Jeton d'identité du compte choisi. Lève [GoogleSignInException]
  /// (`canceled` si le joueur ferme la feuille).
  Future<String?> authenticate();
}

class _PluginGoogleSignInApi implements GoogleSignInApi {
  @override
  Future<void> initialize(
          {String? clientId, String? serverClientId, String? nonce}) =>
      GoogleSignIn.instance.initialize(
          clientId: clientId, serverClientId: serverClientId, nonce: nonce);

  /// Le SDK est déconnecté dès le jeton obtenu : Pigé n'en a besoin
  /// qu'une fois (rien de Google gardé sur le téléphone, et le choix du
  /// compte est redemandé la fois suivante).
  @override
  Future<String?> authenticate() async {
    try {
      final account = await GoogleSignIn.instance.authenticate();
      return account.authentication.idToken;
    } finally {
      unawaited(GoogleSignIn.instance.signOut().catchError((_) {}));
    }
  }
}

/// Connexion Google native (T12b) : Android (Credential Manager) et iOS.
///
/// `google_sign_in` ne s'initialise qu'une fois par lancement : le nonce
/// (aléatoire, générateur sécurisé) est donc tiré à la première demande et
/// sert pour toutes celles du même lancement ; son SHA-256 part chez Google,
/// le nonce brut chez Supabase. Aucune portée demandée en plus de
/// l'identité : Google transmet tout de même l'e-mail dans le jeton, que
/// Supabase enregistre (déclaré dans la politique de confidentialité).
class GoogleIdentitySignIn implements IdentitySignIn {
  GoogleIdentitySignIn({
    required GoogleClientIds clientIds,
    required TargetPlatform platform,
    GoogleSignInApi? api,
    String Function()? nonceGenerator,
  })  : _clientIds = clientIds,
        _platform = platform,
        _api = api ?? _PluginGoogleSignInApi(),
        _nonceGenerator = nonceGenerator ?? generateNonce;

  final GoogleClientIds _clientIds;
  final TargetPlatform _platform;
  final GoogleSignInApi _api;
  final String Function() _nonceGenerator;

  /// Nonce brut du lancement, une fois l'initialisation réussie.
  Future<String>? _ready;

  Future<String> _init() => _ready ??= () async {
        final rawNonce = _nonceGenerator();
        await _api.initialize(
          clientId: _platform == TargetPlatform.iOS ? _clientIds.ios : null,
          serverClientId: _clientIds.web,
          nonce: sha256OfNonce(rawNonce),
        );
        return rawNonce;
      }();

  @override
  Future<IdTokenCredential?> request() async {
    final String rawNonce;
    try {
      rawNonce = await _init();
    } catch (_) {
      _ready = null; // nouvel essai à la prochaine demande
      rethrow;
    }
    final String? idToken;
    try {
      idToken = await _api.authenticate();
    } on GoogleSignInException catch (e) {
      // Feuille fermée par le joueur : rien à signaler.
      if (e.code == GoogleSignInExceptionCode.canceled) return null;
      rethrow;
    }
    if (idToken == null) {
      throw const GoogleSignInException(
          code: GoogleSignInExceptionCode.unknownError,
          description: 'jeton d\'identité absent');
    }
    return IdTokenCredential(
      provider: OAuthProvider.google,
      idToken: idToken,
      nonce: rawNonce,
    );
  }
}

final googleSignInProvider = Provider<IdentitySignIn>((ref) =>
    GoogleIdentitySignIn(
      clientIds: ref.watch(googleClientIdsProvider),
      platform: defaultTargetPlatform,
    ));

/// Bouton Google (D3 : iOS et Android) : back-end présent et identifiants
/// OAuth fournis à la compilation.
final googleSignInSupportedProvider = Provider<bool>((ref) =>
    ref.watch(backendAvailableProvider) &&
    ref.watch(googleClientIdsProvider).supports(defaultTargetPlatform));
