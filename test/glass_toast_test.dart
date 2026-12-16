import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memora/shared/utils/snackbar_helpers.dart';
import 'package:memora/shared/widgets/glass_surface.dart';
import 'package:memora/shared/widgets/glass_toast.dart';

void main() {
  testWidgets('showAppSnackBar renders clean banner without corner close button', (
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
    expect(find.byKey(const ValueKey('glass-toast-close-button')), findsNothing);

    await tester.drag(find.byType(GlassToastCard), const Offset(100, 0));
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

  testWidgets('toast renders high-blur Liquid Glass at top and dismisses on upward swipe', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            padding: EdgeInsets.only(top: 44),
            viewPadding: EdgeInsets.only(top: 44),
          ),
          child: GlassToasterOverlay(
            child: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: ElevatedButton(
                    onPressed: () => showAppSnackBar(
                      context,
                      message: 'Top high-blur toast',
                      duration: Duration.zero,
                    ),
                    child: const Text('Show'),
                  ),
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
    expect(rect.top, closeTo(52, 2));
    expect(rect.height, greaterThanOrEqualTo(68));
    expect(rect.width, closeTo(366, 2));

    final blur = tester.widget<BackdropFilter>(
      find.descendant(of: cardFinder, matching: find.byType(BackdropFilter)),
    );
    expect(blur.filter.toString(), contains('36.0'));

    final surface = tester.widget<GlassSurface>(
      find.descendant(of: cardFinder, matching: find.byType(GlassSurface)),
    );
    expect(surface.material, GlassMaterial.clear);
    expect(surface.optics?.tintCover, lessThan(0.7));
    expect(surface.optics?.frostBlur, greaterThanOrEqualTo(4.0));
    expect(surface.optics?.outlineAlpha, lessThanOrEqualTo(0.25));
    expect(surface.optics?.outlineWidth, lessThan(1.0));

    await tester.drag(cardFinder, const Offset(0, -80));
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
