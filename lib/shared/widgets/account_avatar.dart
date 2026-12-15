import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../data/models/avatar_presets.dart';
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

/// Circular Memora logo rendering used as the default avatar.
class MemoraDefaultAvatar extends StatelessWidget {
  final double size;

  const MemoraDefaultAvatar({super.key, this.size = 32});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ClipOval(
      child: Container(
        width: size,
        height: size,
        color: dark ? const Color(0xFFF3F8FF) : Colors.white,
        padding: EdgeInsets.all(size * 0.14),
        child: Image.asset(
          'assets/branding/memora_logo.png',
          fit: BoxFit.contain,
          semanticLabel: 'Memora',
        ),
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

    return MemoraDefaultAvatar(size: size);
  }
}
