import 'server_profile.dart';

/// Réponse de `claim_weekly_freeze()` : droit « sans pub » vu par le serveur
/// et gel offert de la semaine (T23).
class WeeklyFreezeResult {
  const WeeklyFreezeResult({
    required this.adsRemoved,
    required this.granted,
    required this.reason,
    required this.profile,
  });

  /// Droit « sans pub » enregistré côté serveur (webhook RevenueCat).
  final bool adsRemoved;

  final bool granted;

  /// `not_entitled`, `weekly_limit` ou `full` si [granted] est faux.
  final String? reason;

  /// Profil après l'appel (jours manqués appliqués si « sans pub »).
  final ServerProfile profile;

  factory WeeklyFreezeResult.fromJson(Map<String, dynamic> json) =>
      WeeklyFreezeResult(
        adsRemoved: json['ads_removed'] as bool? ?? false,
        granted: json['granted'] as bool? ?? false,
        reason: json['reason'] as String?,
        profile:
            ServerProfile.fromJson(json['profile'] as Map<String, dynamic>),
      );
}
