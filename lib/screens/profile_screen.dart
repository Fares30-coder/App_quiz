import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../ads/banner_ads.dart';
import '../ads/consent_service.dart';
import '../analytics/analytics.dart';
import '../backend/account_deletion.dart';
import '../backend/account_link.dart';
import '../engagement/dates.dart';
import '../engagement/progress_controller.dart';
import '../engagement/xp.dart';
import '../legal/legal_links.dart';
import '../models/player_progress.dart';
import '../purchases/no_ads_controller.dart';
import '../reminder/reminder_scheduler.dart';
import '../reminder/notification_service.dart';
import '../theme/app_theme.dart';
import '../widgets/engagement_widgets.dart';
import 'account_link_section.dart';
import 'goal_screen.dart';
import 'no_ads_screen.dart';

/// Profil (pas de maquette dédiée) : niveau, sauvegarde de la progression,
/// réglages de l'objectif, sans pub.
class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(progressControllerProvider);
    final level = levelFor(p.totalXp);
    final reminder = p.reminderMinutes;
    // Exigence Google : entrée affichée seulement si UMP la demande (EEE…).
    final privacyOptions = ref.watch(privacyOptionsRequiredProvider);
    final noAdsAvailable =
        ref.watch(noAdsControllerProvider.select((s) => s.available));
    final adsRemoved = ref.watch(adsRemovedProvider);

    void open(Widget screen, {bool fullscreen = false}) =>
        Navigator.of(context).push(MaterialPageRoute<void>(
          fullscreenDialog: fullscreen,
          builder: (_) => screen,
        ));

    return SafeArea(
      bottom: false,
      child: ListView(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.screen),
        children: [
          const SizedBox(height: AppSpacing.s),
          Text('Profil', style: context.text.headlineMedium),
          const SizedBox(height: AppSpacing.l),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.l),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      LevelBadge(level: level.level),
                      const SizedBox(width: AppSpacing.m),
                      Expanded(
                        child: Text('Niveau ${level.level}',
                            style: context.text.titleMedium),
                      ),
                      Text('${p.totalXp} XP au total',
                          style: context.text.bodyMedium),
                    ],
                  ),
                  const SizedBox(height: 10),
                  LevelBar(value: level.fraction),
                  const SizedBox(height: 6),
                  Text('${level.xpInLevel} / ${level.xpForNext} XP',
                      style: context.text.bodyMedium),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.l),
          // « Sauvegarder ma progression » (iOS + back-end), sinon rien.
          const AccountLinkSection(),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  minTileHeight: 56,
                  leading: const Icon(Icons.track_changes),
                  title: const Text('Objectif du jour'),
                  subtitle: Text('${p.dailyGoal} quiz par jour'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => open(const GoalScreen()),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.notifications_none),
                  title: const Text('Rappel quotidien'),
                  subtitle: const Text(
                      'Un seul par jour, seulement si tu n\'as pas encore joué'),
                  value: reminder != null,
                  onChanged: (on) => _setReminder(
                      context, ref, on ? defaultReminderMinutes : null),
                ),
                const Divider(height: 1),
                ListTile(
                  minTileHeight: 56,
                  enabled: reminder != null,
                  leading: const Icon(Icons.schedule),
                  title: const Text('Heure du rappel'),
                  subtitle: Text(
                      reminder == null ? 'Désactivé' : formatHour(reminder)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    final picked =
                        await pickReminderMinutes(context, reminder!);
                    if (picked != null && context.mounted) {
                      _setReminder(context, ref, picked);
                    }
                  },
                ),
                const Divider(height: 1),
                // Proposé seulement si l'achat fonctionne (clé RevenueCat,
                // session) : pas de bouton d'achat inopérant (App Review).
                if (noAdsAvailable || adsRemoved) ...[
                  ListTile(
                    minTileHeight: 56,
                    leading: const Icon(Icons.block),
                    title: const Text('Supprimer les pubs'),
                    subtitle: adsRemoved ? const Text('Activé, merci !') : null,
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => open(const NoAdsScreen(), fullscreen: true),
                  ),
                  const Divider(height: 1),
                ],
                if (privacyOptions) ...[
                  ListTile(
                    minTileHeight: 56,
                    leading: const Icon(Icons.privacy_tip_outlined),
                    title: const Text('Gérer mes choix de confidentialité'),
                    subtitle: const Text('Pubs personnalisées ou non'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: ref
                        .read(consentControllerProvider.notifier)
                        .showPrivacyOptions,
                  ),
                  const Divider(height: 1),
                ],
                SwitchListTile(
                  secondary: const Icon(Icons.volume_up_outlined),
                  title: const Text('Sons'),
                  subtitle:
                      const Text('Muets quand le téléphone est en silencieux'),
                  value: p.soundEnabled,
                  onChanged: ref
                      .read(progressControllerProvider.notifier)
                      .setSoundEnabled,
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.insights_outlined),
                  title: const Text('Statistiques anonymes'),
                  subtitle: const Text(
                      'Mesure d\'audience et rapports de plantage, sans compte ni pub'),
                  value: ref.watch(analyticsEnabledProvider),
                  onChanged: ref.read(analyticsEnabledProvider.notifier).set,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.l),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                _LegalTile(
                  icon: Icons.policy_outlined,
                  title: 'Politique de confidentialité',
                  url: LegalLinks.privacy,
                ),
                const Divider(height: 1),
                _LegalTile(
                  icon: Icons.person_remove_outlined,
                  title: 'Supprimer mes données',
                  url: LegalLinks.dataDeletion,
                ),
                const Divider(height: 1),
                _LegalTile(
                  icon: Icons.gavel_outlined,
                  title: 'Mentions légales',
                  url: LegalLinks.legalNotice,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.l),
          Card(
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              minTileHeight: 56,
              iconColor: context.colors.error,
              textColor: context.colors.error,
              leading: const Icon(Icons.delete_outline),
              title: const Text('Supprimer mon compte'),
              subtitle: const Text('Progression, résultats et classement'),
              onTap: () => _deleteAccount(context, ref),
            ),
          ),
          const SizedBox(height: AppSpacing.l),
        ],
      ),
    );
  }

  /// Confirmation, puis suppression (serveur d'abord). Succès : l'app repart
  /// au premier lancement. Échec : rien n'est effacé, message d'erreur.
  Future<void> _deleteAccount(BuildContext context, WidgetRef ref) async {
    final appleLinked = ref.read(appleLinkedProvider);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Supprimer ton compte ?'),
        content: Text(
            'Ton XP, ton niveau, ta série, tes résultats et ta place au classement seront effacés définitivement, sur ce téléphone et sur nos serveurs.'
            '${appleLinked ? '\n\nApple va te demander de confirmer avec ton identifiant Apple.' : ''}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuler'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: context.colors.error),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Supprimer'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final deletion = ref.read(accountDeletionProvider);
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: Center(child: CircularProgressIndicator()),
      ),
    ));
    Object? error;
    try {
      await deletion.deleteAccount();
    } catch (e) {
      error = e;
    }
    navigator.pop();
    // Connexion Apple fermée : abandon voulu, aucun message.
    if (error is AccountDeletionCancelled) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(switch (error) {
          null => 'Ton compte a été supprimé.',
          AccountDeletionAppleMismatch() =>
            'Utilise l\'identifiant Apple lié à ton compte Pigé.',
          _ => 'Suppression impossible. Vérifie ta connexion et réessaie.',
        }),
      ));
  }

  /// Enregistre le rappel (replanifié automatiquement) et, s'il est actif,
  /// demande l'autorisation. Refus : message discret, l'app marche sans.
  Future<void> _setReminder(
      BuildContext context, WidgetRef ref, int? minutes) async {
    ref.read(progressControllerProvider.notifier).setReminder(minutes);
    if (minutes == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final service = ref.read(notificationServiceProvider);
    final granted =
        await ref.read(reminderSchedulerProvider).requestPermission();
    if (granted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: const Text(
            'Les notifications sont désactivées pour Pigé. Autorise-les dans les réglages pour recevoir le rappel.'),
        action:
            SnackBarAction(label: 'Réglages', onPressed: service.openSettings),
      ));
  }
}

/// Lien vers une page légale (navigateur intégré).
class _LegalTile extends ConsumerWidget {
  const _LegalTile(
      {required this.icon, required this.title, required this.url});

  final IconData icon;
  final String title;
  final Uri url;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ListTile(
        minTileHeight: 56,
        leading: Icon(icon),
        title: Text(title),
        trailing: const Icon(Icons.open_in_new, size: 20),
        onTap: () => openLegalLink(context, ref, url),
      );
}
