import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'app.dart';
import 'config/backend_config.dart';
import 'config/routes.dart';
import 'data/services/account_vault.dart';
import 'data/services/auth_service.dart';
import 'data/services/hosted_ai_capabilities.dart';
import 'shared/providers/auth_provider.dart';
import 'shared/providers/settings_providers.dart';
import 'shared/utils/app_log.dart';
import 'shared/widgets/glass_surface.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  AppLog.installGlobalHandlers();

  BackendConfig.validate();

  // Warm the shared Liquid Glass fragment shader asynchronously so opening the
  // drawer or glass controls for the first time never stalls on compilation.
  unawaited(GlassShaderPrograms.loadSurface());

  await Hive.initFlutter();
  final runtime = AccountRuntime(AuthService());
  await runtime.start();
  runApp(runtime.host(const App()));
}

/// Keep authentication device-wide. Every account, including the signed-out
/// user, gets a fresh provider graph and navigation stack.
class AccountRuntime {
  AccountRuntime(this.auth);
  final AuthService auth;
  final active = ValueNotifier<ProviderContainer?>(null);

  Future<void> start() async => _open(await auth.loadSession());

  Future<void> _open(AuthSession? session) async {
    await AccountVault.select(session?.user.id);
    await AppLog.init();
    final container = ProviderContainer(
      overrides: [
        authServiceProvider.overrideWithValue(auth),
        authControllerProvider.overrideWith(
          (ref) => AuthController(
            auth,
            initialSession: session,
            switchVault: _switch,
          ),
        ),
      ],
    );
    await container.read(settingsProvider.notifier).ready;
    active.value = container;
  }

  Future<void> _switch(AuthSession? session) async {
    final previous = active.value;
    if (previous == null) return;
    active.value = null;
    // Unmount pages, overlays and text controllers while their old services
    // still exist. Only then allow the next account to create repositories.
    await WidgetsBinding.instance.endOfFrame;
    previous.dispose();
    appRouter.dispose();
    appRouter = createAppRouter();
    HostedAiCapabilitiesCache.instance.clear();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    await AppLog.closeVault();
    await _open(session);
  }

  Widget host(Widget child) => ValueListenableBuilder<ProviderContainer?>(
    valueListenable: active,
    builder: (_, container, _) => container == null
        ? const ColoredBox(color: Color(0xFF10141A))
        : UncontrolledProviderScope(
            key: ObjectKey(container),
            container: container,
            child: child,
          ),
  );
}
