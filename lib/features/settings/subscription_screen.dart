import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config/backend_config.dart';
import '../../config/routes.dart';
import '../../data/services/auth_service.dart';
import '../../shared/providers/auth_provider.dart';
import '../../shared/utils/snackbar_helpers.dart';
import '../../shared/widgets/delayed_reveal.dart';
import '../../shared/widgets/glass_surface.dart';

/// Visual styling for a membership tier (`free`, `plus`, `pro`).
class MembershipTierStyle {
  final String tier;
  final String zhLabel;
  final String enLabel;
  final String zhBadge;
  final String enBadge;
  final String zhTagline;
  final String enTagline;
  final IconData icon;
  final List<Color> gradient;
  final Color accent;

  const MembershipTierStyle({
    required this.tier,
    required this.zhLabel,
    required this.enLabel,
    required this.zhBadge,
    required this.enBadge,
    required this.zhTagline,
    required this.enTagline,
    required this.icon,
    required this.gradient,
    required this.accent,
  });

  static MembershipTierStyle of(String tier) {
    switch (tier.toLowerCase()) {
      case 'pro':
        return const MembershipTierStyle(
          tier: 'pro',
          zhLabel: 'Memora Pro',
          enLabel: 'Memora Pro',
          zhBadge: 'PRO 会员',
          enBadge: 'PRO',
          zhTagline: '重度研究与高并发 AI 助手，畅享最高每日额度',
          enTagline: 'Highest daily AI quotas and concurrency for deep research',
          icon: Icons.workspace_premium_rounded,
          gradient: [Color(0xFFF59E0B), Color(0xFFD97706)],
          accent: Color(0xFFD97706),
        );
      case 'plus':
        return const MembershipTierStyle(
          tier: 'plus',
          zhLabel: 'Memora Plus',
          enLabel: 'Memora Plus',
          zhBadge: 'PLUS 会员',
          enBadge: 'PLUS',
          zhTagline: '高频阅读与知识整理的进阶方案，翻倍每日额度',
          enTagline: 'Higher daily AI quotas for active readers and builders',
          icon: Icons.auto_awesome_rounded,
          gradient: [Color(0xFF00AEEF), Color(0xFF0284C7)],
          accent: Color(0xFF00AEEF),
        );
      default:
        return const MembershipTierStyle(
          tier: 'free',
          zhLabel: 'Memora Free',
          enLabel: 'Memora Free',
          zhBadge: '免费版',
          enBadge: 'Free',
          zhTagline: '本地知识库与基础 AI 能力，随时可按需升级',
          enTagline: 'Local knowledge base and essential daily AI quotas',
          icon: Icons.layers_rounded,
          gradient: [Color(0xFF64748B), Color(0xFF475569)],
          accent: Color(0xFF64748B),
        );
    }
  }
}

/// Compact pill badge displaying the user's current membership tier.
class MembershipBadge extends StatelessWidget {
  final String tier;
  final bool compact;
  final VoidCallback? onTap;

  const MembershipBadge({
    super.key,
    required this.tier,
    this.compact = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(
      context,
    ).languageCode.toLowerCase().startsWith('zh');
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final style = MembershipTierStyle.of(tier);
    final isPaid = style.tier != 'free';
    final label = zh ? style.zhBadge : style.enBadge;

    final pill = Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 11,
        vertical: compact ? 3 : 5,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        gradient: isPaid
            ? LinearGradient(
                colors: style.gradient,
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              )
            : null,
        color: isPaid
            ? null
            : (isDark
                  ? Colors.white.withValues(alpha: 0.1)
                  : const Color(0xFF64748B).withValues(alpha: 0.12)),
        boxShadow: isPaid
            ? [
                BoxShadow(
                  color: style.accent.withValues(alpha: 0.28),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            style.icon,
            size: compact ? 13 : 14,
            color: isPaid
                ? Colors.white
                : (isDark ? Colors.white70 : const Color(0xFF4E6674)),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: compact ? 11 : 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
              color: isPaid
                  ? Colors.white
                  : (isDark ? Colors.white70 : const Color(0xFF4E6674)),
            ),
          ),
        ],
      ),
    );

    if (onTap == null) return pill;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: pill,
      ),
    );
  }
}

class SubscriptionScreen extends ConsumerStatefulWidget {
  const SubscriptionScreen({super.key});

  @override
  ConsumerState<SubscriptionScreen> createState() => _SubscriptionScreenState();
}

class _SubscriptionScreenState extends ConsumerState<SubscriptionScreen> {
  final TextEditingController _codeController = TextEditingController();
  bool _redeeming = false;
  String? _redeemError;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted && ref.read(isLoggedInProvider)) {
        ref.read(authControllerProvider.notifier).refreshProfile();
      }
    });
  }

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  String _l(BuildContext context, {required String zh, required String en}) {
    final code = Localizations.localeOf(context).languageCode.toLowerCase();
    return code.startsWith('zh') ? zh : en;
  }

  Future<void> _redeem() async {
    if (_redeeming) return;
    final code = _codeController.text.trim();
    if (code.isEmpty) {
      setState(() {
        _redeemError = _l(
          context,
          zh: '请输入兑换码',
          en: 'Please enter a redemption code',
        );
      });
      return;
    }

    setState(() {
      _redeeming = true;
      _redeemError = null;
    });

    try {
      await ref
          .read(authControllerProvider.notifier)
          .redeemSubscriptionCode(code);
      if (!mounted) return;
      _codeController.clear();
      final tier = ref.read(currentEffectiveTierProvider);
      final style = MembershipTierStyle.of(tier);
      showAppSnackBar(
        context,
        message: _l(
          context,
          zh: '兑换成功，当前方案：${style.zhLabel}',
          en: 'Redeemed! Active plan: ${style.enLabel}',
        ),
      );
      setState(() => _redeeming = false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _redeeming = false;
        _redeemError = error.toString();
      });
    }
  }

  String _formatDate(String? iso, BuildContext context) {
    if (iso == null || iso.isEmpty) {
      return _l(context, zh: '长期有效', en: 'No expiration');
    }
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return iso;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isLoggedIn = ref.watch(isLoggedInProvider);
    final user = ref.watch(currentUserProvider);
    final effectiveTier = ref.watch(currentEffectiveTierProvider);
    final subscription = ref.watch(currentSubscriptionProvider);
    final tiersAsync = ref.watch(subscriptionTiersProvider);
    final tiers = tiersAsync.valueOrNull ?? SubscriptionTierConfig.defaults;
    final authAvailable = BackendConfig.isConfigured;

    final currentStyle = MembershipTierStyle.of(effectiveTier);
    final currentTierConfig = tiers.firstWhere(
      (t) => t.tier == effectiveTier,
      orElse: () => SubscriptionTierConfig.defaults.first,
    );
    final activeLimits =
        (isLoggedIn &&
            subscription != null &&
            subscription.limits.isNotEmpty)
        ? subscription.limits
        : currentTierConfig.limits;
    final isExpiredPaid = isLoggedIn && (subscription?.isExpiredPaid ?? false);

    return Scaffold(
      appBar: AppBar(
        title: Text(_l(context, zh: '会员与订阅', en: 'Membership & Plans')),
      ),
      body: DelayedReveal(
        delayMs: 30,
        beginOffset: const Offset(0, 0.03),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Current Plan Hero Card ──
              GlassCard(
                borderRadius: 24,
                padding: const EdgeInsets.all(20),
                showShadow: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: LinearGradient(
                              colors: currentStyle.gradient,
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                          ),
                          child: Icon(
                            currentStyle.icon,
                            color: Colors.white,
                            size: 24,
                          ),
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
                                      _l(
                                        context,
                                        zh: currentStyle.zhLabel,
                                        en: currentStyle.enLabel,
                                      ),
                                      style: theme.textTheme.titleLarge
                                          ?.copyWith(
                                            fontWeight: FontWeight.w800,
                                          ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  MembershipBadge(
                                    tier: effectiveTier,
                                    compact: true,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                !isLoggedIn
                                    ? _l(
                                        context,
                                        zh: '未登录账号 · 登录后可同步会员权益',
                                        en: 'Sign in to sync membership benefits',
                                      )
                                    : effectiveTier != 'free'
                                    ? _l(
                                        context,
                                        zh: '有效期内 · 到期 ${_formatDate(subscription?.expiresAt ?? user?.planExpiresAt, context)}',
                                        en: 'Active · Expires ${_formatDate(subscription?.expiresAt ?? user?.planExpiresAt, context)}',
                                      )
                                    : isExpiredPaid
                                    ? _l(
                                        context,
                                        zh: '原会员已过期 · 当前按免费版额度运行',
                                        en: 'Previous plan expired · Running on Free quotas',
                                      )
                                    : _l(
                                        context,
                                        zh: '当前为免费方案 · 可使用兑换码升级',
                                        en: 'Free plan · Upgrade anytime with a code',
                                      ),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: isDark
                                      ? Colors.white60
                                      : const Color(0xFF5D7685),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text(
                      _l(context, zh: '当前每日 AI 额度', en: 'Your daily AI quotas'),
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: isDark
                            ? Colors.white70
                            : const Color(0xFF4E6674),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: _QuotaMiniTile(
                            label: _l(context, zh: '对话', en: 'Chat'),
                            value: '${activeLimits['chat'] ?? 30}',
                            accent: currentStyle.accent,
                            isDark: isDark,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _QuotaMiniTile(
                            label: _l(context, zh: '摘要', en: 'Summary'),
                            value: '${activeLimits['summary'] ?? 25}',
                            accent: currentStyle.accent,
                            isDark: isDark,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _QuotaMiniTile(
                            label: _l(context, zh: '识图', en: 'Vision'),
                            value: '${activeLimits['image'] ?? 15}',
                            accent: currentStyle.accent,
                            isDark: isDark,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _QuotaMiniTile(
                            label: _l(context, zh: '搜索', en: 'Web'),
                            value: '${activeLimits['web'] ?? 15}',
                            accent: currentStyle.accent,
                            isDark: isDark,
                          ),
                        ),
                      ],
                    ),
                    if (!isLoggedIn && authAvailable) ...[
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        child: GlassButton(
                          dimension: 44,
                          material: GlassMaterial.tinted,
                          tintColor: theme.colorScheme.primary,
                          foregroundColor: Colors.white,
                          onPressed: () =>
                              context.push(AppRoutes.settingsLogin),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.login_rounded, size: 18),
                              const SizedBox(width: 8),
                              Text(
                                _l(
                                  context,
                                  zh: '登录账号以开通或管理订阅',
                                  en: 'Sign in to manage membership',
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 22),

              // ── Tier Comparison Section ──
              Padding(
                padding: const EdgeInsets.only(left: 4, bottom: 10),
                child: Text(
                  _l(context, zh: '订阅方案对比', en: 'Compare plans'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: const Color(0xFF00AEEF),
                  ),
                ),
              ),
              for (final tierConfig in tiers) ...[
                _TierComparisonCard(
                  config: tierConfig,
                  isCurrent: isLoggedIn && tierConfig.tier == effectiveTier,
                  isDark: isDark,
                  localize: (zh, en) => _l(context, zh: zh, en: en),
                ),
                const SizedBox(height: 12),
              ],

              const SizedBox(height: 10),

              // ── Redeem Code Section ──
              Padding(
                padding: const EdgeInsets.only(left: 4, bottom: 10),
                child: Text(
                  _l(context, zh: '兑换码开通 / 续费', en: 'Redeem code'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: const Color(0xFF00AEEF),
                  ),
                ),
              ),
              GlassCard(
                borderRadius: 24,
                padding: const EdgeInsets.all(18),
                showShadow: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary.withValues(
                              alpha: 0.12,
                            ),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            Icons.confirmation_number_rounded,
                            size: 20,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _l(
                                  context,
                                  zh: '使用兑换码',
                                  en: 'Have a redemption code?',
                                ),
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                _l(
                                  context,
                                  zh: '同级会员自动顺延时长，升级后立即生效',
                                  en: 'Same tier extends expiry; upgrades apply immediately',
                                ),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: isDark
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
                    TextField(
                      key: const ValueKey('redeem-code-field'),
                      controller: _codeController,
                      enabled: isLoggedIn && !_redeeming,
                      textCapitalization: TextCapitalization.characters,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) {
                        if (isLoggedIn) _redeem();
                      },
                      onChanged: (_) {
                        if (_redeemError != null) {
                          setState(() => _redeemError = null);
                        }
                      },
                      decoration: InputDecoration(
                        hintText: isLoggedIn
                            ? 'MEM-XXXX-XXXX-XXXX'
                            : _l(
                                context,
                                zh: '请先登录账号后再输入兑换码',
                                en: 'Sign in first to redeem a code',
                              ),
                        errorText: _redeemError,
                        filled: true,
                        fillColor: isDark
                            ? Colors.white.withValues(alpha: 0.06)
                            : Colors.black.withValues(alpha: 0.04),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: GlassButton(
                        key: const ValueKey('redeem-code-submit'),
                        dimension: 46,
                        material: GlassMaterial.tinted,
                        tintColor: theme.colorScheme.primary,
                        foregroundColor: Colors.white,
                        onPressed: !isLoggedIn
                            ? (authAvailable
                                  ? () => context.push(AppRoutes.settingsLogin)
                                  : null)
                            : (_redeeming ? null : _redeem),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_redeeming)
                              const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            else
                              Icon(
                                isLoggedIn
                                    ? Icons.redeem_rounded
                                    : Icons.login_rounded,
                                size: 18,
                              ),
                            const SizedBox(width: 8),
                            Text(
                              !isLoggedIn
                                  ? _l(
                                      context,
                                      zh: '先去登录',
                                      en: 'Sign in first',
                                    )
                                  : _redeeming
                                  ? _l(context, zh: '兑换中…', en: 'Redeeming…')
                                  : _l(context, zh: '立即兑换', en: 'Redeem now'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuotaMiniTile extends StatelessWidget {
  final String label;
  final String value;
  final Color accent;
  final bool isDark;

  const _QuotaMiniTile({
    required this.label,
    required this.value,
    required this.accent,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: isDark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
              color: accent,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: isDark ? Colors.white60 : const Color(0xFF5D7685),
            ),
          ),
        ],
      ),
    );
  }
}

class _TierComparisonCard extends StatelessWidget {
  final SubscriptionTierConfig config;
  final bool isCurrent;
  final bool isDark;
  final String Function(String zh, String en) localize;

  const _TierComparisonCard({
    required this.config,
    required this.isCurrent,
    required this.isDark,
    required this.localize,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = MembershipTierStyle.of(config.tier);
    final isHighlighted = config.tier == 'pro';

    return GlassCard(
      borderRadius: 22,
      padding: const EdgeInsets.all(16),
      showShadow: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    colors: style.gradient,
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: Icon(style.icon, size: 18, color: Colors.white),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          localize(style.zhLabel, style.enLabel),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        if (isCurrent) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: style.accent.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              localize('当前方案', 'Current'),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: style.accent,
                              ),
                            ),
                          ),
                        ] else if (isHighlighted) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(
                                0xFFF59E0B,
                              ).withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              localize('推荐', 'Best'),
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFFD97706),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      localize(style.zhTagline, style.enTagline),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: isDark
                            ? Colors.white54
                            : const Color(0xFF6C8594),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _BenefitChip(
                text: localize(
                  '对话 ${config.chatDailyLimit}/日',
                  'Chat ${config.chatDailyLimit}/day',
                ),
                isDark: isDark,
              ),
              _BenefitChip(
                text: localize(
                  '摘要 ${config.summaryDailyLimit}/日',
                  'Summary ${config.summaryDailyLimit}/day',
                ),
                isDark: isDark,
              ),
              _BenefitChip(
                text: localize(
                  '识图 ${config.imageDailyLimit}/日',
                  'Vision ${config.imageDailyLimit}/day',
                ),
                isDark: isDark,
              ),
              _BenefitChip(
                text: localize(
                  '搜索 ${config.webDailyLimit}/日',
                  'Web ${config.webDailyLimit}/day',
                ),
                isDark: isDark,
              ),
              _BenefitChip(
                text: localize(
                  '并发 ${config.maxRunning} 运行 / ${config.maxActive} 活跃',
                  'Concurrency ${config.maxRunning} / ${config.maxActive}',
                ),
                isDark: isDark,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BenefitChip extends StatelessWidget {
  final String text;
  final bool isDark;

  const _BenefitChip({required this.text, required this.isDark});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.07)
            : const Color(0xFF0F172A).withValues(alpha: 0.045),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
