import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

import '../ads/banner_ads.dart';
import '../backend/account_link.dart';
import '../backend/identity_sign_in.dart';
import '../theme/app_theme.dart';

/// Profil : « Sauvegarder ma progression » (T12). Jamais obligatoire pour
/// jouer. Apple sur iOS seulement (D3) ; Google viendra ici (T12b).
class AccountLinkSection extends ConsumerStatefulWidget {
  const AccountLinkSection({super.key});

  @override
  ConsumerState<AccountLinkSection> createState() => _AccountLinkSectionState();
}

class _AccountLinkSectionState extends ConsumerState<AccountLinkSection> {
  /// Liaison en cours (état local du bouton, pas partagé).
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final supported = ref.watch(appleSignInSupportedProvider);
    final linked = ref.watch(appleLinkedProvider);
    if (!supported && !linked) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.l),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: linked
            ? const ListTile(
                minTileHeight: 56,
                leading: Icon(Icons.cloud_done_outlined),
                title: Text('Progression sauvegardée'),
                subtitle: Text('Liée à ton compte Apple'),
              )
            : Padding(
                padding: const EdgeInsets.all(AppSpacing.l),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Sauvegarder ma progression',
                        style: context.text.titleMedium),
                    const SizedBox(height: 6),
                    Text(
                      'Retrouve ton XP et ta série après une réinstallation ou sur un nouvel iPhone. Facultatif : tu peux jouer sans.',
                      style: context.text.bodyMedium,
                    ),
                    const SizedBox(height: AppSpacing.m),
                    // Bouton officiel (règles d'affichage Apple) : noir sur
                    // fond clair, blanc sur fond sombre.
                    AbsorbPointer(
                      absorbing: _busy,
                      child: Opacity(
                        opacity: _busy ? 0.5 : 1,
                        child: SignInWithAppleButton(
                          text: 'Continuer avec Apple',
                          height: 48,
                          style: Theme.of(context).brightness == Brightness.dark
                              ? SignInWithAppleButtonStyle.white
                              : SignInWithAppleButtonStyle.black,
                          onPressed: _linkApple,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  Future<void> _linkApple() async {
    final link = ref.read(accountLinkProvider);
    if (link == null || _busy) return;
    setState(() => _busy = true);
    try {
      final outcome = await link.link(ref.read(appleSignInProvider));
      if (!mounted) return;
      switch (outcome) {
        case LinkCancelled():
          break;
        case LinkDone():
          _message('Progression sauvegardée avec ton compte Apple.');
        case LinkConflict(:final credential):
          if (await _confirmSwitch() != true || !mounted) return;
          await link.switchTo(credential);
          if (mounted) _message('Progression récupérée.');
      }
    } on AccountLinkException catch (e) {
      if (!mounted) return;
      _message(e.network
          ? 'Connexion impossible. Vérifie ta connexion et réessaie.'
          : 'La connexion avec Apple a échoué. Réessaie plus tard.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Identité Apple déjà liée à un autre compte : confirmation obligatoire,
  /// la progression actuelle sera remplacée.
  Future<bool?> _confirmSwitch() {
    final adsRemoved = ref.read(adsRemovedProvider);
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Ce compte Apple a déjà une progression'),
        content: Text([
          'Il est lié à une autre progression Pigé (autre téléphone ou ancienne installation).',
          'Si tu la récupères, ta progression actuelle sur ce téléphone (XP, niveau, série) sera remplacée et ne pourra pas être retrouvée.',
          if (adsRemoved)
            'Pour garder « Supprimer les pubs », touche ensuite « Restaurer mes achats ».',
        ].join('\n\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuler'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Récupérer'),
          ),
        ],
      ),
    );
  }

  void _message(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}
