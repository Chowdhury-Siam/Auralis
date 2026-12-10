import 'dart:io';

import 'package:auralis/channel_metadata.dart';
import 'package:auralis/tmdb_settings_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  testWidgets('TMDB settings save a masked token to the vault and remove it', (
    tester,
  ) async {
    final vault = MemoryVault();
    final repository = ChannelMetadataRepository(
      Directory('unused'),
      tmdbVault: vault,
    );
    addTearDown(repository.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TmdbSettingsTile(repository: repository)),
      ),
    );
    final tile = find.text('TMDB movie and TV metadata');
    await tester.tap(tile);
    await tester.pumpAndSettle();
    final input = find.byKey(const ValueKey('tmdb-access-token'));
    expect(tester.widget<TextField>(input).obscureText, isTrue);
    await tester.enterText(input, 'invalid');
    await tester.pump();
    await tester.tap(find.text('Save token'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a TMDB API Read Access Token.'), findsOneWidget);
    expect(vault.data, isEmpty);
    await tester.enterText(input, 'fake.access.token');
    await tester.pump();
    await tester.tap(find.text('Save token'));
    await tester.pumpAndSettle();
    expect(find.text('API token saved'), findsOneWidget);
    expect(vault.data['token'], 'fake.access.token');
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(
            find.descendant(of: input, matching: find.byType(EditableText)),
          )
          .controller
          .text,
      isEmpty,
    );
    await tester.tap(find.text('Remove token'));
    await tester.pumpAndSettle();
    expect(vault.data['token'], isNull);
    expect(vault.data['updatedAt'], greaterThan(0));
    expect(repository.tmdbConfigured, isFalse);
  });
}
