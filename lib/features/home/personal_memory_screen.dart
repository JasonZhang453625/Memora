import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config/routes.dart';
import '../../data/services/account_vault.dart';
import '../../data/services/memory_retriever.dart';
import '../../data/services/memory_sync_state.dart';
import '../../shared/providers/auth_provider.dart';
import '../../shared/providers/locale_provider.dart';
import '../../shared/widgets/glass_surface.dart';

String _title(bool zh) => zh ? '关于我' : 'About me';

class PersonalMemoryCard extends ConsumerWidget {
  const PersonalMemoryCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = ref.watch(stringsProvider).isChinese;
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: GlassCard(
        borderRadius: 22,
        child: Material(
          color: Colors.transparent,
          child: ListTile(
            key: const ValueKey('personal-memory-card'),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(22),
            ),
            leading: Icon(Icons.auto_awesome_rounded, color: colors.primary),
            title: Row(
              children: [
                Flexible(child: Text(_title(zh))),
                const SizedBox(width: 6),
                Icon(
                  Icons.push_pin_rounded,
                  size: 15,
                  color: colors.primary,
                  semanticLabel: zh ? '置顶' : 'Pinned',
                ),
              ],
            ),
            subtitle: Text(
              zh ? 'Memora 记住的关于你的事' : 'What Memora remembers about you',
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => context.push(AppRoutes.personalMemory),
          ),
        ),
      ),
    );
  }
}

typedef _Snapshot = ({List<MemoryFact> facts, bool disputed, bool paused});

// Reading this page must never initialize a learner or create sync events.
final _snapshot = FutureProvider.autoDispose.family<_Snapshot, String>((
  ref,
  account,
) async {
  final vault = AccountVault.current;
  final changes = MemorySyncState.changes
      .where((id) => id == account)
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(changes.cancel);
  final state = await MemorySyncState.read(vault, account);
  if (!identical(vault, AccountVault.current) || !vault.permits(account)) {
    throw StateError('Account changed');
  }
  final disputed = Set<String>.from(state['syncDisputed'] as List? ?? const []);
  final conflicts = state['syncConflicts'] as Map? ?? const {};
  final now = DateTime.now().millisecondsSinceEpoch;
  final facts = <MemoryFact>[];
  for (final entry in (state['facts'] as Map? ?? const {}).entries) {
    final key = entry.key as String;
    final id = MemorySyncState.item(account, key);
    if (disputed.contains(id) || conflicts.containsKey(id)) continue;
    final fact = MemoryFact.fromMap(key, entry.value as Map);
    if (!fact.expired(now)) facts.add(fact);
  }
  facts.sort((a, b) => b.at.compareTo(a.at));
  return (
    facts: facts,
    disputed: disputed.isNotEmpty || conflicts.isNotEmpty,
    paused: state['paused'] == true,
  );
});

class PersonalMemoryScreen extends ConsumerWidget {
  const PersonalMemoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final zh = s.isChinese;
    final account = ref.watch(
      currentSessionProvider.select((session) => session?.user.id),
    );
    return Scaffold(
      appBar: AppBar(title: Text(_title(zh))),
      body: SafeArea(
        child: account == null
            ? Center(
                child: FilledButton(
                  onPressed: () => context.push(AppRoutes.settingsLogin),
                  child: Text(
                    zh ? '登录后查看个人记忆' : 'Sign in to view personal memories',
                  ),
                ),
              )
            : ref
                  .watch(_snapshot(account))
                  .when(
                    skipLoadingOnRefresh: false,
                    loading: () =>
                        const Center(child: CircularProgressIndicator()),
                    error: (_, _) => Center(
                      child: TextButton(
                        onPressed: () => ref.invalidate(_snapshot(account)),
                        child: Text(s.retry),
                      ),
                    ),
                    data: (data) => ListView(
                      key: ValueKey(account),
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                      children: [
                        if (data.paused)
                          ListTile(
                            leading: const Icon(Icons.pause_circle_outline),
                            title: Text(
                              zh
                                  ? '长期记忆已暂停，已保存的内容仍会保留。'
                                  : 'Memory is paused. Saved memories are retained.',
                            ),
                          ),
                        if (data.disputed)
                          ListTile(
                            leading: const Icon(Icons.sync_problem_rounded),
                            title: Text(
                              zh ? '有记忆待确认' : 'Some memories need confirmation',
                            ),
                            subtitle: Text(
                              zh
                                  ? '可在对话中更正，或查看同步冲突。'
                                  : 'Correct it in chat or review sync conflicts.',
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () =>
                                context.push(AppRoutes.settingsSyncConflicts),
                          ),
                        if (data.facts.isNotEmpty)
                          GlassCard(
                            borderRadius: 22,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final (index, fact)
                                    in data.facts.indexed) ...[
                                  if (index != 0)
                                    const Divider(
                                      height: 1,
                                      indent: 18,
                                      endIndent: 18,
                                    ),
                                  Padding(
                                    padding: const EdgeInsets.all(18),
                                    child: Text(
                                      fact.evidence,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.bodyLarge,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          )
                        else if (!data.disputed)
                          Padding(
                            padding: const EdgeInsets.only(top: 48, bottom: 12),
                            child: Text(
                              zh ? '还没有个人记忆' : 'No personal memories yet',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.all(14),
                          child: Text(
                            zh
                                ? '想让我记住、更正或忘记什么，直接在对话里告诉我就好。'
                                : 'Ask me in chat to remember, correct, or forget something.',
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                          ),
                        ),
                      ],
                    ),
                  ),
      ),
    );
  }
}
