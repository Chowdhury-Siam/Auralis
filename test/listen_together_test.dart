import 'dart:io';

import 'package:auralis/data_files.dart';
import 'package:auralis/player.dart';
import 'package:auralis/rooms/listen_together.dart';
import 'package:auralis/rooms/listen_together_view.dart';
import 'package:auralis/rooms/room_protocol.dart';
import 'package:auralis/sync/online_sync.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

const _code = 'ABCDEFGHJKMNPQRSTUVW234567';
const _secret = 'MNPQRSTUVW234567';

Map<String, dynamic> _snapshot({required bool playing}) => {
  'revision': 5,
  'inviteSecret': _secret,
  'serverTime': 6000,
  'expiresAt': 650000,
  'playback': {
    'trackId': 'shared-song',
    'playing': playing,
    'position': 9000,
    'updatedAt': 5000,
  },
  'queue': [
    {
      'id': 'shared-song',
      'title': 'Shared song',
      'artist': 'Artist',
      'duration': 15000,
    },
  ],
  'members': [
    {
      'id': 'host',
      'name': 'Room host',
      'host': true,
      'connected': true,
      'permissions': ['play', 'pause', 'seek', 'skip', 'queue'],
    },
    {
      'id': 'guest',
      'name': 'Guest',
      'guest': true,
      'connected': false,
      'permissions': [],
    },
  ],
};

void main() {
  test('invites include their Worker and accept codes on a known Worker', () {
    final backend = Uri.https('auralis.example.com');
    final invite = RoomInvite.parse('$_code@${backend.host}');
    expect(invite.link, backend.replace(path: '/listen/$_code'));
    expect(RoomInvite.parse(invite.link.toString()).code, _code);
    expect(
      RoomInvite.parse(_code.toLowerCase(), defaultBackend: backend).code,
      _code,
    );
    expect(() => RoomInvite.parse(_code), throwsFormatException);
    expect(
      () => RoomInvite.parse('${invite.link}?token=other'),
      throwsFormatException,
    );
    expect(
      () => RoomInvite.parse('https://auralis.example.com/other/$_code'),
      throwsFormatException,
    );
  });

  test(
    'the room clock projects only playing audio and respects song length',
    () {
      final playing = RoomSnapshot.fromJson(_snapshot(playing: true));
      final paused = RoomSnapshot.fromJson(_snapshot(playing: false));
      expect(playing.positionAt(7000), const Duration(seconds: 11));
      expect(playing.positionAt(20000), const Duration(seconds: 15));
      expect(playing.positionAt(4000), const Duration(seconds: 9));
      expect(paused.positionAt(20000), const Duration(seconds: 9));
      expect(paused.members.last.permissions, isEmpty);
      expect(paused.members.last.connected, isFalse);
    },
  );

  testWidgets(
    'a guest can join from a Worker-qualified code with a display name',
    (tester) async {
      final rooms = _TestRooms();
      addTearDown(rooms.cleanUp);
      tester.view.physicalSize = const Size(360, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_app(rooms));
      await tester.enterText(
        find.byType(TextField).first,
        '$_code@auralis.example.com',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Join room'));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter a display name of up to 40 characters.'),
        findsOneWidget,
      );
      expect(rooms.joined, isNull);
      await tester.enterText(find.byType(TextField).last, 'Guest listener');
      final join = find.widgetWithText(FilledButton, 'Join room');
      await tester.ensureVisible(join);
      await tester.pumpAndSettle();
      await tester.tap(join);
      await tester.pumpAndSettle();
      expect(rooms.joined, ('auralis.example.com', 'Guest listener'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the host sees the queue, permissions and a QR invite on Windows and mobile layouts',
    (tester) async {
      final rooms = _TestRooms(host: true);
      addTearDown(rooms.cleanUp);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final size in [const Size(1200, 800), const Size(360, 740)]) {
        tester.view.physicalSize = size;
        await tester.pumpWidget(_app(rooms));
        await tester.pumpAndSettle();
        expect(find.text('Shared song'), findsWidgets);
        final manage = find.byTooltip('Manage Guest');
        await tester.ensureVisible(manage);
        await tester.tap(manage);
        await tester.pumpAndSettle();
        expect(
          find.widgetWithText(SwitchListTile, 'Add songs'),
          findsOneWidget,
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Save permissions'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Invite friends'));
        await tester.pumpAndSettle();
        expect(
          find.bySemanticsLabel('Room invitation QR code'),
          findsOneWidget,
        );
        expect(find.text('Copy code'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tapAt(const Offset(6, 6));
        await tester.pumpAndSettle();
      }
    },
  );
}

Widget _app(_TestRooms rooms) => MaterialApp(
  home: ListenTogetherPage(
    rooms: rooms,
    files: const DataFiles(),
    tracks: () => [],
  ),
);

class _TestRooms extends ListenTogether {
  factory _TestRooms({bool host = false}) {
    final settings = MemorySettings();
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy((_) async => {}),
      settings,
    );
    final telegram = TelegramService(
      Directory.systemTemp,
      MemoryVault(),
      transport: FakeTd(),
    );
    return _TestRooms._(
      OnlineSync(settings, MemoryVault()),
      player,
      telegram,
      host,
    );
  }

  _TestRooms._(
    OnlineSync sync,
    PlayerController player,
    TelegramService telegram,
    this.host,
  ) : super(
        sync: sync,
        player: player,
        telegram: telegram,
        audio: FakeAudio.new,
      ) {
    if (host) {
      connected = true;
      snapshot = RoomSnapshot.fromJson(_snapshot(playing: true));
    }
  }

  final bool host;
  (String, String)? joined;
  @override
  bool get active => host;
  @override
  RoomMember? get self => snapshot?.members.first;
  @override
  RoomInvite? get invite =>
      host ? RoomInvite(Uri.https('auralis.example.com'), _code) : null;

  @override
  Future<void> join(
    RoomInvite invite,
    String name, {
    bool guest = false,
  }) async {
    if (name.trim().isEmpty) {
      throw const FormatException(
        'Enter a display name of up to 40 characters.',
      );
    }
    joined = (invite.backend.host, name);
  }

  @override
  Future<void> changePermissions(
    RoomMember member,
    Set<RoomPermission> selected,
  ) async {}

  void cleanUp() {
    dispose();
    sync.dispose();
    player.dispose();
  }
}
