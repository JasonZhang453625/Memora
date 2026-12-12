import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/app_update_provider.dart';
import '../providers/locale_provider.dart';
import 'glass_surface.dart';

const _updateGreen = Color(0xFF2E9B62);

/// A compact update entry point visible when an unignored (or mandatory)
/// release is available, including while its download/install flow is active.
class AppUpdateButton extends ConsumerWidget {
  final VoidCallback onPressed;
  final double size;

  const AppUpdateButton({super.key, required this.onPressed, this.size = 48});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(appUpdateControllerProvider);
    if (!state.shouldShowBadge) {
      return const SizedBox.shrink();
    }

    final s = ref.watch(stringsProvider);
    final isDownloading = state.phase == AppUpdatePhase.downloading;
    final progress = state.downloadProgress;

    return GlassButton(
      key: const ValueKey('app-update-button'),
      iconOnly: true,
      dimension: size,
      material: GlassMaterial.tinted,
      tintColor: _updateGreen,
      foregroundColor: Colors.white,
      tooltip: state.isCachedReady ? s.installNow : s.updateNow,
      onPressed: onPressed,
      child: isDownloading
          ? SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                value: progress,
                strokeWidth: 2.4,
                color: Colors.white,
                backgroundColor: Colors.white24,
              ),
            )
          : const Icon(
              Icons.system_update_alt_rounded,
              size: 22,
              color: Colors.white,
            ),
    );
  }
}
