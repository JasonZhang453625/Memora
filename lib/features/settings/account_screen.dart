import '../../shared/widgets/account_avatar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config/backend_config.dart';
import '../../config/routes.dart';
import '../../data/services/auth_service.dart';
import '../../shared/providers/locale_provider.dart';
import '../../shared/providers/settings_providers.dart';
import '../../shared/providers/auth_provider.dart';
import '../../shared/providers/sync_providers.dart';
import '../../shared/utils/snackbar_helpers.dart';
import '../../shared/widgets/delayed_reveal.dart';
import '../../shared/widgets/agent_client_tool_host.dart';
import '../../shared/widgets/glass_controls.dart';
import '../../shared/widgets/glass_surface.dart';
import 'avatar_picker_sheet.dart';
import 'subscription_screen.dart';

class AccountScreen extends ConsumerWidget {
  const AccountScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final usageDays = ref.watch(usageDaysProvider);
    final articleCount = ref.watch(articlesCountProvider);
    final totalTokens = ref.watch(totalTokensUsedProvider);
    final cardColor = theme.colorScheme.surface;
    final outlineColor = theme.colorScheme.outline;

    final isLoggedIn = ref.watch(isLoggedInProvider);
    final email = ref.watch(currentEmailProvider);
    final user = ref.watch(currentUserProvider);
    final effectiveTier = ref.watch(currentEffectiveTierProvider);
    final subscription = ref.watch(currentSubscriptionProvider);
    final remoteDisplayName = ref.watch(currentDisplayNameProvider);
    final localDisplayName = ref.watch(localDisplayNameProvider).trim();
    final customName = isLoggedIn
        ? (remoteDisplayName ?? '')
        : localDisplayName;
    final accountHeading = customName.isNotEmpty
        ? customName
        : (isLoggedIn && email != null ? email : s.accountTitle);
    final authAvailable = BackendConfig.isConfigured;

    return Scaffold(
      appBar: AppBar(title: Text(s.settingsAccount)),
      body: DelayedReveal(
        delayMs: 40,
        beginOffset: const Offset(0, 0.035),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Avatar + title + usage days ──
              Center(
                child: Column(
                  children: [
                    const SizedBox(height: 8),
                    Semantics(
                      button: true,
                      label: _l(context, zh: '更换头像', en: 'Change avatar'),
                      child: GestureDetector(
                        key: const ValueKey('account-avatar-button'),
                        onTap: () => showAvatarPickerSheet(context),
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            const AccountAvatar(size: 72),
                            Positioned(
                              right: -2,
                              bottom: -2,
                              child: Container(
                                padding: const EdgeInsets.all(5),
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.primary,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: theme.scaffoldBackgroundColor,
                                    width: 2,
                                  ),
                                ),
                                child: const Icon(
                                  Icons.edit_rounded,
                                  size: 12,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Semantics(
                      button: true,
                      label: _l(
                        context,
                        zh: '更改账号名称',
                        en: 'Edit account name',
                      ),
                      child: InkWell(
                        key: const ValueKey('account-name-button'),
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => _showEditNameDialog(
                          context,
                          ref,
                          isLoggedIn: isLoggedIn,
                          currentCustomName: customName,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  accountHeading,
                                  textAlign: TextAlign.center,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.headlineSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Icon(
                                Icons.edit_rounded,
                                size: 16,
                                color: isDark
                                    ? Colors.white54
                                    : const Color(0xFF6C8594),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (isLoggedIn &&
                        customName.isNotEmpty &&
                        email != null &&
                        email.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        email,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: isDark
                              ? Colors.white54
                              : const Color(0xFF6C8594),
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    MembershipBadge(
                      key: const ValueKey('account-membership-badge'),
                      tier: effectiveTier,
                      onTap: () =>
                          context.push(AppRoutes.settingsSubscription),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.calendar_today_rounded,
                          size: 14,
                          color: isDark
                              ? Colors.white54
                              : const Color(0xFF6C8594),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${s.usageDays} $usageDays ${s.daysN}',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: isDark
                                ? Colors.white54
                                : const Color(0xFF6C8594),
                          ),
                        ),
                      ],
                    ),
                    if (!isLoggedIn && authAvailable) ...[
                      const SizedBox(height: 16),
                      GlassButton(
                        dimension: 44,
                        material: GlassMaterial.tinted,
                        tintColor: theme.colorScheme.primary,
                        foregroundColor: Colors.white,
                        onPressed: () => context.push(AppRoutes.settingsLogin),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.login_rounded, size: 18),
                            const SizedBox(width: 8),
                            Text(s.accountLogin),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 20),

              // ── Membership & Subscription Entry ──
              _SubscriptionEntryCard(
                tier: effectiveTier,
                isLoggedIn: isLoggedIn,
                expiresAt: subscription?.expiresAt ?? user?.planExpiresAt,
                isExpiredPaid: isLoggedIn && (subscription?.isExpiredPaid ?? false),
                theme: theme,
                isDark: isDark,
                localize: (zh, en) => _l(context, zh: zh, en: en),
                onTap: () => context.push(AppRoutes.settingsSubscription),
              ),

              const SizedBox(height: 16),

              // ── Stats cards ──
              Row(
                children: [
                  Expanded(
                    child: _StatCard(
                      icon: Icons.memory_rounded,
                      label: s.memoryCount,
                      value: '$articleCount ${s.entriesN}',
                      theme: theme,
                      cardColor: cardColor,
                      outlineColor: outlineColor,
                      isDark: isDark,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _StatCard(
                      icon: Icons.bolt_rounded,
                      label: s.tokenConsumption,
                      value: _formatNumber(totalTokens),
                      theme: theme,
                      cardColor: cardColor,
                      outlineColor: outlineColor,
                      isDark: isDark,
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 20),

              if (authAvailable && isLoggedIn) ...[
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text(
                    _l(context, zh: '云端同步', en: 'Cloud Sync'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                      color: const Color(0xFF00AEEF),
                    ),
                  ),
                ),
                _SyncStatusCard(
                  theme: theme,
                  cardColor: cardColor,
                  outlineColor: outlineColor,
                  isDark: isDark,
                  localize: (zh, en) => _l(context, zh: zh, en: en),
                ),
                const SizedBox(height: 20),
              ],

              if (authAvailable) ...[
                // ── Account Security ──
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text(
                    s.accountSecurity,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                      color: const Color(0xFF00AEEF),
                    ),
                  ),
                ),
                GlassCard(
                  borderRadius: 24,
                  showShadow: false,
                  child: SizedBox(
                    width: double.infinity,
                    child: Column(
                      children: [
                        if (isLoggedIn) ...[
                          _SecurityTile(
                            icon: Icons.logout_rounded,
                            title: s.logout,
                            theme: theme,
                            isDark: isDark,
                            onTap: () async {
                              final confirm = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: Text(s.logoutConfirmTitle),
                                  content: Text(s.logoutConfirm),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.of(ctx).pop(false),
                                      child: Text(s.cancel),
                                    ),
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.of(ctx).pop(true),
                                      child: Text(s.logout),
                                    ),
                                  ],
                                ),
                              );
                              if (confirm == true) {
                                await ref
                                    .read(agentClientToolLifecycleProvider)
                                    .beforeSignOut();
                                await ref
                                    .read(authControllerProvider.notifier)
                                    .signOut();
                              }
                            },
                          ),
                        ] else ...[
                          _SecurityTile(
                            icon: Icons.login_rounded,
                            title: s.accountLogin,
                            theme: theme,
                            isDark: isDark,
                            onTap: () =>
                                context.push(AppRoutes.settingsLogin),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],

              const SizedBox(height: 32),
            ],
          ),
        ),
      ),
    );
  }

  String _l(BuildContext context, {required String zh, required String en}) {
    final code = Localizations.localeOf(context).languageCode.toLowerCase();
    return code.startsWith('zh') ? zh : en;
  }

  Future<void> _showEditNameDialog(
    BuildContext context,
    WidgetRef ref, {
    required bool isLoggedIn,
    required String currentCustomName,
  }) async {
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => _EditAccountNameDialog(
        initialName: currentCustomName,
        isLoggedIn: isLoggedIn,
        onSubmit: (value) async {
          if (isLoggedIn) {
            await ref
                .read(authControllerProvider.notifier)
                .updateDisplayName(value);
          } else {
            await ref
                .read(settingsProvider.notifier)
                .setLocalDisplayName(value);
          }
        },
      ),
    );
    if (saved == null || !context.mounted) return;
    final cleared = saved.trim().isEmpty;
    showAppSnackBar(
      context,
      message: cleared
          ? _l(context, zh: '已恢复默认账号名称', en: 'Account name reset')
          : _l(context, zh: '账号名称已更新', en: 'Account name updated'),
    );
  }

  String _formatNumber(int n) {
    if (n >= 1000000) {
      return '${(n / 1000000).toStringAsFixed(1)}M';
    } else if (n >= 1000) {
      return '${(n / 1000).toStringAsFixed(1)}K';
    }
    return n.toString();
  }
}

class _SyncStatusCard extends ConsumerStatefulWidget {
  final ThemeData theme;
  final Color cardColor;
  final Color outlineColor;
  final bool isDark;
  final String Function(String zh, String en) localize;

  const _SyncStatusCard({
    required this.theme,
    required this.cardColor,
    required this.outlineColor,
    required this.isDark,
    required this.localize,
  });

  @override
  ConsumerState<_SyncStatusCard> createState() => _SyncStatusCardState();
}

class _SyncStatusCardState extends ConsumerState<_SyncStatusCard> {
  bool _syncing = false;

  @override
  Widget build(BuildContext context) {
    final pending = ref.watch(syncOutboxCountProvider);
    final conflicts = ref.watch(syncConflictCountProvider);
    final lastSync = ref.watch(syncLastSyncAtProvider);
    final cloudSyncEnabled = ref.watch(cloudSyncEnabledProvider);

    final pendingText = pending.when(
      data: (count) => widget.localize('$count 项待上传', '$count pending'),
      loading: () => widget.localize('检查中', 'Checking'),
      error: (error, stackTrace) => widget.localize('读取失败', 'Unavailable'),
    );
    final lastSyncText = lastSync.when(
      data: (value) => _formatLastSync(value),
      loading: () => widget.localize('检查中', 'Checking'),
      error: (error, stackTrace) => widget.localize('读取失败', 'Unavailable'),
    );
    final conflictCount = conflicts.valueOrNull ?? 0;

    return GlassCard(
      borderRadius: 24,
      padding: const EdgeInsets.all(16),
      showShadow: false,
      child: SizedBox(
        width: double.infinity,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: widget.theme.colorScheme.primary.withValues(
                      alpha: 0.12,
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.sync_rounded,
                    size: 20,
                    color: widget.theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.localize('同步状态', 'Sync status'),
                        style: widget.theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        pendingText,
                        style: widget.theme.textTheme.bodySmall?.copyWith(
                          color: widget.isDark
                              ? Colors.white54
                              : const Color(0xFF6C8594),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.localize('自动同步', 'Auto sync'),
                        style: widget.theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        widget.localize(
                          cloudSyncEnabled
                              ? '自动同步记忆和 AI 对话，不含附件原件'
                              : '仅手动同步记忆和 AI 对话，不含附件原件',
                          cloudSyncEnabled
                              ? 'Auto-sync memories and AI chats. Attachment files stay local.'
                              : 'Manually sync memories and AI chats. Attachment files stay local.',
                        ),
                        style: widget.theme.textTheme.bodySmall?.copyWith(
                          color: widget.isDark
                              ? Colors.white54
                              : const Color(0xFF6C8594),
                        ),
                      ),
                    ],
                  ),
                ),
                GlassSwitch(
                  value: cloudSyncEnabled,
                  onChanged: (value) => ref
                      .read(settingsProvider.notifier)
                      .setCloudSyncEnabled(value),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _SyncMetaRow(
              icon: Icons.schedule_rounded,
              label: widget.localize('上次同步', 'Last sync'),
              value: lastSyncText,
              theme: widget.theme,
              isDark: widget.isDark,
            ),
            if (conflictCount > 0) ...[
              const SizedBox(height: 12),
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => context.push(AppRoutes.settingsSyncConflicts),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: widget.theme.colorScheme.errorContainer.withValues(
                      alpha: widget.isDark ? 0.35 : 0.7,
                    ),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: widget.theme.colorScheme.error,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          widget.localize(
                            '$conflictCount 项同步冲突待处理',
                            '$conflictCount sync conflicts need review',
                          ),
                        ),
                      ),
                      const Icon(Icons.chevron_right_rounded),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: GlassButton(
                dimension: 46,
                material: GlassMaterial.tinted,
                tintColor: widget.theme.colorScheme.primary,
                foregroundColor: Colors.white,
                onPressed: _syncing ? null : _runSync,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_syncing)
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    else
                      const Icon(Icons.cloud_sync_rounded, size: 18),
                    const SizedBox(width: 8),
                    Text(
                      _syncing
                          ? widget.localize('同步中', 'Syncing')
                          : widget.localize('立即同步', 'Sync now'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _runSync() async {
    setState(() => _syncing = true);
    try {
      ref.invalidate(syncNowProvider);
      final result = await ref.read(syncNowProvider.future);
      ref.invalidate(syncOutboxCountProvider);
      ref.invalidate(syncConflictCountProvider);
      ref.invalidate(syncConflictsProvider);
      ref.invalidate(syncLastSyncAtProvider);
      if (!mounted) return;

      final message = result == null
          ? widget.localize('请先登录账号', 'Sign in first')
          : widget.localize(
              '同步完成：上传 ${result.pushed}，接收 ${result.applied}/${result.pulled}，冲突 ${result.conflicts}',
              'Synced: pushed ${result.pushed}, applied ${result.applied}/${result.pulled}, conflicts ${result.conflicts}',
            );
      showAppSnackBar(context, message: message);
    } catch (error) {
      if (!mounted) return;
      showAppSnackBar(
        context,
        message: widget.localize('同步失败：$error', 'Sync failed: $error'),
      );
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  String _formatLastSync(String? value) {
    if (value == null || value.isEmpty) {
      return widget.localize('尚未同步', 'Never synced');
    }
    final parsed = DateTime.tryParse(value);
    if (parsed == null) return value;
    final local = parsed.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }
}

class _SyncMetaRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final ThemeData theme;
  final bool isDark;

  const _SyncMetaRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.theme,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(
          icon,
          size: 16,
          color: isDark ? Colors.white54 : const Color(0xFF6C8594),
        ),
        const SizedBox(width: 8),
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: isDark ? Colors.white54 : const Color(0xFF6C8594),
          ),
        ),
        const Spacer(),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.right,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _StatCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final ThemeData theme;
  final Color cardColor;
  final Color outlineColor;
  final bool isDark;

  const _StatCard({
    required this.icon,
    required this.label,
    required this.value,
    required this.theme,
    required this.cardColor,
    required this.outlineColor,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      borderRadius: 24,
      padding: const EdgeInsets.all(16),
      showShadow: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: theme.colorScheme.primary),
              const SizedBox(width: 8),
              Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: isDark ? Colors.white54 : const Color(0xFF6C8594),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            value,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
              color: theme.colorScheme.primary,
            ),
          ),
        ],
      ),
    );
  }
}

class _SubscriptionEntryCard extends StatelessWidget {
  final String tier;
  final bool isLoggedIn;
  final String? expiresAt;
  final bool isExpiredPaid;
  final ThemeData theme;
  final bool isDark;
  final String Function(String zh, String en) localize;
  final VoidCallback onTap;

  const _SubscriptionEntryCard({
    required this.tier,
    required this.isLoggedIn,
    required this.expiresAt,
    required this.isExpiredPaid,
    required this.theme,
    required this.isDark,
    required this.localize,
    required this.onTap,
  });

  String _formatDate(String? iso) {
    if (iso == null || iso.isEmpty) {
      return localize('长期有效', 'No expiration');
    }
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return iso;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)}';
  }

  @override
  Widget build(BuildContext context) {
    final style = MembershipTierStyle.of(tier);
    final isPaid = style.tier != 'free';
    final subtitle = !isLoggedIn
        ? localize('查看会员权益与每日 AI 额度方案', 'Explore plans & daily AI quotas')
        : isPaid
        ? localize(
            '有效期至 ${_formatDate(expiresAt)} · 点击管理或续费',
            'Valid until ${_formatDate(expiresAt)} · Manage plan',
          )
        : isExpiredPaid
        ? localize('会员已过期 · 点击续费恢复更高额度', 'Plan expired · Renew for higher quotas')
        : localize('升级 Plus / Pro 解锁更高每日 AI 额度', 'Upgrade for higher daily AI quotas');

    final ctaText = isPaid
        ? localize('管理订阅', 'Manage')
        : localize('升级会员', 'Upgrade');

    return GlassCard(
      borderRadius: 24,
      showShadow: false,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('account-subscription-entry'),
          borderRadius: BorderRadius.circular(24),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      colors: style.gradient,
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                  child: Icon(style.icon, size: 22, color: Colors.white),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        localize(style.zhLabel, style.enLabel),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: isDark
                              ? Colors.white60
                              : const Color(0xFF5D7685),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: style.accent.withValues(alpha: isDark ? 0.22 : 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        ctaText,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: isDark && !isPaid
                              ? Colors.white70
                              : style.accent,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 16,
                        color: isDark && !isPaid
                            ? Colors.white70
                            : style.accent,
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

class _EditAccountNameDialog extends StatefulWidget {
  final String initialName;
  final bool isLoggedIn;
  final Future<void> Function(String value) onSubmit;

  const _EditAccountNameDialog({
    required this.initialName,
    required this.isLoggedIn,
    required this.onSubmit,
  });

  @override
  State<_EditAccountNameDialog> createState() => _EditAccountNameDialogState();
}

class _EditAccountNameDialogState extends State<_EditAccountNameDialog> {
  late final TextEditingController _controller;
  bool _saving = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String _l(BuildContext context, {required String zh, required String en}) {
    final code = Localizations.localeOf(context).languageCode.toLowerCase();
    return code.startsWith('zh') ? zh : en;
  }

  Future<void> _save() async {
    if (_saving) return;
    final trimmed = _controller.text.trim();
    if (trimmed.characters.length > AuthService.displayNameMaxLength) {
      setState(() {
        _errorText = _l(
          context,
          zh: '名称最多 ${AuthService.displayNameMaxLength} 个字符',
          en: 'Name must be at most ${AuthService.displayNameMaxLength} characters',
        );
      });
      return;
    }

    setState(() {
      _saving = true;
      _errorText = null;
    });

    try {
      await widget.onSubmit(trimmed);
      if (mounted) {
        Navigator.of(context).pop(trimmed);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errorText = error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(_l(context, zh: '更改账号名称', en: 'Edit account name')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            enabled: !_saving,
            maxLength: AuthService.displayNameMaxLength,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _save(),
            decoration: InputDecoration(
              hintText: _l(
                context,
                zh: '输入账号名称（留空可恢复默认）',
                en: 'Enter name (leave blank to reset)',
              ),
              errorText: _errorText,
              suffixIcon: _controller.text.isEmpty || _saving
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear_rounded, size: 18),
                      onPressed: () => setState(() {
                        _controller.clear();
                        _errorText = null;
                      }),
                    ),
            ),
            onChanged: (_) {
              if (_errorText != null) {
                setState(() => _errorText = null);
              } else {
                setState(() {});
              }
            },
          ),
          if (!widget.isLoggedIn)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _l(
                  context,
                  zh: '未登录时仅保存在本机，登录后可同步管理云端名称。',
                  en: 'Saved locally while signed out.',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(_l(context, zh: '取消', en: 'Cancel')),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(_l(context, zh: '保存', en: 'Save')),
        ),
      ],
    );
  }
}

class _SecurityTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final ThemeData theme;
  final bool isDark;
  final VoidCallback onTap;

  const _SecurityTile({
    required this.icon,
    required this.title,
    required this.theme,
    required this.isDark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.vertical(
          top: const Radius.circular(24),
          bottom: const Radius.circular(24),
        ),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, size: 20, color: theme.colorScheme.primary),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(title, style: theme.textTheme.titleMedium)),
              Icon(
                Icons.chevron_right_rounded,
                color: isDark ? Colors.white38 : const Color(0xFF8AA1AF),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
