import 'package:auralis/app_popups.dart';
import 'package:auralis/release_notes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _BouncingBehavior extends MaterialScrollBehavior {
  const _BouncingBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
}

void main() {
  testWidgets(
    'only release notes clamp pull-down and still scroll long notes',
    (tester) async {
      final notes = List.generate(
        80,
        (i) => 'Release note ${i + 1}',
      ).join('\n\n');
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          scrollBehavior: const _BouncingBehavior(),
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(
                    onPressed: () =>
                        showReleaseChanges(context, '0.1.419', notes),
                    child: const Text('Release notes'),
                  ),
                  TextButton(
                    onPressed: () => showAuralisDialog<void>(
                      context: context,
                      builder: (_) => AuralisDialog(
                        title: const Text('Ordinary popup'),
                        content: Text(notes),
                      ),
                    ),
                    child: const Text('Other dialog'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Release notes'));
      await tester.pumpAndSettle();
      Finder scroll() => find.descendant(
        of: find.byType(AuralisDialog),
        matching: find.byType(SingleChildScrollView),
      );
      ScrollPosition position() => tester
          .state<ScrollableState>(
            find
                .descendant(of: scroll(), matching: find.byType(Scrollable))
                .first,
          )
          .position;
      final title = find.text('What’s new in 0.1.419');
      Finder overscrollIndicator() => find.descendant(
        of: scroll(),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is StretchingOverscrollIndicator ||
              widget is GlowingOverscrollIndicator,
        ),
      );
      expect(overscrollIndicator(), findsNothing);
      final top = tester.getTopLeft(title);
      expect(position().maxScrollExtent, greaterThan(300));
      Future<TestGesture> dragNotes(double dy) async {
        final rect = tester.getRect(scroll());
        // Drag in the gutter so SelectableText doesn't capture the pointer.
        final gesture = await tester.startGesture(
          Offset(rect.left + 8, rect.center.dy),
        );
        await gesture.moveBy(Offset(0, dy / 2));
        await tester.pump();
        await gesture.moveBy(Offset(0, dy / 2));
        await tester.pump();
        return gesture;
      }
      final gesture = await dragNotes(100);
      expect(position().pixels, 0);
      expect(tester.getTopLeft(title), top);
      await gesture.up();
      await tester.pumpAndSettle();
      final upward = await dragNotes(-300);
      await upward.up();
      await tester.pumpAndSettle();
      expect(position().pixels, greaterThan(0));
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Other dialog'));
      await tester.pumpAndSettle();
      expect(overscrollIndicator(), findsOneWidget);
      final other = await dragNotes(100);
      expect(position().pixels, lessThan(0));
      await other.up();
      await tester.pumpAndSettle();
    },
  );
}
