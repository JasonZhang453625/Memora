import '../guide/user_guide_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config/routes.dart';
import '../../shared/providers/app_update_provider.dart';
import '../../shared/providers/auth_provider.dart';
import '../../shared/providers/locale_provider.dart';
import '../../shared/providers/settings_providers.dart';
import '../../shared/utils/snackbar_helpers.dart';
import '../../shared/widgets/account_avatar.dart';
import 'app_update_dialog.dart';
import 'settings_widgets.dart';
import 'subscription_screen.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    const settingsBlue = Color(0xFF4D9EFE);
    final cardColor = theme.colorScheme.surface;
    final outlineColor = theme.colorScheme.outline;
    final updateState = ref.watch(appUpdateControllerProvider);
    final updateSupported = ref.watch(appUpdatePlatformProvider).isSupported;
    final packageInfo = ref.watch(packageInfoProvider);
    final updateSubtitle = switch (updateState.phase) {
      AppUpdatePhase.checking => s.checkingForUpdates,
      AppUpdatePhase.downloading => _formatDownloadingSubtitle(
        s.downloadingUpdate,
        updateState,
      ),
      AppUpdatePhase.verifying => s.verifyingUpdate,
      AppUpdatePhase.awaitingInstallPermission => s.allowInstallDesc,
      AppUpdatePhase.installing => s.installingUpdate,
      AppUpdatePhase.failed when updateState.hasUpdate => localizedUpdateError(
        s,
        updateState.errorCode,
      ),
      AppUpdatePhase.available =>
        updateState.isCachedReady
            ? '${s.updateReadySubtitle} · v${updateState.check?.manifest.version ?? ''}'
            : '${s.newVersionAvailable} v${updateState.check?.manifest.version ?? ''}',
      _ => packageInfo.maybeWhen(
        data: (info) => '${s.checkForUpdatesDesc} v${info.version}',
        orElse: () => s.checkForUpdatesDesc,
      ),
    };

    final isLoggedIn = ref.watch(isLoggedInProvider);
    final email = ref.watch(currentEmailProvider)?.trim() ?? '';
    final remoteDisplayName =
        ref.watch(currentDisplayNameProvider)?.trim() ?? '';
    final localDisplayName = ref.watch(localDisplayNameProvider).trim();
    final customName = isLoggedIn ? remoteDisplayName : localDisplayName;
    final accountHeading = customName.isNotEmpty
        ? customName
        : (isLoggedIn && email.isNotEmpty ? email : s.accountTitle);
    final effectiveTier = ref.watch(currentEffectiveTierProvider);

    return Theme(
      data: theme.copyWith(
        colorScheme: theme.colorScheme.copyWith(primary: settingsBlue),
      ),
      child: Scaffold(
        appBar: AppBar(title: Text(s.tabSettings)),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                16,
                8,
                16,
                16 + MediaQuery.paddingOf(context).bottom,
              ),
              children: [
                // ── Account entry card (tier-styled) ──
                _AccountCard(
                  title: accountHeading,
                  subtitle:
                      '${ref.watch(usageDaysProvider)} ${s.daysN} · ${ref.watch(articlesCountProvider)} ${s.entriesN}',
                  tier: effectiveTier,
                  isChinese: s.isChinese,
                  isDark: isDark,
                  theme: theme,
                  onTap: () => context.push(AppRoutes.settingsAccount),
                ),
                const SizedBox(height: 16),
                NavTile(
                  icon: Icons.palette_outlined,
                  title: s.settingsAppearance,
                  subtitle: s.settingsAppearanceDesc,
                  cardColor: cardColor,
                  outlineColor: outlineColor,
                  isDark: isDark,
                  theme: theme,
                  onTap: () => context.push(AppRoutes.settingsAppearance),
                ),
                const SizedBox(height: 12),
                NavTile(
                  icon: Icons.psychology_outlined,
                  title: s.apiConfig,
                  subtitle: s.apiConfigDesc,
                  cardColor: cardColor,
                  outlineColor: outlineColor,
                  isDark: isDark,
                  theme: theme,
                  onTap: () => context.push(AppRoutes.settingsApiConfig),
                ),
                const SizedBox(height: 12),
                NavTile(
                  icon: Icons.auto_awesome_rounded,
                  title: s.settingsOperations,
                  subtitle: s.settingsOperationsDesc,
                  cardColor: cardColor,
                  outlineColor: outlineColor,
                  isDark: isDark,
                  theme: theme,
                  onTap: () => context.push(AppRoutes.settingsOperations),
                ),
                const SizedBox(height: 12),
                NavTile(
                  icon: Icons.more_horiz_rounded,
                  title: s.settingsOther,
                  subtitle: s.settingsOtherDesc,
                  cardColor: cardColor,
                  outlineColor: outlineColor,
                  isDark: isDark,
                  theme: theme,
                  onTap: () => context.push(AppRoutes.settingsOther),
                ),
                const SizedBox(height: 12),
                NavTile(
                  icon: Icons.menu_book_outlined,
                  title: userGuideLabel(s.isChinese),
                  subtitle: userGuideTitle(s.isChinese),
                  cardColor: cardColor,
                  outlineColor: outlineColor,
                  isDark: isDark,
                  theme: theme,
                  onTap: () => context.push(AppRoutes.userGuide),
                ),
                const SizedBox(height: 12),
                if (updateSupported) ...[
                  NavTile(
                    icon: Icons.system_update_alt_rounded,
                    title: s.checkForUpdates,
                    subtitle: updateSubtitle,
                    cardColor: cardColor,
                    outlineColor: outlineColor,
                    isDark: isDark,
                    theme: theme,
                    onTap: _handleCheckForUpdates,
                  ),
                  const SizedBox(height: 12),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _formatDownloadingSubtitle(String label, AppUpdateState state) {
    final parts = <String>[label];
    final progress = state.downloadProgress;
    if (progress != null) {
      parts.add('${(progress * 100).round()}%');
    }
    final speed = state.bytesPerSecond;
    if (speed != null && speed > 0) {
      parts.add('${formatUpdateBytes(speed.round())}/s');
    }
    return parts.join(' · ');
  }

  Future<void> _handleCheckForUpdates() async {
    final controller = ref.read(appUpdateControllerProvider.notifier);
    var state = ref.read(appUpdateControllerProvider);
    if (state.phase == AppUpdatePhase.checking) {
      return;
    }
    if (state.hasUpdate &&
        const {
          AppUpdatePhase.available,
          AppUpdatePhase.downloading,
          AppUpdatePhase.verifying,
          AppUpdatePhase.awaitingInstallPermission,
          AppUpdatePhase.installing,
          AppUpdatePhase.failed,
        }.contains(state.phase)) {
      await showAppUpdateDialog(context);
      return;
    }

    state = await controller.checkForUpdate(manual: true);
    if (!mounted) return;
    final s = ref.read(stringsProvider);
    switch (state.phase) {
      case AppUpdatePhase.available:
        await showAppUpdateDialog(context);
        return;
      case AppUpdatePhase.upToDate:
        showAppSnackBar(context, message: s.alreadyLatest);
        return;
      case AppUpdatePhase.failed:
        final message = state.errorCode == 'network-timeout' ||
                state.errorCode == 'manifest-signature-invalid'
            ? localizedUpdateError(s, state.errorCode)
            : s.updateCheckFailed;
        showAppSnackBar(context, message: message);
        return;
      default:
        break;
    }
  }
}

/// Tier-styled account entry card shown at the top of settings.
class _AccountCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final String tier;
  final bool isChinese;
  final bool isDark;
  final ThemeData theme;
  final VoidCallback onTap;

  const _AccountCard({
    required this.title,
    required this.subtitle,
    required this.tier,
    required this.isChinese,
    required this.isDark,
    required this.theme,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final style = MembershipTierStyle.of(tier);
    final isPro = style.tier == 'pro';
    final isPlus = style.tier == 'plus';
    final isPaid = isPro || isPlus;

    final gradientColors = switch (style.tier) {
      'pro' =>
        isDark
            ? const [Color(0xFF92400E), Color(0xFFB45309), Color(0xFFD97706)]
            : const [Color(0xFFB45309), Color(0xFFD97706), Color(0xFFF59E0B)],
      'plus' =>
        isDark
            ? const [Color(0xFF0369A1), Color(0xFF0284C7), Color(0xFF00AEEF)]
            : const [Color(0xFF0284C7), Color(0xFF0095D9), Color(0xFF00AEEF)],
      _ =>
        isDark
            ? const [Color(0xFF172230), Color(0xFF101822)]
            : const [Color(0xFF0D2137), Color(0xFF163455)],
    };

    final borderColor = switch (style.tier) {
      'pro' => const Color(0xFFFDE68A).withValues(alpha: 0.42),
      'plus' => Colors.white.withValues(alpha: 0.30),
      _ => Colors.white.withValues(alpha: isDark ? 0.10 : 0.08),
    };

    final badgeBg = switch (style.tier) {
      'pro' => const Color(0xFFFDE68A).withValues(alpha: 0.22),
      'plus' => Colors.white.withValues(alpha: 0.22),
      _ => Colors.white.withValues(alpha: 0.14),
    };

    final badgeBorder = switch (style.tier) {
      'pro' => const Color(0xFFFDE68A).withValues(alpha: 0.55),
      'plus' => Colors.white.withValues(alpha: 0.42),
      _ => Colors.white.withValues(alpha: 0.22),
    };

    final badgeLabel = isChinese ? style.zhBadge : style.enBadge;

    return Container(
      key: const ValueKey('settings-account-card'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        boxShadow: isPaid
            ? [
                BoxShadow(
                  color: style.accent.withValues(alpha: isDark ? 0.26 : 0.24),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(24),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              gradient: LinearGradient(
                colors: gradientColors,
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              border: Border.all(color: borderColor, width: 1),
            ),
            child: Stack(
              children: [
                if (isPaid)
                  Positioned(
                    right: -24,
                    top: -28,
                    child: IgnorePointer(
                      child: Container(
                        width: 120,
                        height: 120,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [
                              Colors.white.withValues(
                                alpha: isPro ? 0.22 : 0.18,
                              ),
                              Colors.white.withValues(alpha: 0.0),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: isPro
                                ? const Color(0xFFFDE68A).withValues(
                                    alpha: 0.72,
                                  )
                                : Colors.white.withValues(alpha: 0.45),
                            width: 1.5,
                          ),
                        ),
                        child: const AccountAvatar(size: 48),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.titleLarge?.copyWith(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  key: const ValueKey(
                                    'settings-account-tier-badge',
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: badgeBg,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: badgeBorder,
                                      width: 0.8,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        style.icon,
                                        size: 12,
                                        color: isPro
                                            ? const Color(0xFFFEF3C7)
                                            : Colors.white,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        badgeLabel,
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: 0.2,
                                          color: isPro
                                              ? const Color(0xFFFEF3C7)
                                              : Colors.white,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              subtitle,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: Colors.white.withValues(
                                  alpha: isPaid ? 0.85 : 0.68,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: Colors.white.withValues(
                          alpha: isPaid ? 0.80 : 0.55,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
