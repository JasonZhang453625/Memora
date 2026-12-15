import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';

import '../../config/backend_config.dart';
import '../../config/routes.dart';
import '../../data/services/auth_service.dart';
import '../../shared/providers/auth_provider.dart';
import '../../shared/utils/snackbar_helpers.dart';
import 'redeem_action.dart';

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

  String get shortName => enLabel.replaceFirst('Memora ', '');

  String get illustration => switch (tier) {
    'plus' => 'assets/branding/membership_sail.svg',
    'pro' => 'assets/branding/membership_lighthouse.svg',
    _ => 'assets/branding/membership_boat.svg',
  };

  static MembershipTierStyle of(String tier) {
    switch (tier.toLowerCase()) {
      case 'pro':
        return const MembershipTierStyle(
          tier: 'pro',
          zhLabel: 'Memora Pro',
          enLabel: 'Memora Pro',
          zhBadge: 'PRO 会员',
          enBadge: 'PRO',
          zhTagline: '同时推进多项研究，处理更多资料',
          enTagline: 'Run more research tasks at once.',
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
          zhTagline: '适合每天大量阅读、整理笔记的你',
          enTagline: 'More room for daily reading and research.',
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
          zhTagline: '收藏日常灵感，用 AI 整理本地知识库',
          enTagline: 'Save ideas and organize your library with AI.',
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

String _l(BuildContext context, {required String zh, required String en}) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

class _SubscriptionScreenState extends ConsumerState<SubscriptionScreen> {
  String? _preview;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted && ref.read(isLoggedInProvider)) {
        ref.read(authControllerProvider.notifier).refreshProfile();
      }
    });
  }

  Future<void> _openRedeem() async {
    final redeemed = await _showSheet<bool>(
      context,
      const _RedeemForm(),
      draggable: false,
    );
    if (!mounted || redeemed != true) return;
    setState(() => _preview = null);
    final style = MembershipTierStyle.of(
      ref.read(currentEffectiveTierProvider),
    );
    showAppSnackBar(
      context,
      message: _l(
        context,
        zh: '兑换成功，当前方案：${style.zhLabel}',
        en: 'Redeemed! Active plan: ${style.enLabel}',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final loggedIn = ref.watch(isLoggedInProvider);
    final current = ref.watch(currentEffectiveTierProvider);
    final subscription = ref.watch(currentSubscriptionProvider);
    final configs = ref.watch(subscriptionTiersProvider).valueOrNull;
    final tiers = configs == null || configs.isEmpty
        ? SubscriptionTierConfig.defaults
        : configs;
    final selected = tiers.firstWhere(
      (t) => t.tier == (_preview ?? current),
      orElse: () => tiers.first,
    );
    final style = MembershipTierStyle.of(selected.tier);
    final limits = loggedIn ? subscription?.limits : null;
    final muted = colors.onSurface.withValues(alpha: .67);
    final available = loggedIn || BackendConfig.isConfigured;
    final expiresAt =
        subscription?.expiresAt ??
        ref.watch(currentUserProvider)?.planExpiresAt;
    final currentPlan = MembershipTierStyle.of(current).shortName;
    String status = zh ? '当前方案 · $currentPlan' : 'Current plan · $currentPlan';
    if (loggedIn && current != 'free') {
      final date = DateTime.tryParse(expiresAt ?? '')?.toLocal();
      final expiry = date == null
          ? expiresAt
          : MaterialLocalizations.of(context).formatShortDate(date);
      status += '  ·  ';
      status += expiry == null || expiry.isEmpty
          ? (zh ? '长期有效' : 'No expiration')
          : (zh ? '$expiry 到期' : 'Expires $expiry');
    } else if (loggedIn && (subscription?.isExpiredPaid ?? false)) {
      status = zh ? '原订阅已到期，当前使用 Free' : 'Previous plan expired · Now on Free';
    } else if (!loggedIn) {
      status = !available
          ? (zh ? '暂时无法登录' : 'Sign-in is unavailable')
          : (zh
                ? '当前使用 Free，登录后可用兑换码升级'
                : 'On Free · Sign in to upgrade with a code');
    }

    final compact = MediaQuery.sizeOf(context).height < 790;
    return Scaffold(
      backgroundColor: colors.surface,
      appBar: AppBar(
        title: Text(
          zh ? '会员与订阅' : 'Membership & Plans',
          style: theme.textTheme.titleMedium?.copyWith(
            fontSize: 18,
            fontWeight: FontWeight.w600,
          ),
        ),
        centerTitle: true,
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
      ),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.symmetric(
                    horizontal: MediaQuery.sizeOf(context).width < 360
                        ? 18
                        : 28,
                  ),
                  sliver: SliverList.list(
                    children: [
                      SizedBox(height: compact ? 8 : 16),
                      _PlanSwitch(
                        tiers: tiers,
                        selected: selected.tier,
                        onChanged: (value) => setState(() => _preview = value),
                      ),
                      SizedBox(height: compact ? 16 : 28),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        child: SvgPicture.asset(
                          style.illustration,
                          key: ValueKey(style.tier),
                          height: compact ? 88 : 114,
                          excludeFromSemantics: true,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Semantics(
                        header: true,
                        liveRegion: true,
                        child: Text(
                          zh ? style.zhLabel : style.enLabel,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineLarge?.copyWith(
                            fontSize: 34,
                            color: colors.onSurface,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -1.3,
                            height: 1.15,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        zh ? style.zhTagline : style.enTagline,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: muted,
                          fontSize: 16,
                        ),
                      ),
                      SizedBox(height: compact ? 12 : 20),
                      _Benefits(
                        tiers: [selected],
                        current: current,
                        limits: limits,
                        compact: compact,
                        onCompare: () => _showSheet<void>(
                          context,
                          _ComparisonSheet(
                            tiers: tiers,
                            current: current,
                            limits: limits,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        22,
                        24,
                        22,
                        compact ? 12 : 20,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          FilledButton(
                            key: const ValueKey('membership-action'),
                            style: _actionStyle(colors),
                            onPressed: loggedIn
                                ? _openRedeem
                                : available
                                ? () => context.push(AppRoutes.settingsLogin)
                                : null,
                            child: Text(
                              loggedIn
                                  ? (zh ? '使用兑换码' : 'Redeem code')
                                  : (zh ? '登录以管理订阅' : 'Sign in to manage plan'),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            status,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: muted,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                    ),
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

class _PlanSwitch extends StatelessWidget {
  const _PlanSwitch({
    required this.tiers,
    required this.selected,
    required this.onChanged,
  });
  final List<SubscriptionTierConfig> tiers;
  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final index = tiers.indexWhere((tier) => tier.tier == selected);
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 292),
        padding: const EdgeInsets.all(4),
        decoration: ShapeDecoration(
          shape: const StadiumBorder(),
          color: colors.onSurface.withValues(alpha: .06),
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: AnimatedAlign(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                alignment: Alignment(
                  tiers.length == 1 ? 0 : 2 * index / (tiers.length - 1) - 1,
                  0,
                ),
                child: FractionallySizedBox(
                  widthFactor: 1 / tiers.length,
                  heightFactor: 1,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      shape: const StadiumBorder(),
                      color: colors.surface,
                      shadows: [
                        BoxShadow(
                          color: colors.shadow.withValues(alpha: .09),
                          blurRadius: 5,
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Row(
              children: [
                for (final tier in tiers)
                  Expanded(
                    child: Semantics(
                      selected: selected == tier.tier,
                      child: TextButton(
                        onPressed: () => onChanged(tier.tier),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 40),
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          foregroundColor: colors.onSurface.withValues(
                            alpha: tier.tier == selected ? 1 : .65,
                          ),
                          textStyle: TextStyle(
                            fontSize: 17,
                            fontWeight: tier.tier == selected
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            MembershipTierStyle.of(tier.tier).shortName,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

ButtonStyle _actionStyle(ColorScheme colors) => FilledButton.styleFrom(
  backgroundColor: colors.onSurface,
  foregroundColor: colors.surface,
  minimumSize: const Size(0, 54),
  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
);

class _Benefits extends StatelessWidget {
  const _Benefits({
    required this.tiers,
    required this.current,
    required this.limits,
    required this.compact,
    this.onCompare,
  });
  final List<SubscriptionTierConfig> tiers;
  final String current;
  final Map<String, int>? limits;
  final bool compact;
  final VoidCallback? onCompare;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final comparing = onCompare == null;
    final accent = theme.brightness == Brightness.dark
        ? const Color(0xFF76D4FF)
        : const Color(0xFF006FB5);
    final muted = colors.onSurface.withValues(alpha: .65);
    final rows = [
      (CupertinoIcons.chat_bubble, zh ? 'AI 对话' : 'AI chats', 'chat'),
      (CupertinoIcons.doc_text, zh ? '文章摘要' : 'Summaries', 'summary'),
      (CupertinoIcons.photo, zh ? '图片识别' : 'Images', 'image'),
      (CupertinoIcons.globe, zh ? '联网搜索' : 'Web searches', 'web'),
      (CupertinoIcons.bolt, zh ? '同时运行' : 'Running tasks', 'running'),
      (CupertinoIcons.square_stack, zh ? '活跃任务' : 'Active tasks', 'active'),
    ];
    final labelStyle = theme.textTheme.bodyLarge!.copyWith(
      fontSize: comparing ? 15 : 17,
      color: colors.onSurface,
      letterSpacing: 0,
    );
    final caption = labelStyle.copyWith(
      color: muted,
      fontSize: 15,
      fontWeight: FontWeight.w500,
    );

    Widget row(int i) {
      final header = i < 0;
      final label = header ? (zh ? '每日额度' : 'Daily limits') : rows[i].$2;
      final key = header ? '' : rows[i].$3;
      Widget cell(SubscriptionTierConfig tier) {
        final isCurrent = tier.tier == current;
        final plan = MembershipTierStyle.of(tier.tier).shortName;
        final value = switch (key) {
          'running' => tier.maxRunning,
          'active' => tier.maxActive,
          _ => (isCurrent ? (limits?[key]) : null) ?? tier.limits[key] ?? 0,
        };
        final unit = !comparing && zh ? (i < 4 ? ' 次' : ' 个') : '';
        final text = Text(
          header ? plan : '$value$unit',
          semanticsLabel: comparing && !header ? '$plan $label $value' : null,
          textAlign: TextAlign.center,
          style: labelStyle.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
            fontWeight: FontWeight.w500,
            color: comparing && isCurrent ? accent : colors.onSurface,
          ),
        );
        return comparing
            ? Expanded(
                child: FittedBox(fit: BoxFit.scaleDown, child: text),
              )
            : text;
      }

      if (header && !comparing) {
        return Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          children: [
            Text(label, style: caption),
            TextButton(
              key: const ValueKey('compare-plans'),
              onPressed: onCompare,
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                foregroundColor: accent,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      zh ? '方案对比' : 'Compare plans',
                      style: const TextStyle(fontSize: 15),
                    ),
                  ),
                  const SizedBox(width: 3),
                  const Icon(CupertinoIcons.chevron_right, size: 14),
                ],
              ),
            ),
          ],
        );
      }
      return ConstrainedBox(
        constraints: BoxConstraints(minHeight: compact ? 43 : 49),
        child: Row(
          children: [
            if (!header && !comparing) ...[
              Icon(
                rows[i].$1,
                size: 21,
                color: colors.onSurface.withValues(alpha: .82),
              ),
              const SizedBox(width: 14),
            ],
            Expanded(
              flex: comparing ? 2 : 1,
              child: Text(label, style: header ? caption : labelStyle),
            ),
            for (final tier in tiers) cell(tier),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row(-1),
        for (int i = 0; i < rows.length; i++) ...[
          if (i == 4)
            Divider(
              height: compact ? 15 : 21,
              color: colors.onSurface.withValues(alpha: .1),
            ),
          row(i),
        ],
      ],
    );
  }
}

class _ComparisonSheet extends StatelessWidget {
  const _ComparisonSheet({
    required this.tiers,
    required this.current,
    required this.limits,
  });
  final List<SubscriptionTierConfig> tiers;
  final String current;
  final Map<String, int>? limits;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final name = MembershipTierStyle.of(current).shortName;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(zh ? '方案对比' : 'Compare plans', style: theme.textTheme.titleLarge),
        const SizedBox(height: 6),
        Text(
          zh ? '当前方案 · $name' : 'Current plan · $name',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 18),
        _Benefits(
          tiers: tiers,
          current: current,
          limits: limits,
          compact: true,
        ),
        const SizedBox(height: 16),
        Text(
          zh
              ? '活跃任务包括正在运行、排队中和等待设备响应的任务。'
              : 'Active tasks include those running, queued or waiting for your device.',
          style: theme.textTheme.bodyMedium,
        ),
      ],
    );
  }
}

Future<T?> _showSheet<T>(
  BuildContext context,
  Widget child, {
  bool draggable = true,
}) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: draggable,
  enableDrag: draggable,
  backgroundColor: Theme.of(context).colorScheme.surface,
  builder: (context) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        24,
        0,
        24,
        MediaQuery.viewInsetsOf(context).bottom + 24,
      ),
      child: child,
    ),
  ),
);

class _RedeemForm extends ConsumerStatefulWidget {
  const _RedeemForm();
  @override
  ConsumerState<_RedeemForm> createState() => _RedeemFormState();
}

class _RedeemFormState extends ConsumerState<_RedeemForm>
    with TickerProviderStateMixin {
  late final _merge = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  late final _success = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1450),
  );
  final _wave = OverlayPortalController();
  final _button = GlobalKey();
  bool _done = false;
  final _codeController = TextEditingController();
  bool _redeeming = false;
  String? _redeemError;

  @override
  void dispose() {
    _merge.dispose();
    _success.dispose();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _redeem() async {
    if (_redeeming || !ref.read(isLoggedInProvider)) return;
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

    FocusScope.of(context).unfocus();
    final reduced = MediaQuery.disableAnimationsOf(context);
    final merging = _merge.forward(from: reduced ? 1 : _merge.value);
    try {
      await ref
          .read(authControllerProvider.notifier)
          .redeemSubscriptionCode(code);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _redeeming = false;
        _merge.reverse();
        _redeemError = error.toString();
      });
      return;
    }
    try {
      if (!mounted) return;
      await merging.orCancel;
      if (!mounted) return;
      setState(() => _done = true);
      if (!reduced) {
        _wave.show();
        await _success.forward().orCancel;
        if (!mounted) return;
        _wave.hide();
      }
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(true);
      }
    } on TickerCanceled {
      // The sheet was disposed while animating.
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final enabled = !_redeeming && ref.watch(isLoggedInProvider);
    return PopScope<bool>(
      canPop: !_redeeming,
      child: Padding(
        padding: const EdgeInsets.only(top: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _l(context, zh: '兑换会员', en: 'Redeem membership'),
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 18),
            Text(
              _l(
                context,
                zh: '同级续费自动顺延，升级立即生效',
                en: 'Renewals extend your plan. Upgrades start immediately.',
              ),
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 18),
            TextField(
              key: const ValueKey('redeem-code-field'),
              controller: _codeController,
              enabled: enabled,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              textInputAction: TextInputAction.done,
              autocorrect: false,
              onSubmitted: (_) => _redeem(),
              onChanged: (_) {
                if (_redeemError != null) setState(() => _redeemError = null);
              },
              decoration: InputDecoration(
                labelText: _l(context, zh: '兑换码', en: 'Redemption code'),
                hintText: 'MEM-XXXX-XXXX-XXXX',
                errorText: _redeemError,
                errorMaxLines: 4,
              ),
            ),
            const SizedBox(height: 18),
            OverlayPortal(
              controller: _wave,
              overlayChildBuilder: (context) {
                final box =
                    _button.currentContext!.findRenderObject()! as RenderBox;
                final overlay =
                    Overlay.of(context).context.findRenderObject()!
                        as RenderBox;
                final origin = box.localToGlobal(
                  box.size.center(Offset.zero),
                  ancestor: overlay,
                );
                return Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: RedemptionWave(origin, _success),
                    ),
                  ),
                );
              },
              child: RedeemAction(
                key: _button,
                merge: _merge,
                success: _success,
                pending: _redeeming && !_done,
                done: _done,
                onTap: enabled ? _redeem : null,
                label: _done
                    ? _l(context, zh: '兑换成功', en: 'Redeemed')
                    : _redeeming
                    ? _l(context, zh: '兑换中…', en: 'Redeeming…')
                    : _l(context, zh: '立即兑换', en: 'Redeem now'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
