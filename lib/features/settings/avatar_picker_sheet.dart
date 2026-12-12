import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/avatar_presets.dart';
import '../../shared/providers/settings_providers.dart';
import '../../shared/widgets/account_avatar.dart';

/// Bottom sheet that lets the user pick a built-in avatar.
Future<void> showAvatarPickerSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => const AvatarPickerSheet(),
  );
}

class AvatarPickerSheet extends ConsumerWidget {
  const AvatarPickerSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final zh = Localizations.localeOf(
      context,
    ).languageCode.toLowerCase().startsWith('zh');
    final selected = ref.watch(avatarIdProvider);

    Future<void> select(String id) async {
      await ref.read(settingsProvider.notifier).setAvatarId(id);
      if (context.mounted) Navigator.of(context).pop();
    }

    final options = <_AvatarOption>[
      _AvatarOption(
        id: kDefaultAvatarId,
        label: zh ? '默认' : 'Default',
      ),
      for (final preset in kAvatarPresets)
        _AvatarOption(id: preset.id, label: preset.name(zh: zh)),
    ];

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            zh ? '选择头像' : 'Choose avatar',
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 16),
          GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 16,
            crossAxisSpacing: 12,
            childAspectRatio: 0.92,
            children: [
              for (final option in options)
                _AvatarTile(
                  option: option,
                  selected: option.id == selected ||
                      (avatarPresetById(selected) == null &&
                          option.id == kDefaultAvatarId),
                  onTap: () => select(option.id),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AvatarOption {
  final String id;
  final String label;
  const _AvatarOption({required this.id, required this.label});
}

class _AvatarTile extends StatelessWidget {
  final _AvatarOption option;
  final bool selected;
  final VoidCallback onTap;

  const _AvatarTile({
    required this.option,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    return Semantics(
      button: true,
      selected: selected,
      label: option.label,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? primary : Colors.transparent,
                  width: 2.5,
                ),
              ),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  AccountAvatar(size: 72, previewId: option.id),
                  if (selected)
                    Positioned(
                      right: -2,
                      bottom: -2,
                      child: Container(
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          color: primary,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: theme.colorScheme.surface,
                            width: 2,
                          ),
                        ),
                        child: const Icon(
                          Icons.check_rounded,
                          size: 14,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              option.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? primary : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
