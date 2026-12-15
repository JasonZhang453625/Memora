import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memora/shared/utils/snackbar_helpers.dart';
import 'package:memora/shared/widgets/glass_surface.dart';
import 'package:memora/shared/widgets/glass_toast.dart';

void main() {
  testWidgets('showAppSnackBar renders GlassToastCard and closes on corner tap', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: GlassToasterOverlay(
          child: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showAppSnackBar(
                    context,
                    message: 'Saved to Memora',
                    duration: Duration.zero,
                  ),
                  child: const Text('Trigger'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Trigger'));
    await tester.pumpAndSettle();

    expect(find.byType(GlassToastCard), findsOneWidget);
    expect(find.text('Saved to Memora'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('glass-toast-close-button')));
    await tester.pumpAndSettle();

    expect(find.byType(GlassToastCard), findsNothing);
  });

  testWidgets('action pill triggers callback and dismisses toast', (
    tester,
  ) async {
    var undone = false;
    await tester.pumpWidget(
      MaterialApp(
        home: GlassToasterOverlay(
          child: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showAppSnackBar(
                    context,
                    message: 'Archived',
                    duration: Duration.zero,
                    action: SnackBarAction(
                      label: 'Undo',
                      onPressed: () => undone = true,
                    ),
                  ),
                  child: const Text('Trigger'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Trigger'));
    await tester.pumpAndSettle();

    expect(find.text('Undo'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    expect(undone, isTrue);
    expect(find.byType(GlassToastCard), findsNothing);
  });

  testWidgets('stacked toasts expand into list and clear all', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: GlassToasterOverlay(
          child: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    GlassToast.info(
                      context,
                      title: 'First notice',
                      duration: Duration.zero,
                    );
                    GlassToast.success(
                      context,
                      title: 'Second notice',
                      duration: Duration.zero,
                    );
                  },
                  child: const Text('Stack'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Stack'));
    await tester.pumpAndSettle();

    expect(find.byType(GlassToastCard), findsNWidgets(2));
    expect(find.text('Show less'), findsNothing);

    // Tap the pile to expand into list mode.
    await tester.tap(find.text('Second notice'));
    await tester.pumpAndSettle();

    expect(find.text('Show less'), findsOneWidget);
    expect(find.text('Clear'), findsOneWidget);

    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();

    expect(find.byType(GlassToastCard), findsNothing);
  });

  testWidgets('toast renders opaque at bottom and dismisses on downward swipe', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: GlassToasterOverlay(
          child: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showAppSnackBar(
                    context,
                    message: 'Bottom opaque toast',
                    duration: Duration.zero,
                  ),
                  child: const Text('Show'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();

    final cardFinder = find.byType(GlassToastCard);
    expect(cardFinder, findsOneWidget);
    final rect = tester.getRect(cardFinder);
    expect(rect.bottom, closeTo(442, 2));

    final surface = tester.widget<GlassSurface>(
      find.descendant(of: cardFinder, matching: find.byType(GlassSurface)),
    );
    expect(surface.material, GlassMaterial.tinted);
    expect(surface.optics?.tintCover, 1.0);
    expect(surface.optics?.outlineColor, isNotNull);
    expect(surface.optics?.outlineAlpha, greaterThanOrEqualTo(0.7));
    expect(surface.optics?.outlineWidth, greaterThanOrEqualTo(1.2));

    await tester.drag(cardFinder, const Offset(0, 80));
    await tester.pumpAndSettle();

    expect(cardFinder, findsNothing);
  });

  testWidgets('toast stays at the same position when keyboard rises', (
    tester,
  ) async {
    final controller = GlassToasterController();
    addTearDown(controller.dispose);

    Widget buildWithKeyboard(double keyboardHeight) {
      return MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(390, 844),
            viewPadding: const EdgeInsets.only(bottom: 24),
            padding: EdgeInsets.only(bottom: keyboardHeight > 24 ? 0 : 24),
            viewInsets: EdgeInsets.only(bottom: keyboardHeight),
          ),
          child: GlassToasterOverlay(
            controller: controller,
            child: const Scaffold(body: SizedBox.expand()),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildWithKeyboard(0));
    controller.show(
      title: 'Stationary toast',
      duration: Duration.zero,
    );
    await tester.pumpAndSettle();

    final cardFinder = find.byType(GlassToastCard);
    final closedRect = tester.getRect(cardFinder);

    await tester.pumpWidget(buildWithKeyboard(300));
    await tester.pumpAndSettle();

    expect(tester.getRect(cardFinder), closedRect);
  });
}
