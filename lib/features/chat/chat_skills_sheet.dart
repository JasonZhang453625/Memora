import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/services/hosted_agent_service.dart';
import '../../shared/utils/locale_strings.dart';
import '../../shared/utils/skill_descriptions.dart';

/// A Skill picker. Tapping a row inserts a mention in the current draft, while
/// tapping the trailing chevron opens a detail dialog describing the skill.
class ChatSkillsSheet extends StatefulWidget {
  final LocaleStrings s;
  final Future<HostedAgentSkillCatalog> Function() loadCatalog;
  final HostedAgentSkillCatalog? initialCatalog;

  const ChatSkillsSheet({
    super.key,
    required this.s,
    required this.loadCatalog,
    this.initialCatalog,
  });

  @override
  State<ChatSkillsSheet> createState() => _ChatSkillsSheetState();
}

class _ChatSkillsSheetState extends State<ChatSkillsSheet> {
  HostedAgentSkillCatalog? _catalog;
  bool _loading = false;
  bool _hasError = false;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _catalog = widget.initialCatalog;
    unawaited(_loadCatalog());
  }

  Future<void> _loadCatalog() async {
    final generation = ++_loadGeneration;
    if (_catalog == null) {
      setState(() {
        _loading = true;
        _hasError = false;
      });
    }
    try {
      final result = await widget.loadCatalog();
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _catalog = result;
        _loading = false;
        _hasError = false;
      });
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loading = false;
        if (_catalog == null) {
          _hasError = true;
        }
      });
    }
  }

  Future<void> _showSkillDetail(HostedAgentSkill skill) async {
    final theme = Theme.of(context);
    final zh = widget.s.isChinese;
    final visual = _skillVisual(skill.name, theme.colorScheme);
    final title = localizedSkillTitle(widget.s, name: skill.name);
    final description = localizedSkillDescription(
      widget.s,
      name: skill.name,
      description: skill.description,
    );
    final useSkill = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        titlePadding: const EdgeInsets.fromLTRB(22, 22, 22, 12),
        contentPadding: const EdgeInsets.fromLTRB(22, 0, 22, 16),
        actionsPadding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
        title: Row(
          children: [
            _SkillIconBadge(visual: visual, size: 42, iconSize: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 400,
            maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.45,
          ),
          child: SingleChildScrollView(
            child: Text(
              description,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 15,
                height: 1.55,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(zh ? '关闭' : 'Close'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(zh ? '使用技能' : 'Use skill'),
          ),
        ],
      ),
    );
    if (useSkill == true && mounted) {
      Navigator.of(context).pop(skill);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final zh = widget.s.isChinese;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final bottomSafe = MediaQuery.viewPaddingOf(context).bottom;
    final sheetHeight = math.min(screenHeight * 0.68, 560.0 + bottomSafe);

    Widget buildBody() {
      if (_catalog == null && _loading) {
        return const Center(
          key: ValueKey('chat-skills-loading'),
          child: CircularProgressIndicator.adaptive(),
        );
      }
      if (_catalog == null && _hasError) {
        return Center(
          key: const ValueKey('chat-skills-error'),
          child: TextButton(
            key: const ValueKey('chat-skills-retry'),
            onPressed: () => unawaited(_loadCatalog()),
            child: Text('${widget.s.chatSkillsLoadFailed} · ${widget.s.retry}'),
          ),
        );
      }
      final skills = (_catalog?.skills ?? const <HostedAgentSkill>[])
          .where((skill) => isVisibleSkill(skill.name))
          .toList(growable: false);
      if (skills.isEmpty) {
        return Center(
          key: const ValueKey('chat-skills-empty'),
          child: Text(widget.s.chatSkillsEmpty),
        );
      }
      return ListView.separated(
        key: const ValueKey('chat-skills-list'),
        padding: EdgeInsets.zero,
        itemCount: skills.length,
        separatorBuilder: (_, _) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          final skill = skills[index];
          final visual = _skillVisual(skill.name, theme.colorScheme);
          return Material(
            color: dark
                ? Colors.white.withValues(alpha: 0.06)
                : theme.colorScheme.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(
                color: dark
                    ? Colors.white.withValues(alpha: 0.10)
                    : theme.colorScheme.outline.withValues(alpha: 0.22),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    key: ValueKey('chat-skill-${skill.name}'),
                    onTap: () => Navigator.of(context).pop(skill),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 14, 8, 14),
                      child: Row(
                        children: [
                          _SkillIconBadge(
                            visual: visual,
                            size: 44,
                            iconSize: 23,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Text(
                              localizedSkillTitle(widget.s, name: skill.name),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                IconButton(
                  key: ValueKey('chat-skill-info-${skill.name}'),
                  tooltip: zh ? '查看技能介绍' : 'Skill details',
                  onPressed: () => _showSkillDetail(skill),
                  icon: Icon(
                    Icons.chevron_right_rounded,
                    size: 24,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 4),
              ],
            ),
          );
        },
      );
    }

    return SizedBox(
      height: sheetHeight,
      width: double.infinity,
      child: Material(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          maintainBottomViewPadding: true,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.28,
                      ),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                Text(
                  widget.s.chatSkillsTitle,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    switchInCurve: Curves.easeOut,
                    switchOutCurve: Curves.easeOut,
                    child: buildBody(),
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

class _SkillVisual {
  final IconData icon;
  final Color color;

  const _SkillVisual({required this.icon, required this.color});
}

_SkillVisual _skillVisual(String name, ColorScheme colors) {
  switch (name.trim().toLowerCase()) {
    case 'office':
      return const _SkillVisual(
        icon: Icons.description_rounded,
        color: Color(0xFF2563EB),
      );
    case 'memora-assistant':
      return _SkillVisual(
        icon: Icons.auto_awesome_rounded,
        color: colors.primary,
      );
    case 'web-research':
      return const _SkillVisual(
        icon: Icons.travel_explore_rounded,
        color: Color(0xFF0284C7),
      );
    case 'memory-brief':
      return const _SkillVisual(
        icon: Icons.summarize_rounded,
        color: Color(0xFF0D9488),
      );
    case 'active-recall':
      return const _SkillVisual(
        icon: Icons.quiz_rounded,
        color: Color(0xFFDB2777),
      );
    case 'related-memories':
      return const _SkillVisual(
        icon: Icons.hub_rounded,
        color: Color(0xFF4F46E5),
      );
    case 'writing':
      return const _SkillVisual(
        icon: Icons.edit_note_rounded,
        color: Color(0xFF0EA5E9),
      );
    default:
      return _SkillVisual(icon: Icons.extension_rounded, color: colors.primary);
  }
}

class _SkillIconBadge extends StatelessWidget {
  final _SkillVisual visual;
  final double size;
  final double iconSize;

  const _SkillIconBadge({
    required this.visual,
    required this.size,
    required this.iconSize,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: visual.color.withValues(alpha: dark ? 0.22 : 0.12),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Icon(visual.icon, size: iconSize, color: visual.color),
    );
  }
}
