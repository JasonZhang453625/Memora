import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config/routes.dart';
import '../../features/settings/app_update_dialog.dart';
import '../providers/app_update_provider.dart';
import '../providers/locale_provider.dart';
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
        child: const AccountAvatar(size: 44),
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
