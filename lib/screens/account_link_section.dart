import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show OAuthProvider;

import '../ads/banner_ads.dart';
import '../backend/account_link.dart';
import '../backend/identity_sign_in.dart';
import '../theme/app_theme.dart';
import '../widgets/google_sign_in_button.dart';

/// Profil : « Sauvegarder ma progression » (T12, T12b). Jamais obligatoire
/// pour jouer. Apple sur iOS seulement, Google sur iOS et Android (D3). Une
/// seule identité par compte : une fois lié, plus aucun bouton.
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
    final apple = ref.watch(appleSignInSupportedProvider);
    final google = ref.watch(googleSignInSupportedProvider);
    final linked = ref.watch(linkedIdentityProvider);
    if (!apple && !google && linked == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.l),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: linked != null
            ? ListTile(
                minTileHeight: 56,
                leading: const Icon(Icons.cloud_done_outlined),
                title: const Text('Progression sauvegardée'),
                subtitle: Text('Liée à ton compte ${_name(linked)}'),
              )
            : Padding(
                padding: const EdgeInsets.all(AppSpacing.l),
                child: AbsorbPointer(
                  absorbing: _busy,
                  child: Opacity(
                    opacity: _busy ? 0.5 : 1,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('Sauvegarder ma progression',
                            style: context.text.titleMedium),
                        const SizedBox(height: 6),
                        Text(
                          'Retrouve ton XP et ta série après une réinstallation ou sur un nouveau téléphone. Facultatif : tu peux jouer sans.',
                          style: context.text.bodyMedium,
                        ),
                        if (apple) ...[
                          const SizedBox(height: AppSpacing.m),
                          // Bouton officiel (règles d'affichage Apple) : noir
                          // sur fond clair, blanc sur fond sombre.
                          SignInWithAppleButton(
                            text: 'Continuer avec Apple',
                            height: 48,
                            style:
                                Theme.of(context).brightness == Brightness.dark
                                    ? SignInWithAppleButtonStyle.white
                                    : SignInWithAppleButtonStyle.black,
                            onPressed: () => _link(OAuthProvider.apple),
                          ),
                        ],
                        if (google) ...[
                          SizedBox(height: apple ? AppSpacing.s : AppSpacing.m),
                          GoogleSignInButton(
                            onPressed: () => _link(OAuthProvider.google),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  static String _name(OAuthProvider provider) =>
      provider == OAuthProvider.apple ? 'Apple' : 'Google';

  Future<void> _link(OAuthProvider provider) async {
    final link = ref.read(accountLinkProvider);
    if (link == null || _busy) return;
    final name = _name(provider);
    setState(() => _busy = true);
    try {
      final outcome = await link.link(ref.read(provider == OAuthProvider.apple
          ? appleSignInProvider
          : googleSignInProvider));
      if (!mounted) return;
      switch (outcome) {
        case LinkCancelled():
          break;
        case LinkDone():
          _message('Progression sauvegardée avec ton compte $name.');
        case LinkConflict(:final credential):
          if (await _confirmSwitch(name) != true || !mounted) return;
          await link.switchTo(credential);
          if (mounted) _message('Progression récupérée.');
      }
    } on AccountLinkException catch (e) {
      if (!mounted) return;
      _message(e.network
          ? 'Connexion impossible. Vérifie ta connexion et réessaie.'
          : 'La connexion avec $name a échoué. Réessaie plus tard.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Identité déjà liée à un autre compte : confirmation obligatoire, la
  /// progression actuelle sera remplacée.
  Future<bool?> _confirmSwitch(String name) {
    final adsRemoved = ref.read(adsRemovedProvider);
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Ce compte $name a déjà une progression'),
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
