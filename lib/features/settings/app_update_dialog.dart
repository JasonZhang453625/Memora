import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/providers/app_update_provider.dart';
import '../../shared/providers/locale_provider.dart';
import '../../shared/utils/locale_strings.dart';
import '../../shared/widgets/glass_surface.dart';

bool _isAppUpdateDialogOpen = false;

bool get isAppUpdateDialogOpen => _isAppUpdateDialogOpen;

Future<void> showAppUpdateDialog(
  BuildContext context, {
  bool? barrierDismissible,
}) async {
  if (_isAppUpdateDialogOpen) return;
  final container = ProviderScope.containerOf(context, listen: false);
  final isMandatory = container.read(appUpdateControllerProvider).isMandatory;
  final allowDismiss = barrierDismissible ?? !isMandatory;

  _isAppUpdateDialogOpen = true;
  try {
    await showDialog<void>(
      context: context,
      barrierDismissible: allowDismiss,
      builder: (_) => const AppUpdateDialog(),
    );
  } finally {
    _isAppUpdateDialogOpen = false;
  }
}

class AppUpdateDialog extends ConsumerWidget {
  const AppUpdateDialog({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final state = ref.watch(appUpdateControllerProvider);
    final check = state.check;
    final manifest = check?.manifest;
    final artifact = state.effectiveArtifact;
    final isMandatory = state.isMandatory;
    final theme = Theme.of(context);
    final maxContentHeight = (MediaQuery.sizeOf(context).height * 0.52).clamp(
      200.0,
      460.0,
    );

    return PopScope(
      canPop: !isMandatory,
      child: AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        titlePadding: const EdgeInsets.fromLTRB(24, 24, 24, 12),
        contentPadding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
        actionsPadding: const EdgeInsets.fromLTRB(24, 4, 24, 22),
        actionsAlignment: MainAxisAlignment.spaceBetween,
        title: Text(
          isMandatory ? s.mandatoryUpdateTitle : s.newVersionAvailable,
        ),
        content: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 420,
            maxHeight: maxContentHeight,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (isMandatory) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer.withValues(
                        alpha: 0.45,
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      s.mandatoryUpdateNotice,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onErrorContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                if (check != null && manifest != null) ...[
                  Text('${s.currentVersion}：v${check.currentVersion}'),
                  const SizedBox(height: 4),
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '${s.latestVersion}：',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        TextSpan(
                          text:
                              'v${manifest.version} · '
                              '${formatUpdateBytes(artifact?.size ?? manifest.size)}',
                        ),
                      ],
                    ),
                  ),
                  if (manifest.releaseNotes.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text(
                      s.releaseNotes,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    ...manifest.releaseNotes.asMap().entries.map(
                      (entry) => Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          '${entry.key + 1}. ${entry.value}',
                          style: const TextStyle(height: 1.45),
                        ),
                      ),
                    ),
                  ],
                ],
                if (state.phase != AppUpdatePhase.available) ...[
                  const SizedBox(height: 16),
                  _UpdateProgress(state: state),
                ],
              ],
            ),
          ),
        ),
        actions: _buildActions(context, ref, state),
      ),
    );
  }

  List<Widget> _buildActions(
    BuildContext context,
    WidgetRef ref,
    AppUpdateState state,
  ) {
    final s = ref.read(stringsProvider);
    final controller = ref.read(appUpdateControllerProvider.notifier);
    final primary = Theme.of(context).colorScheme.primary;
    final isMandatory = state.isMandatory;

    switch (state.phase) {
      case AppUpdatePhase.available:
        return [
          if (!isMandatory)
            GlassButton(
              dimension: 42,
              material: GlassMaterial.clear,
              onPressed: () => Navigator.of(context).pop(),
              child: Text(s.cancel),
            )
          else
            const SizedBox.shrink(),
          GlassButton(
            dimension: 42,
            material: GlassMaterial.tinted,
            tintColor: primary,
            foregroundColor: Colors.white,
            onPressed: controller.startUpdate,
            child: Text(state.isCachedReady ? s.installNow : s.updateNow),
          ),
        ];
      case AppUpdatePhase.downloading:
        return [
          GlassButton(
            dimension: 40,
            material: GlassMaterial.clear,
            onPressed: () async {
              await controller.cancelUpdate();
              if (!isMandatory && context.mounted) {
                Navigator.of(context).pop();
              }
            },
            child: Text(s.cancel),
          ),
        ];
      case AppUpdatePhase.awaitingInstallPermission:
        return [
          if (!isMandatory)
            GlassButton(
              dimension: 40,
              material: GlassMaterial.clear,
              onPressed: () => Navigator.of(context).pop(),
              child: Text(s.later),
            ),
          GlassButton(
            dimension: 40,
            material: GlassMaterial.tinted,
            tintColor: primary,
            foregroundColor: Colors.white,
            onPressed: controller.requestInstallPermission,
            child: Text(s.allowInstall),
          ),
        ];
      case AppUpdatePhase.failed:
        return [
          if (!isMandatory)
            GlassButton(
              dimension: 40,
              material: GlassMaterial.clear,
              onPressed: () => Navigator.of(context).pop(),
              child: Text(s.later),
            ),
          GlassButton(
            dimension: 40,
            material: GlassMaterial.tinted,
            tintColor: primary,
            foregroundColor: Colors.white,
            onPressed: controller.startUpdate,
            child: Text(s.retry),
          ),
        ];
      case AppUpdatePhase.verifying:
      case AppUpdatePhase.installing:
      case AppUpdatePhase.idle:
      case AppUpdatePhase.checking:
      case AppUpdatePhase.upToDate:
        return const [];
    }
  }
}

class _UpdateProgress extends ConsumerWidget {
  final AppUpdateState state;

  const _UpdateProgress({required this.state});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final theme = Theme.of(context);

    switch (state.phase) {
      case AppUpdatePhase.downloading:
        final progress = state.downloadProgress;
        final percentText = progress == null
            ? s.downloadingUpdate
            : '${s.downloadingUpdate} ${(progress * 100).round()}%';
        final metricsText = _buildDownloadMetrics(state);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(percentText),
            if (metricsText != null) ...[
              const SizedBox(height: 4),
              Text(
                metricsText,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 8),
            LinearProgressIndicator(value: progress),
          ],
        );
      case AppUpdatePhase.verifying:
        return _BusyLabel(label: s.verifyingUpdate);
      case AppUpdatePhase.installing:
        return _BusyLabel(label: s.installingUpdate);
      case AppUpdatePhase.awaitingInstallPermission:
        return Text(s.allowInstallDesc);
      case AppUpdatePhase.failed:
        return Text(
          localizedUpdateError(s, state.errorCode),
          style: TextStyle(color: theme.colorScheme.error),
        );
      case AppUpdatePhase.available:
        if (state.errorCode != null) {
          return Text(
            localizedUpdateError(s, state.errorCode),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          );
        }
        if (state.isCachedReady) {
          return Text(
            s.updateReadyToInstall,
            style: theme.textTheme.bodySmall?.copyWith(
              color: const Color(0xFF2E9B62),
              fontWeight: FontWeight.w600,
            ),
          );
        }
        return const SizedBox.shrink();
      case AppUpdatePhase.idle:
      case AppUpdatePhase.checking:
      case AppUpdatePhase.upToDate:
        return const SizedBox.shrink();
    }
  }

  String? _buildDownloadMetrics(AppUpdateState state) {
    final parts = <String>[];
    final downloaded = state.downloadedBytes;
    final total = state.totalBytes;
    if (downloaded != null && total != null && total > 0) {
      parts.add('${formatUpdateBytes(downloaded)} / ${formatUpdateBytes(total)}');
    } else if (downloaded != null && downloaded > 0) {
      parts.add(formatUpdateBytes(downloaded));
    }
    final speed = state.bytesPerSecond;
    if (speed != null && speed > 0) {
      parts.add('${formatUpdateBytes(speed.round())}/s');
    }
    final eta = state.etaSeconds;
    if (eta != null && eta > 0) {
      parts.add('~${formatEta(eta)}');
    }
    if (parts.isEmpty) return null;
    return parts.join(' · ');
  }
}

class _BusyLabel extends StatelessWidget {
  final String label;

  const _BusyLabel({required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        const SizedBox(width: 10),
        Expanded(child: Text(label)),
      ],
    );
  }
}

String formatUpdateBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }
  final mib = bytes / (1024 * 1024);
  return '${mib.toStringAsFixed(1)} MB';
}

String formatEta(int seconds) {
  if (seconds < 60) return '${seconds}s';
  final minutes = seconds ~/ 60;
  final remSeconds = seconds % 60;
  return remSeconds == 0 ? '${minutes}m' : '${minutes}m ${remSeconds}s';
}

String localizedUpdateError(LocaleStrings s, String? errorCode) {
  return switch (errorCode) {
    'network-timeout' => s.updateErrorTimeout,
    'insufficient-storage' => s.updateErrorStorage,
    'verification-failed' => s.updateErrorVerification,
    'signature-mismatch' => s.updateErrorSignature,
    'manifest-signature-invalid' => s.updateErrorManifestSignature,
    'install-cancelled' => s.updateErrorInstallCancelled,
    'install-incompatible' => s.updateErrorInstallIncompatible,
    'install-not-completed' => s.updateErrorInstallNotCompleted,
    'install-permission-check-failed' ||
    'permission-settings-failed' => s.updateErrorPermission,
    'download-failed' => s.updateErrorDownload,
    _ when errorCode != null && errorCode.startsWith('download-http-') =>
      s.updateErrorDownload,
    _ => s.updateFailed,
  };
}
