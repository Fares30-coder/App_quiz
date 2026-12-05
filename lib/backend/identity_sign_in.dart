import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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
  });

  final OAuthProvider provider;
  final String idToken;

  /// Nonce **brut** : Supabase le hache et le compare à celui signé dans
  /// [idToken].
  final String? nonce;

  /// Google seulement (T12b).
  final String? accessToken;

  @override
  String toString() => 'IdTokenCredential(${provider.name})';
}

/// Connexion native auprès d'un fournisseur d'identité. Un faux la remplace
/// dans les tests. Google (T12b) ajoutera sa propre implémentation.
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
    // TODO(T13) : révocation du jeton Apple à la suppression de compte
    // (TN3194). `credential.authorizationCode` (valable 5 min, usage unique)
    // est le point d'accroche : l'envoyer ici à une Edge Function qui
    // l'échange contre un refresh token Apple, gardé côté serveur pour
    // `delete_account`. Jamais stocké dans l'app.
    return IdTokenCredential(
      provider: OAuthProvider.apple,
      idToken: idToken,
      nonce: rawNonce,
    );
  }
}

final appleSignInProvider = Provider<IdentitySignIn>((ref) => AppleSignIn());

/// Bouton Apple affiché seulement sur iOS (D3 : pas d'Apple sur Android) et
/// avec le back-end (en mode local, rien à sauvegarder sur le serveur).
final appleSignInSupportedProvider = Provider<bool>((ref) =>
    defaultTargetPlatform == TargetPlatform.iOS &&
    ref.watch(backendAvailableProvider));
