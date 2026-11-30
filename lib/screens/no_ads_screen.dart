import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../ads/banner_ads.dart';
import '../purchases/no_ads_controller.dart';
import '../purchases/purchase_backend.dart';
import '../theme/app_theme.dart';

/// « Supprimer les pubs » (maquette sans-pub.html, T23) : achat unique non
/// consommable via RevenueCat ; prix localisé lu dans le store (jamais en
/// dur) ; restauration exigée par Apple.
class NoAdsScreen extends ConsumerWidget {
  const NoAdsScreen({super.key});

  void _say(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _buy(BuildContext context, WidgetRef ref) async {
    final outcome = await ref.read(noAdsControllerProvider.notifier).purchase();
    if (!context.mounted) return;
    final message = switch (outcome) {
      PurchaseOutcome.success => 'Merci ! Les pubs sont supprimées.',
      PurchaseOutcome.cancelled => null,
      PurchaseOutcome.pending =>
        'Paiement en attente : les pubs disparaîtront dès sa validation.',
      PurchaseOutcome.notAllowed =>
        'Les achats sont désactivés sur cet appareil.',
      PurchaseOutcome.failed =>
        'L\'achat n\'a pas abouti. Vérifie ta connexion et réessaie.',
    };
    if (message != null) _say(context, message);
  }

  Future<void> _restore(BuildContext context, WidgetRef ref) async {
    final restored = await ref.read(noAdsControllerProvider.notifier).restore();
    if (!context.mounted) return;
    _say(
      context,
      switch (restored) {
        true => 'Achat restauré : les pubs sont supprimées.',
        false => 'Aucun achat « sans pub » trouvé sur ce compte store.',
        null => 'Restauration impossible. Vérifie ta connexion et réessaie.',
      },
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final state = ref.watch(noAdsControllerProvider);
    final owned = ref.watch(adsRemovedProvider);
    final price = state.offer?.priceString;
    final canBuy = state.available && price != null && !state.busy && !owned;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: 52,
        actions: [
          IconButton(
            tooltip: 'Fermer',
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context).pop(),
          ),
          const SizedBox(width: AppSpacing.s),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.screen),
          children: [
            Center(
              child: SizedBox(
                width: 106,
                height: 106,
                child: Stack(
                  children: [
                    Container(
                      width: 96,
                      height: 96,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: c.primary,
                        borderRadius: BorderRadius.circular(28),
                      ),
                      child: Text('é',
                          style: TextStyle(
                            fontFamily: AppFonts.titre,
                            fontWeight: FontWeight.w800,
                            fontSize: 64,
                            height: 1,
                            color: c.onPrimary,
                          )),
                    ),
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: c.tertiary,
                          shape: BoxShape.circle,
                          border: Border.all(color: c.surface, width: 4),
                        ),
                        child: Icon(Icons.block, size: 22, color: c.onTertiary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text('Joue sans pub',
                textAlign: TextAlign.center,
                style: context.text.headlineMedium),
            const SizedBox(height: 6),
            Text(
                owned
                    ? 'C\'est fait : merci pour ton soutien !'
                    : 'Un seul achat, et les pubs disparaissent.',
                textAlign: TextAlign.center,
                style: context.text.bodyMedium?.copyWith(fontSize: 16)),
            const SizedBox(height: AppSpacing.xl),
            const _Benefit(
              icon: Icons.block,
              title: 'Plus aucune bannière',
              text: 'Ni sur l\'accueil, ni sur les résultats.',
            ),
            const _Benefit(
              icon: Icons.pause_circle_outline,
              title: 'Plus de pub entre deux quiz',
              text: 'Tu enchaînes les parties sans coupure.',
            ),
            const _Benefit(
              icon: Icons.ac_unit,
              title: '1 gel de série offert chaque semaine',
              text: 'Il remplace la pub pour gagner un gel (2 en réserve).',
            ),
            const _Benefit(
              icon: Icons.lock_open,
              title: 'Le même contenu pour tous',
              text: 'Rien n\'est bloqué : le gratuit reste complet.',
            ),
            const _Benefit(
              icon: Icons.favorite_border,
              title: 'Tu soutiens un dev indépendant',
              text: 'Quizzéo est fait par une seule personne.',
            ),
            const SizedBox(height: 2),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: c.surfaceContainerLowest,
                border: Border.all(color: c.primary, width: 2),
                borderRadius: BorderRadius.circular(AppRadius.medium),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Achat unique', style: context.text.titleMedium),
                        Text('Pas d\'abonnement, rien à renouveler',
                            style: context.text.bodyMedium),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(price ?? '—',
                          style: TextStyle(
                            fontFamily: AppFonts.titre,
                            fontWeight: FontWeight.w800,
                            fontSize: 26,
                            height: 1,
                            color: c.onSurface,
                          )),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.m),
            FilledButton(
              onPressed: canBuy ? () => _buy(context, ref) : null,
              child: state.busy
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    )
                  : Text(owned ? 'Pubs supprimées' : 'Supprimer les pubs'),
            ),
            TextButton.icon(
              onPressed: state.available && !state.busy
                  ? () => _restore(context, ref)
                  : null,
              icon: const Icon(Icons.restore),
              label: const Text('Restaurer mes achats'),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
              child: Text(
                'Paiement unique via ton compte App Store ou Google Play. Plus aucune pub imposée. La pub pour gagner un gel est remplacée par 1 gel offert chaque semaine. L\'achat se restaure sur tes appareils connectés au même compte store (Apple ou Google, pas entre les deux).',
                textAlign: TextAlign.center,
                style: context.text.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Benefit extends StatelessWidget {
  const _Benefit({required this.icon, required this.title, required this.text});

  final IconData icon;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: c.secondaryContainer,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: c.secondary),
          ),
          const SizedBox(width: AppSpacing.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: context.text.titleSmall),
                Text(text, style: context.text.bodyMedium),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
