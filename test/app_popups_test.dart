import 'package:auralis/app_motion.dart';
import 'package:auralis/app_popups.dart';
import 'package:auralis/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'anchored options have separate cards and retain native keyboard selection',
    (tester) async {
      int? selected;
      final colors = ColorScheme.fromSeed(seedColor: Colors.teal);
      await tester.pumpWidget(
        MaterialApp(
          theme: auralisTheme(colors),
          builder: (context, child) =>
              AuralisMotion(disabled: true, child: child!),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: AuralisPopupMenu<int>(
                tooltip: 'Choose an option',
                onSelected: (value) => selected = value,
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: 0,
                    padding: EdgeInsets.zero,
                    child: AuralisMenuRow(title: 'Current', selected: true),
                  ),
                  PopupMenuItem(
                    value: 1,
                    enabled: false,
                    padding: EdgeInsets.zero,
                    child: AuralisMenuRow(title: 'Unavailable', enabled: false),
                  ),
                  PopupMenuItem(
                    value: 2,
                    padding: EdgeInsets.zero,
                    child: AuralisMenuRow(title: 'Next', selected: false),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      final trigger = find.byTooltip('Choose an option');
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final rows = find.byType(AuralisMenuRow);
      expect(rows, findsNWidgets(3));
      final cards = find.descendant(of: rows, matching: find.byType(Ink));
      expect(cards, findsNWidgets(3));
      final current =
          tester.widget<Ink>(cards.first).decoration! as ShapeDecoration;
      final next =
          tester.widget<Ink>(cards.last).decoration! as ShapeDecoration;
      expect(current.color, colors.primaryContainer);
      expect(next.color, colors.surfaceContainer);
      expect((current.shape as RoundedRectangleBorder).side.width, 1);
      expect((next.shape as RoundedRectangleBorder).side.width, 1);
      expect(
        tester.getRect(cards.first).bottom,
        lessThan(tester.getRect(cards.at(1)).top),
      );
      expect(
        tester.getRect(cards.first).top,
        greaterThan(tester.getRect(trigger).bottom),
      );
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);

      await tester.tap(find.text('Unavailable'));
      await tester.pumpAndSettle();
      expect(selected, isNull);
      expect(rows, findsNWidgets(3));

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, 2);
      expect(rows, findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(rows, findsNWidgets(3));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(rows, findsNothing);
      expect(selected, 2);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  testWidgets(
    'long menus build visible cards and let users reach the last option',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 360);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      int? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomRight,
              child: AuralisPopupMenu<int>(
                tooltip: 'Long menu',
                onSelected: (value) => selected = value,
                itemBuilder: (_) => [
                  for (var index = 0; index < 120; index++)
                    PopupMenuItem(
                      value: index,
                      padding: EdgeInsets.zero,
                      child: AuralisMenuRow(
                        key: ValueKey(index),
                        title: 'Option ${index + 1} with a longer name',
                        subtitle: 'An optional description',
                        selected: index == 0,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('Long menu'));
      await tester.pumpAndSettle();
      final last = find.byKey(const ValueKey(119));
      expect(last, findsNothing);
      expect(find.byType(AuralisMenuRow).evaluate().length, lessThan(20));

      final viewport = find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        last,
        260,
        scrollable: viewport,
        maxScrolls: 90,
      );
      await tester.pumpAndSettle();
      expect(last.hitTestable(), findsOneWidget);
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(selected, 119);
      expect(find.byType(AuralisMenuRow), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'shared dialog scrolls above the keyboard with actions in reach',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 560);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      final colors = ColorScheme.fromSeed(
        seedColor: Colors.teal,
        brightness: Brightness.dark,
      );
      final theme = auralisTheme(colors);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAuralisDialog<void>(
                  context: context,
                  builder: (context) => AuralisDialog(
                    title: const Text('Choose a channel'),
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var index = 1; index <= 15; index++)
                          AuralisChoiceTile(
                            title: Text('Channel $index'),
                            selected: index == 15,
                            onTap: () => Navigator.pop(context),
                          ),
                      ],
                    ),
                    actions: [
                      FilledButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Done'),
                      ),
                    ],
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 180);
      await tester.pumpAndSettle();

      final material = find.descendant(
        of: find.byType(Dialog),
        matching: find.byWidgetPredicate(
          (widget) => widget is Material && widget.type == MaterialType.card,
        ),
      );
      expect(
        tester.widget<Material>(material).color,
        colors.surfaceContainerHigh,
      );
      expect(
        tester.widget<Material>(material).shape,
        theme.popupMenuTheme.shape,
      );

      final done = find.widgetWithText(FilledButton, 'Done');
      expect(done.hitTestable(), findsOneWidget);
      expect(tester.getBottomRight(done).dy, lessThan(380));
      final last = find.widgetWithText(ListTile, 'Channel 15');
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      expect(last.hitTestable(), findsOneWidget);
      expect(tester.widget<ListTile>(last).selected, isTrue);
      expect(done.hitTestable(), findsOneWidget);
      await tester.tap(done);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
