import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:memora/shared/widgets/animated_dropdown.dart';

void main() {
  testWidgets('folder options open above a trigger near system navigation',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(384, 853);
    tester.view.viewPadding = const FakeViewPadding(bottom: 48);
    tester.view.padding = const FakeViewPadding(bottom: 48);
    addTearDown(tester.view.reset);
    String? selection;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(children: [
            Positioned(
              top: 640,
              left: 24,
              right: 24,
              child: AnimatedDropdownButton<String?>(
                value: null,
                options: const [null, 'Nature', 'Trips'],
                labelOf: (value) => value ?? 'Automatic',
                onChanged: (value) => selection = value,
              ),
            ),
          ]),
        ),
      ),
    );
    await tester.tap(find.text('Automatic'));
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.text('Trips')).dy, lessThan(640));
    await tester.tap(find.text('Trips'));
    await tester.pumpAndSettle();
    expect(selection, 'Trips');
  });

  testWidgets('a long folder menu scrolls within the space above the keyboard',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 600);
    tester.view.viewInsets = const FakeViewPadding(bottom: 232);
    addTearDown(tester.view.reset);
    int? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(children: [
            Positioned(
              top: 127,
              left: 16,
              right: 16,
              child: AnimatedDropdownButton<int>(
                value: 1,
                options: List.generate(16, (i) => i + 1),
                labelOf: (value) => 'Folder $value',
                onChanged: (value) => selected = value,
              ),
            ),
          ]),
        ),
      ),
    );
    await tester.tap(find.text('Folder 1'));
    await tester.pumpAndSettle();
    final list = find.byType(ListView);
    expect(tester.getBottomLeft(list).dy, lessThan(368));
    await tester.drag(list, const Offset(0, -680));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Folder 16'));
    await tester.pumpAndSettle();
    expect(selected, 16);
  });

  testWidgets('AnimatedDropdownButton opens menu and selects option',
      (tester) async {
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: AnimatedDropdownButton<String>(
              value: 'gpt-4o-mini',
              options: const ['gpt-4o-mini', 'gpt-4o', 'claude-3-5-sonnet'],
              labelOf: (v) => v,
              onChanged: (v) => selected = v,
            ),
          ),
        ),
      ),
    );

    expect(find.text('gpt-4o-mini'), findsOneWidget);

    // Open the menu.
    await tester.tap(find.text('gpt-4o-mini'));
    await tester.pumpAndSettle();

    // All options visible.
    expect(find.text('claude-3-5-sonnet'), findsOneWidget);

    // Select a new option.
    await tester.tap(find.text('claude-3-5-sonnet'));
    await tester.pumpAndSettle();

    expect(selected, 'claude-3-5-sonnet');
  });

  testWidgets(
      'AnimatedDropdownButton reopens after dismissing via outside tap',
      (tester) async {
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: AnimatedDropdownButton<String>(
              value: 'gpt-4o-mini',
              options: const ['gpt-4o-mini', 'gpt-4o', 'claude-3-5-sonnet'],
              labelOf: (v) => v,
              onChanged: (v) => selected = v,
            ),
          ),
        ),
      ),
    );

    // Open the menu, then dismiss it by tapping the outside barrier.
    await tester.tap(find.text('gpt-4o-mini'));
    await tester.pumpAndSettle();
    expect(find.text('claude-3-5-sonnet'), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('claude-3-5-sonnet'), findsNothing);

    // Tapping the trigger again must reopen the menu.
    await tester.tap(find.text('gpt-4o-mini'));
    await tester.pumpAndSettle();
    expect(find.text('claude-3-5-sonnet'), findsOneWidget);

    // And the menu is still interactive.
    await tester.tap(find.text('gpt-4o'));
    await tester.pumpAndSettle();
    expect(selected, 'gpt-4o');
  });
}
