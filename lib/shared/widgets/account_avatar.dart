import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../data/models/avatar_presets.dart';
import '../providers/auth_provider.dart';
import '../providers/settings_providers.dart';

/// Circular SVG rendering of a built-in [AvatarPreset].
class AvatarPresetImage extends StatelessWidget {
  final AvatarPreset preset;
  final double size;

  const AvatarPresetImage({super.key, required this.preset, this.size = 32});

  @override
  Widget build(BuildContext context) {
    return ClipOval(
      child: SvgPicture.asset(
        preset.asset,
        width: size,
        height: size,
        fit: BoxFit.cover,
        semanticsLabel: preset.enName,
      ),
    );
  }
}

class AccountAvatar extends ConsumerWidget {
  final double size;

  /// Overrides the saved avatar (used by the picker to preview options).
  /// An empty string previews the default avatar.
  final String? previewId;
  const AccountAvatar({super.key, this.size = 32, this.previewId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preset = avatarPresetById(
      previewId ?? ref.watch(avatarIdProvider),
    );
    if (preset != null) {
      return AvatarPresetImage(preset: preset, size: size);
    }

    final loggedIn = ref.watch(isLoggedInProvider);
    final email = ref.watch(currentEmailProvider)?.trim() ?? '';
    final displayName = loggedIn
        ? (ref.watch(currentDisplayNameProvider) ?? '')
        : ref.watch(localDisplayNameProvider).trim();
    final initialSource = displayName.isNotEmpty
        ? displayName
        : (loggedIn ? email : '');
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          colors: [primary, primary.withValues(alpha: 0.6)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      alignment: Alignment.center,
      child: initialSource.isNotEmpty
          ? Text(
              initialSource.characters.first.toUpperCase(),
              style: TextStyle(
                fontSize: size * 0.42,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            )
          : Icon(Icons.person_rounded, size: size / 2, color: Colors.white),
    );
  }
}
