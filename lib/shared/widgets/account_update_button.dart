import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config/routes.dart';
import '../../data/models/avatar_presets.dart';
import '../../features/settings/app_update_dialog.dart';
import '../providers/app_update_provider.dart';
import '../providers/auth_provider.dart';
import '../providers/locale_provider.dart';
import '../providers/settings_providers.dart';
import 'account_avatar.dart';
import 'app_update_button.dart';
import 'glass_surface.dart';

/// Displays the account entry button at all times so users are never locked out
/// of account settings, and surfaces a compact update button alongside it when
/// an unignored (or mandatory) app update is available.
class AccountUpdateButton extends ConsumerWidget {
  const AccountUpdateButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final showUpdate = ref.watch(appUpdateControllerProvider).shouldShowBadge;
    final loggedIn = ref.watch(isLoggedInProvider);
    final email = ref.watch(currentEmailProvider)?.trim() ?? '';
    final displayName = loggedIn
        ? (ref.watch(currentDisplayNameProvider) ?? '')
        : ref.watch(localDisplayNameProvider).trim();
    final initialSource = displayName.isNotEmpty
        ? displayName
        : (loggedIn ? email : '');
    final avatarPreset = avatarPresetById(ref.watch(avatarIdProvider));
    final primary = Theme.of(context).colorScheme.primary;

    final accountButton = SizedBox(
      width: 48,
      height: 48,
      child: GlassButton(
        key: const ValueKey('account-button'),
        iconOnly: true,
        dimension: 48,
        material: GlassMaterial.tinted,
        tintColor: primary,
        foregroundColor: Colors.white,
        tooltip: ref.watch(stringsProvider).settingsAccount,
        onPressed: () => context.push(AppRoutes.settingsAccount),
        child: avatarPreset != null
            ? AvatarPresetImage(preset: avatarPreset, size: 44)
            : initialSource.isNotEmpty
            ? Text(
                initialSource.characters.first.toUpperCase(),
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              )
            : const Icon(
                Icons.person_rounded,
                size: 22,
                color: Colors.white,
              ),
      ),
    );

    if (!showUpdate) {
      return accountButton;
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        accountButton,
        const SizedBox(width: 8),
        AppUpdateButton(
          size: 44,
          onPressed: () => showAppUpdateDialog(context),
        ),
      ],
    );
  }
}
