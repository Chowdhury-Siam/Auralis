import 'package:auralis/app_motion.dart';
import 'package:auralis/app_popups.dart';
import 'package:auralis/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('notices slide down and stay at the top when resized', (
    tester,
  ) async {
    const message =
        'The updated song could not be uploaded. Check your connection and try again.';
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: auralisTheme(ColorScheme.fromSeed(seedColor: Colors.teal)),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAuralisNotice(context, message),
              child: const Text('Show feedback'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Show feedback'));
    await tester.pump();
    final notice = find
        .ancestor(of: find.text(message), matching: find.byType(Material))
        .first;
    final entering = tester.getRect(notice);
    await tester.pumpAndSettle();
    final desktop = tester.getRect(notice);
    expect(desktop.width, lessThanOrEqualTo(520));
    expect(desktop.center.dx, closeTo(640, 1));
    expect(desktop.top, closeTo(12, 1));
    expect(entering.top, lessThan(desktop.top));

    tester.view.physicalSize = const Size(320, 420);
    await tester.pumpAndSettle();
    final phone = tester.getRect(notice);
    expect(phone.width, lessThanOrEqualTo(296));
    expect(phone.center.dx, closeTo(160, 1));
    expect(phone.top, closeTo(12, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('dialogs enter from above their resting position', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAuralisDialog<void>(
                context: context,
                builder: (_) => const AuralisDialog(
                  title: Text('Dialog title'),
                  content: Text('Dialog content'),
                ),
              ),
              child: const Text('Open dialog'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open dialog'));
    await tester.pump();
    final title = find.text('Dialog title');
    final entering = tester.getCenter(title).dy;
    await tester.pumpAndSettle();
    expect(entering, lessThan(tester.getCenter(title).dy));
  });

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
  testWidgets(
    'modal follow-ups replace the visible surface without duplicates',
    (tester) async {
      Future<void>? duplicate;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (page) => TextButton(
                onPressed: () {
                  showAuralisDialog<void>(
                    context: page,
                    builder: (dialog) => AuralisDialog(
                      title: const Text('Parent dialog'),
                      content: TextButton(
                        onPressed: () => showAuralisDialog<void>(
                          context: dialog,
                          builder: (_) => const AuralisDialog(
                            title: Text('Child dialog'),
                            content: Text('Follow-up content'),
                          ),
                        ),
                        child: const Text('Open child'),
                      ),
                    ),
                  );
                  duplicate = showAuralisDialog<void>(
                    context: page,
                    builder: (_) => const AuralisDialog(
                      title: Text('Duplicate dialog'),
                      content: SizedBox.shrink(),
                    ),
                  );
                },
                child: const Text('Open twice'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open twice'));
      await tester.pumpAndSettle();
      await duplicate;
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('Duplicate dialog'), findsNothing);

      await tester.tap(find.text('Open child'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('Child dialog'), findsOneWidget);
      expect(find.text('Parent dialog'), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Parent dialog'), findsOneWidget);
      expect(find.text('Child dialog'), findsNothing);

      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Enter confirms and a protected dialog ignores outside dismissal',
    (tester) async {
      bool? confirmed;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(
                    onPressed: () async {
                      confirmed = await confirmAuralisAction(
                        context,
                        title: 'Apply preferences?',
                        message: 'Use these preferences immediately.',
                        confirmLabel: 'Apply',
                      );
                    },
                    child: const Text('Open confirmation'),
                  ),
                  TextButton(
                    onPressed: () => showAuralisDialog<void>(
                      context: context,
                      barrierDismissible: false,
                      builder: (dialog) => AuralisDialog(
                        title: const Text('Protected dialog'),
                        content: const Text('Use the button to close.'),
                        actions: [
                          FilledButton(
                            onPressed: () => Navigator.pop(dialog),
                            child: const Text('Done'),
                          ),
                        ],
                      ),
                    ),
                    child: const Text('Open protected'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open confirmation'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(confirmed, isTrue);

      await tester.tap(find.text('Open protected'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(4, 4));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Protected dialog'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets('text selection uses option cards and keeps the copy action', (
    tester,
  ) async {
    final controller = TextEditingController(text: 'Copy me');
    addTearDown(controller.dispose);
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: TextField(
              controller: controller,
              contextMenuBuilder: auralisTextContextMenu,
            ),
          ),
        ),
      ),
    );
    final field = find.byType(TextField);
    await tester.longPressAt(tester.getTopLeft(field) + const Offset(18, 24));
    await tester.pumpAndSettle();
    final copy = find.descendant(
      of: find.byType(AuralisOptionCard),
      matching: find.text('Copy', findRichText: true),
    );
    expect(copy, findsOneWidget);
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(clipboard, 'Copy');
    expect(find.byType(AuralisOptionCard), findsNothing);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));
}
