import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'config/theme.dart';
import 'config/routes.dart';
import 'features/shell/share_handler.dart';
import 'shared/providers/locale_provider.dart';
import 'shared/providers/ai_providers.dart';
import 'shared/providers/settings_providers.dart';
import 'shared/widgets/glass_toast.dart';
import 'shared/widgets/auto_sync_host.dart';
import 'shared/widgets/app_update_host.dart';
import 'shared/widgets/agent_client_tool_host.dart';
import 'shared/widgets/processing_queue_host.dart';
import 'shared/widgets/summary_ready_host.dart';

class _AppTextScaler extends TextScaler {
  const _AppTextScaler(this.system, this.preference);

  final TextScaler system;
  final double preference;

  @override
  double scale(double fontSize) => system.scale(fontSize * preference);

  @override
  double get textScaleFactor => scale(14) / 14;

  @override
  bool operator ==(Object other) =>
      other is _AppTextScaler &&
      other.system == system &&
      other.preference == preference;

  @override
  int get hashCode => Object.hash(system, preference);
}

class App extends ConsumerWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(deviceIndexMaintenanceProvider);
    final themeMode = ref.watch(themeModeProvider);
    final fontSize = ref.watch(fontSizeProvider);
    final fontWeightIdx = ref.watch(fontWeightIndexProvider);
    final locale = ref.watch(localeProvider);

    // Derive a text scale factor relative to the default 14.0
    final textScaleFactor = fontSize / 14.0;

    // Map 0→w400, 1→w500, 2→w600, 3→w700
    final fw = FontWeight.values[(fontWeightIdx.clamp(0, 3) + 3).clamp(3, 6)];
    final light = AppTheme.lightTheme;
    final dark = AppTheme.darkTheme;

    return MaterialApp.router(
      title: 'Memora',
      theme: light.copyWith(textTheme: _applyTextTheme(light.textTheme, fw)),
      darkTheme: dark.copyWith(textTheme: _applyTextTheme(dark.textTheme, fw)),
      themeMode: themeMode,
      locale: locale,
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      routerConfig: appRouter,
      debugShowCheckedModeBanner: false,
      builder: (context, child) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: isDark
                ? Brightness.light
                : Brightness.dark,
            systemNavigationBarColor: isDark
                ? const Color(0xFF090C10)
                : Colors.white,
            systemNavigationBarIconBrightness: isDark
                ? Brightness.light
                : Brightness.dark,
          ),
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: _AppTextScaler(
                MediaQuery.textScalerOf(context),
                textScaleFactor,
              ),
            ),
            child: GlassToasterOverlay(
              child: ShareHandler(
                navigatorKey: rootNavigatorKey,
                child: AgentClientToolHost(
                  child: ProcessingQueueHost(
                    child: SummaryReadyHost(
                      router: appRouter,
                      child: AppUpdateHost(child: AutoSyncHost(child: child!)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Recursively applies [fontWeight] to every [TextStyle] in [theme]'s text
  /// theme so that the user's font weight preference is reflected everywhere.
  TextTheme _applyTextTheme(TextTheme t, FontWeight fw) {
    return t.copyWith(
      displayLarge: t.displayLarge?.copyWith(fontWeight: fw),
      displayMedium: t.displayMedium?.copyWith(fontWeight: fw),
      displaySmall: t.displaySmall?.copyWith(fontWeight: fw),
      headlineLarge: t.headlineLarge?.copyWith(
        fontWeight: fw.value > 600 ? fw : FontWeight.w700,
      ),
      headlineMedium: t.headlineMedium?.copyWith(
        fontWeight: fw.value > 600 ? fw : FontWeight.w700,
      ),
      headlineSmall: t.headlineSmall?.copyWith(fontWeight: fw),
      titleLarge: t.titleLarge?.copyWith(
        fontWeight: fw.value > 600 ? fw : FontWeight.w700,
      ),
      titleMedium: t.titleMedium?.copyWith(
        fontWeight: fw.value > 500 ? fw : FontWeight.w600,
      ),
      titleSmall: t.titleSmall?.copyWith(fontWeight: fw),
      bodyLarge: t.bodyLarge?.copyWith(fontWeight: fw),
      bodyMedium: t.bodyMedium?.copyWith(fontWeight: fw),
      bodySmall: t.bodySmall?.copyWith(fontWeight: fw),
      labelLarge: t.labelLarge?.copyWith(fontWeight: fw),
      labelMedium: t.labelMedium?.copyWith(fontWeight: fw),
      labelSmall: t.labelSmall?.copyWith(fontWeight: fw),
    );
  }
}
