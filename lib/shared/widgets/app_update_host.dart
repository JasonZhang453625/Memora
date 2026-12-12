import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../config/routes.dart';
import '../../features/settings/app_update_dialog.dart';
import '../providers/app_update_provider.dart';
import '../providers/connectivity_provider.dart';

/// Orchestrates app-lifetime update checks:
/// - Runs one silent check on startup.
/// - Re-checks when connectivity returns after a failed/missed check.
/// - Resumes pending permission/install flows and throttled checks on app resume.
/// - Automatically prompts when a mandatory update is detected.
class AppUpdateHost extends ConsumerStatefulWidget {
  final Widget child;

  const AppUpdateHost({super.key, required this.child});

  @override
  ConsumerState<AppUpdateHost> createState() => _AppUpdateHostState();
}

class _AppUpdateHostState extends ConsumerState<AppUpdateHost>
    with WidgetsBindingObserver {
  bool _checkStarted = false;
  bool _mandatoryPromptQueued = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _checkStarted) return;
      _checkStarted = true;
      unawaited(
        ref
            .read(appUpdateControllerProvider.notifier)
            .checkForUpdate(manual: false),
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(
        ref.read(appUpdateControllerProvider.notifier).handleAppResumed(),
      );
    }
  }

  void _maybePromptMandatory(AppUpdateState state) {
    if (!state.isMandatory || !state.hasUpdate) return;
    if (isAppUpdateDialogOpen || _mandatoryPromptQueued) return;
    _mandatoryPromptQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _mandatoryPromptQueued = false;
      if (!mounted || isAppUpdateDialogOpen) return;
      final currentState = ref.read(appUpdateControllerProvider);
      if (!currentState.isMandatory || !currentState.hasUpdate) return;
      final navContext = rootNavigatorKey.currentContext;
      if (navContext == null || !navContext.mounted) return;
      unawaited(showAppUpdateDialog(navContext, barrierDismissible: false));
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<bool>>(connectivityProvider, (previous, next) {
      final wasOnline = previous?.valueOrNull ?? true;
      final isOnline = next.valueOrNull ?? false;
      if (!wasOnline && isOnline) {
        unawaited(
          ref.read(appUpdateControllerProvider.notifier).checkIfStale(),
        );
      }
    });

    ref.listen<AppUpdateState>(appUpdateControllerProvider, (previous, next) {
      _maybePromptMandatory(next);
    });

    return widget.child;
  }
}
