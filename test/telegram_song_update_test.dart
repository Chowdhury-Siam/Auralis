import 'package:auralis/models.dart';
import 'package:auralis/telegram_song_update.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _song = Track(
  id: '-100:42',
  title: 'Current song',
  artist: 'Current artist',
  source: 'My Music Collection',
);

void main() {
  testWidgets('Telegram update can keep, change or cancel both names', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    final updates = <SongNameEdits?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => updates.add(
                await showTelegramSongUpdate(
                  context,
                  _song,
                  postedAsDocument: false,
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    Future<void> open() async {
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text(_song.title), findsOneWidget);
      expect(find.text(_song.artist), findsOneWidget);
    }

    final title = find.widgetWithText(TextFormField, 'Song title');
    final artist = find.widgetWithText(TextFormField, 'Artist');
    final update = find.widgetWithText(FilledButton, 'Update song');

    await open();
    await tester.tap(update);
    await tester.pumpAndSettle();
    expect(updates.last, (title: null, artist: null));

    await open();
    await tester.enterText(title, '  新しい歌  ');
    await tester.enterText(artist, '  ');
    tester.view.viewInsets = const FakeViewPadding(bottom: 285);
    await tester.pumpAndSettle();
    expect(tester.getBottomRight(update).dy, lessThanOrEqualTo(355));
    await tester.tap(update);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(updates.last, (title: '新しい歌', artist: null));

    await open();
    await tester.enterText(title, 'New song');
    await tester.enterText(artist, 'নতুন শিল্পী');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(updates.last, (title: 'New song', artist: 'নতুন শিল্পী'));

    await open();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(updates, hasLength(4));
    expect(updates.last, isNull);
  });
}
