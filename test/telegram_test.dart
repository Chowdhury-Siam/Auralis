import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:auralis/lyrics.dart';
import 'package:auralis/models.dart';
import 'package:auralis/native/core.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/telegram/embedded_cover.dart';
import 'package:auralis/telegram/td_transport.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'fakes.dart';

class _ProtectedTestVault extends SecretVault {
  _ProtectedTestVault(super.file);

  String? retiredAccount;

  @override
  Future<Uint8List?> readNativeTelegramVault() async => Uint8List.fromList(
    '{"apiId":23,"apiHash":"01234567890123456789012345678901",'
    '"databaseKey":"test-key","libraryIndexScope":"test-account"}'.codeUnits,
  );

  @override
  Future<Map<String, dynamic>> read() async {
    throw StateError('Protected bootstrap and retirement should use the native adapter.');
  }

  @override
  Future<bool> retireNativeTelegramVault(String account, String scope) async {
    retiredAccount = account;
    return true;
  }
}

class _ProtectedTestTransport extends FakeTd {
  final commands = <String>[];

  @override
  bool get usesNativeAuthorization => true;

  @override
  Future<Json> authorize(Json command) async {
    commands.add(command['op'] as String);
    return {'@type': 'ok'};
  }

  @override
  Future<Json> authorizationStatus({
    Duration timeout = const Duration(seconds: 30),
  }) async => {'@type': 'authorizationStateReady'};
}

void main() {
  final tdFixture = Platform.environment['AURALIS_TD_MEDIA_FIXTURE'];
  test('protected bootstrap survives graceful close and sign-out retires the vault', () async {
    final folder = await Directory.systemTemp.createTemp('auralis-protected-bootstrap');
    addTearDown(() => folder.delete(recursive: true));
    final vault = _ProtectedTestVault(
      await File('${folder.path}/credentials.aesgcm').writeAsString('adapter fixture'),
    );
    final app = NativeApplication.open(storage: '${folder.path}/application.sqlite3')!;
    addTearDown(app.close);
    final td = _ProtectedTestTransport();
    final service = TelegramService(folder, vault, transport: td, application: app);
    await service.start(restoreOnly: true);
    expect(service.ready, isTrue);
    expect(td.commands, ['restore_platform_vault']);
    final saved = app.query({'op': 'telegram_session'})!;
    expect(saved['account'], isA<String>());
    await service.shutdownPreservingSession();
    expect(app.query({'op': 'telegram_session'})!['resume_saved_session'], isTrue);

    final nextTd = _ProtectedTestTransport();
    final next = TelegramService(folder, vault, transport: nextTd, application: app);
    addTearDown(next.shutdown);
    await next.start(restoreOnly: true);
    expect(next.ready, isTrue);
    await next.logout();
    expect(nextTd.commands, ['restore_platform_vault', 'sign_out']);
    expect(vault.retiredAccount, saved['account']);
    expect(app.query({'op': 'telegram_session'})!['saved_account'], isNull);
  }, skip: NativeCore.instance == null);

  test(
    'packaged Telegram transport owns its module across close and reopen',
    () async {
      final invalid = TdTransport();
      await expectLater(invalid.start('$tdFixture.missing'), throwsStateError);
      await invalid.close();

      final first = TdTransport();
      final second = TdTransport();
      final reopened = TdTransport();
      addTearDown(first.close);
      addTearDown(second.close);
      addTearDown(reopened.close);
      await first.start(tdFixture!);
      await second.start(tdFixture);
      expect(first.usesRust, isTrue);
      expect(first.usesNativeAuthorization, isTrue);
      expect(second.usesRust, isTrue);

      await first.close();
      final remaining = await second.authorizationStatus();
      expect(remaining['@type'], 'ok');
      await reopened.start(tdFixture);
      expect((await reopened.authorizationStatus())['@type'], 'ok');
    },
    skip: tdFixture == null || NativeCore.instance?.ownsTdLibrary != true,
  );

  test(
    'updating lyrics protects the full FLAC download and edits the same post',
    () async {
      final dir = await Directory.systemTemp.createTemp('auralis-song-update-');
      addTearDown(() => dir.delete(recursive: true));
      final td = FakeTd();
      final service = TelegramService(dir, MemoryVault(), transport: td);
      addTearDown(service.shutdown);
      service.state = 'authorizationStateReady';
      final audio = List<int>.generate(1024, (index) => index % 251);
      final source = await File('${dir.path}/source.flac').writeAsBytes([
        ...'fLaC'.codeUnits,
        128,
        0,
        0,
        34,
        ...List.filled(34, 0),
        ...audio,
      ]);
      final caption = {
        '@type': 'formattedText',
        'text': 'Original caption',
        'entities': <Json>[],
      };
      Json message(int fileId) => {
        '@type': 'message',
        'chat_id': -100,
        'id': 42,
        'content': {
          '@type': 'messageAudio',
          'caption': caption,
          'audio': {
            'file_name': 'Song.flac',
            'title': 'Song',
            'performer': 'Artist',
            'mime_type': 'audio/flac',
            'duration': 90,
            'audio': {'id': fileId, 'size': source.lengthSync()},
          },
        },
      };
      final track = Track.fromMessage(message(7), 'Channel')!;
      final lyrics = Lyrics.parse('[00:00]Original\n[00:01]Translation');
      var streaming = true, preloading = false;
      service.isStreaming = (_) => streaming;
      service.isPreloading = (_) => preloading;
      td.onRequest = (request) async {
        switch (request['@type']) {
          case 'getMessageProperties':
            return {'can_edit_media': true};
          case 'getMessage':
            return message(7);
          case 'getFile':
            return {
              'local': {'is_downloading_completed': false},
            };
          case 'getFileDownloadedPrefixSize':
            return {'size': 0};
          case 'downloadFile':
            expect(streaming, isFalse);
            expect(request['priority'], 16);
            expect(request['offset'], 0);
            expect(request['limit'], 0);
            expect(await service.embeddedLyrics(track), isNull);
            preloading = true;
            expect(
              await service.request({
                '@type': 'downloadFile',
                'file_id': 7,
                'priority': 2,
              }),
              isEmpty,
            );
            await service.request({
              '@type': 'cancelDownloadFile',
              'file_id': 7,
            });
            expect(
              td.requests.where((r) => r['@type'] == 'cancelDownloadFile'),
              isEmpty,
            );
            preloading = false;
            return {
              'local': {'path': source.path, 'is_downloading_completed': true},
            };
          case 'editMessageMedia':
            return message(8);
        }
        return null;
      };

      final original = await service.editableSong(track);
      final prepared = await service.songWithLyrics(
        track,
        lyrics,
        dir,
        name: original.fileName,
        withPlaybackReleased: (write) async {
          streaming = false;
          try {
            return await write();
          } finally {
            streaming = true;
          }
        },
      );
      final tagged = await prepared.readAsBytes();
      expect(tagged.sublist(tagged.length - audio.length), audio);
      expect(
        await readEmbeddedLyrics(
          (offset, count) async => tagged.sublist(offset, offset + count),
          tagged.length,
        ),
        lyrics.editedTagText,
      );
      final updated = await service.replaceSongMedia(track, prepared);
      expect(updated.id, track.id);
      expect(updated.fileId, 8);
      expect(
        td.requests.where((r) => r['@type'] == 'downloadFile'),
        hasLength(1),
      );
      final edit = td.requests.singleWhere(
        (r) => r['@type'] == 'editMessageMedia',
      );
      expect(edit['chat_id'], -100);
      expect(edit['message_id'], 42);
      expect(edit['input_message_content'], {
        '@type': 'inputMessageAudio',
        'audio': {
          '@type': 'inputAudio',
          'audio': {
            '@type': 'inputFileLocal',
            'path': p.join(dir.path, 'Song.flac'),
          },
          'duration': 90,
          'title': 'Song',
          'performer': 'Artist',
        },
        'caption': caption,
      });
    },
  );

  test('Telegram song updates apply only the supplied names', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-song-names-');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File(p.join(dir.path, 'Song.flac')).writeAsBytes([1]);
    final td = FakeTd();
    final service = TelegramService(dir, MemoryVault(), transport: td);
    addTearDown(service.shutdown);
    service.state = 'authorizationStateReady';
    Json message(int id, String title, String artist) => {
      'chat_id': -100,
      'id': 42,
      'content': {
        '@type': 'messageAudio',
        'caption': {'@type': 'formattedText', 'text': 'Original caption'},
        'audio': {
          'title': title,
          'performer': artist,
          'duration': 90,
          'audio': {'id': id},
        },
      },
    };
    final original = message(7, 'Old title', 'Old artist');
    td.onRequest = (request) async {
      if (request['@type'] == 'getMessageProperties') {
        return {'can_edit_media': true};
      }
      if (request['@type'] == 'getMessage') return original;
      if (request['@type'] != 'editMessageMedia') return null;
      final input = request['input_message_content'] as Json;
      final audio = input['audio'] as Json;
      expect(input['caption'], original['content']['caption']);
      return message(8, audio['title'] as String, audio['performer'] as String);
    };

    final track = Track.fromMessage(original, 'Channel')!;
    final renamed = await service.replaceSongMedia(track, file, title: '新しい歌');
    expect((renamed.title, renamed.artist), ('新しい歌', 'Old artist'));
    final newArtist = await service.replaceSongMedia(
      track,
      file,
      artist: 'নতুন শিল্পী',
    );
    expect((newArtist.title, newArtist.artist), ('Old title', 'নতুন শিল্পী'));
    final both = await service.replaceSongMedia(
      track,
      file,
      title: 'New song',
      artist: 'New artist',
    );
    expect((both.title, both.artist), ('New song', 'New artist'));
    expect(both.id, track.id);
    expect(both.fileId, 8);
  });

  test(
    'updating a song posted as a document preserves its media type',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'auralis-document-update-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final file = await File(p.join(dir.path, 'Song.flac')).writeAsBytes([1]);
      final td = FakeTd();
      final service = TelegramService(dir, MemoryVault(), transport: td);
      addTearDown(service.shutdown);
      service.state = 'authorizationStateReady';
      const caption = {'@type': 'formattedText', 'text': 'Original caption'};
      Json message(int fileId) => {
        'chat_id': -100,
        'id': 42,
        'content': {
          '@type': 'messageDocument',
          'document': {
            'file_name': 'Song.flac',
            'document': {'id': fileId},
          },
          'caption': caption,
        },
      };
      td.onRequest = (request) async => switch (request['@type']) {
        'getMessageProperties' => {'can_edit_media': true},
        'getMessage' => message(7),
        'editMessageMedia' => message(8),
        _ => null,
      };

      final track = Track.fromMessage(message(7), 'Channel')!;
      final updated = await service.replaceSongMedia(track, file);
      expect(updated.id, track.id);
      expect(updated.fileId, 8);
      final edit = td.requests.singleWhere(
        (r) => r['@type'] == 'editMessageMedia',
      );
      expect(edit['input_message_content'], {
        '@type': 'inputMessageDocument',
        'document': {
          '@type': 'inputDocument',
          'document': {'@type': 'inputFileLocal', 'path': file.path},
          'disable_content_type_detection': true,
        },
        'caption': caption,
      });
    },
  );

  test('startup clears TDLib media before playback', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-audio-cache-');
    addTearDown(() => dir.delete(recursive: true));
    final td = FakeTd();
    final service = TelegramService(dir, MemoryVault(), transport: td);
    addTearDown(service.shutdown);
    final sweeping = Completer<void>(), finish = Completer<void>();
    addTearDown(() {
      if (!finish.isCompleted) {
        finish.complete();
      }
    });
    await service.start(
      apiId: 12345,
      apiHash: 'abcdef0123456789abcdef0123456789',
    );
    td.onRequest = (r) async {
      if (r['@type'] == 'optimizeStorage') {
        sweeping.complete();
        await finish.future;
      }
      return null;
    };
    td.auth('authorizationStateReady');
    await sweeping.future;
    final playback = service.request({
      '@type': 'downloadFile',
      'file_id': 7,
      'priority': 32,
      'offset': 0,
      'limit': 100,
      'synchronous': false,
    });
    await Future<void>.delayed(Duration.zero);
    expect(td.requests.where((r) => r['@type'] == 'downloadFile'), isEmpty);
    final cleanup = td.requests.singleWhere(
      (r) => r['@type'] == 'optimizeStorage',
    );
    expect(cleanup['file_types'], isEmpty);
    expect(cleanup['size'], 0);
    expect(cleanup['immunity_delay'], 0);
    finish.complete();
    await playback;
    expect(
      td.requests.where((r) => r['@type'] == 'downloadFile'),
      hasLength(1),
    );
  });

  test(
    'reconnecting during playback does not sweep the active buffer',
    () async {
      final td = FakeTd();
      final directory = await Directory.systemTemp.createTemp(
        'auralis-active-cache-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final service = TelegramService(directory, MemoryVault(), transport: td);
      addTearDown(service.shutdown);
      service.hasActiveStream = () => true;
      await service.start(
        apiId: 12345,
        apiHash: 'abcdef0123456789abcdef0123456789',
      );
      td.auth('authorizationStateReady');
      await Future<void>.delayed(Duration.zero);
      expect(
        td.requests.where((r) => r['@type'] == 'optimizeStorage'),
        isEmpty,
      );
      expect(service.ready, isTrue);
    },
  );

  test('replaying audio waits for a pending metadata-file deletion', () async {
    final td = FakeTd();
    final service = TelegramService(
      Directory('unused'),
      MemoryVault(),
      transport: td,
    );
    addTearDown(service.shutdown);
    service.state = 'authorizationStateReady';
    final deleting = Completer<void>(), finish = Completer<void>();
    addTearDown(() {
      if (!finish.isCompleted) {
        finish.complete();
      }
    });
    td.onRequest = (r) async {
      if (r['@type'] == 'deleteFile') {
        deleting.complete();
        await finish.future;
      }
      return null;
    };
    final cleanup = service.releaseAudio(7);
    await deleting.future;
    service.isStreaming = (_) => true;
    final playback = service.request({
      '@type': 'downloadFile',
      'file_id': 7,
      'priority': 32,
      'offset': 0,
      'limit': 100,
      'synchronous': false,
    });
    await Future<void>.delayed(Duration.zero);
    expect(td.requests.where((r) => r['@type'] == 'downloadFile'), isEmpty);
    finish.complete();
    await Future.wait([cleanup, playback]);
    expect(td.requests.last['@type'], 'downloadFile');
  });

  test(
    'build credentials initialize a fresh sign-in without user API input',
    () async {
      final dir = await Directory.systemTemp.createTemp('auralis-build-auth-');
      addTearDown(() => dir.delete(recursive: true));
      final td = FakeTd(), vault = MemoryVault();
      final service = TelegramService(
        dir,
        vault,
        transport: td,
        applicationApiId: 12345,
        applicationApiHash: 'abcdef0123456789abcdef0123456789',
      );
      addTearDown(service.shutdown);
      expect(service.hasApplicationCredentials, isTrue);
      await service.start();
      expect(service.error, isNull);
      final parameters = td.requests.firstWhere(
        (r) => r['@type'] == 'setTdlibParameters',
      );
      expect(parameters['api_id'], 12345);
      expect(parameters['api_hash'], 'abcdef0123456789abcdef0123456789');
      expect(vault.data.keys.toSet(), {'apiId', 'apiHash', 'databaseKey'});
    },
  );

  test('existing and restored sessions keep their API identity across build changes', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-saved-auth-');
    addTearDown(() => dir.delete(recursive: true));
    final td = FakeTd(), vault = MemoryVault();
    vault.data = {
      'apiId': 22222,
      'apiHash': '11111111111111111111111111111111',
      'databaseKey': 'saved-key',
    };
    final service = TelegramService(
      dir,
      vault,
      transport: td,
      applicationApiId: 12345,
      applicationApiHash: 'abcdef0123456789abcdef0123456789',
    );
    addTearDown(service.shutdown);
    await service.start();
    expect(service.error, isNull);
    final parameters = td.requests.firstWhere(
      (r) => r['@type'] == 'setTdlibParameters',
    );
    expect(parameters['api_id'], 22222);
    expect(parameters['api_hash'], '11111111111111111111111111111111');
    expect(parameters['database_encryption_key'], 'saved-key');
  });

  test('a fresh sign-in after logout reuses build credentials with a new native client', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-build-logout-');
    addTearDown(() => dir.delete(recursive: true));
    final first = FakeTd(), second = FakeTd(), vault = MemoryVault();
    final service = TelegramService(
      dir,
      vault,
      transport: first,
      createTransport: () => second,
      applicationApiId: 12345,
      applicationApiHash: 'abcdef0123456789abcdef0123456789',
    );
    addTearDown(service.shutdown);
    await service.start();
    first.auth('authorizationStateReady');
    first.onRequest = (request) async =>
        request['@type'] == 'getAuthorizationState'
        ? {'@type': 'authorizationStateReady'}
        : null;
    final key = vault.data['databaseKey'];
    await service.onAppResumed();
    await service.logout();
    expect(vault.data.containsKey('apiId'), isFalse);
    first.auth('authorizationStateClosed');
    await service.onAppResumed();
    await Future<void>.delayed(Duration.zero);
    expect(
      second.requests,
      isEmpty,
      reason: 'Resume must honor explicit sign-out',
    );
    await service.start();
    expect(service.error, isNull);
    expect(
      second.requests.any(
        (r) => r['@type'] == 'setTdlibParameters' && r['api_id'] == 12345,
      ),
      isTrue,
    );
    expect(vault.data['databaseKey'], key);
  });

  test(
    'Android resume reopens an idle Telegram client with the saved key',
    () async {
      final dir = await Directory.systemTemp.createTemp('auralis-resume-auth-');
      addTearDown(() => dir.delete(recursive: true));
      final first = FakeTd(), second = FakeTd(), vault = MemoryVault();
      var replacements = 0;
      final service = TelegramService(
        dir,
        vault,
        transport: first,
        createTransport: () {
          replacements++;
          return second;
        },
      );
      addTearDown(service.shutdown);
      await service.start(
        apiId: 12345,
        apiHash: 'abcdef0123456789abcdef0123456789',
      );
      first.auth('authorizationStateReady');
      final savedKey = vault.data['databaseKey'];
      service.onAppBackgrounded();
      first.auth('authorizationStateClosing');
      first.auth('authorizationStateClosed');
      expect(replacements, 0);

      final opening = Completer<void>(), finish = Completer<void>();
      addTearDown(() {
        if (!finish.isCompleted) finish.complete();
      });
      second.onRequest = (request) async {
        if (request['@type'] == 'setTdlibParameters') {
          opening.complete();
          await finish.future;
        }
        return null;
      };
      final resume = service.onAppResumed();
      final duplicate = service.onAppResumed();
      await opening.future;
      expect(service.reconnecting, isTrue);
      second.auth('authorizationStateReady');
      finish.complete();
      await Future.wait([resume, duplicate]);
      expect(replacements, 1);
      expect(service.ready, isTrue);
      expect(service.reconnecting, isFalse);
      expect(vault.data['databaseKey'], savedKey);
      expect(
        second.requests.singleWhere(
          (request) => request['@type'] == 'setTdlibParameters',
        )['database_encryption_key'],
        savedKey,
      );
    },
  );

  test('a late resume snapshot cannot override a newer auth update', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-resume-order-');
    addTearDown(() => dir.delete(recursive: true));
    final td = FakeTd();
    final service = TelegramService(dir, MemoryVault(), transport: td);
    addTearDown(service.shutdown);
    await service.start(
      apiId: 12345,
      apiHash: 'abcdef0123456789abcdef0123456789',
    );
    td.auth('authorizationStateReady');
    final snapshot = Completer<Json>();
    td.onRequest = (request) async =>
        request['@type'] == 'getAuthorizationState'
        ? await snapshot.future
        : null;
    final resume = service.onAppResumed();
    td.auth('authorizationStateReady');
    snapshot.complete({'@type': 'authorizationStateWaitTdlibParameters'});
    await resume;
    expect(service.ready, isTrue);
  });

  test('an offline chat refresh keeps an authorized client open', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-offline-auth-');
    addTearDown(() => dir.delete(recursive: true));
    final td = FakeTd();
    final service = TelegramService(dir, MemoryVault(), transport: td);
    addTearDown(service.shutdown);
    td.onRequest = (request) async {
      switch (request['@type']) {
        case 'getAuthorizationState':
          return {'@type': 'authorizationStateReady'};
        case 'loadChats':
          throw TdException(500, 'Network unavailable');
        default:
          return null;
      }
    };
    await service.start(
      apiId: 12345,
      apiHash: 'abcdef0123456789abcdef0123456789',
    );
    await service.onAppResumed();
    expect(service.ready, isTrue);
    expect(service.error, isNull);
  });

  test('auth drives phone, code and 2FA with encrypted database parameters; codes are not stored', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-auth-');
    addTearDown(() => dir.delete(recursive: true));
    final td = FakeTd(), vault = MemoryVault();
    final service = TelegramService(dir, vault, transport: td);
    addTearDown(service.shutdown);
    await service.start(
      apiId: 12345,
      apiHash: 'abcdef0123456789abcdef0123456789',
    );
    final parameters = td.requests.firstWhere(
      (r) => r['@type'] == 'setTdlibParameters',
    );
    expect(parameters['database_encryption_key'], isNotEmpty);
    expect(parameters['use_secret_chats'], isFalse);
    td.auth('authorizationStateWaitPhoneNumber');
    await service.submit('+12025550123');
    expect(td.requests.last['@type'], 'setAuthenticationPhoneNumber');
    td.auth('authorizationStateWaitCode');
    await service.submit('12345');
    expect(td.requests.last, {
      '@type': 'checkAuthenticationCode',
      'code': '12345',
    });
    td.auth('authorizationStateWaitPassword');
    await service.submit('sample-password');
    expect(td.requests.last['@type'], 'checkAuthenticationPassword');
    expect(vault.data.keys.toSet(), {'apiId', 'apiHash', 'databaseKey'});
    td.auth('authorizationStateReady');
    await Future<void>.delayed(Duration.zero);
    expect(td.requests.where((r) => r['@type'] == 'loadChats').length, 2);
    td.events.add({
      '@type': 'updateNewChat',
      'chat': {
        'id': 1,
        'title': 'Music',
        'type': {'@type': 'chatTypeSupergroup', 'is_channel': true},
      },
    });
    expect(service.channels.single.title, 'Music');
    final page = await service.music(1, 'Music', documents: true, before: 123);
    expect(td.requests.last['filter']['@type'], 'searchMessagesFilterDocument');
    expect(td.requests.last['from_message_id'], 123);
    expect(page.nextMessageId, 777);
  });
  test(
    'only channels are listed, including after title and load-more updates',
    () async {
      final dir = await Directory.systemTemp.createTemp('auralis-channels-');
      addTearDown(() => dir.delete(recursive: true));
      final td = FakeTd();
      final service = TelegramService(dir, MemoryVault(), transport: td);
      addTearDown(service.shutdown);
      await service.start(
        apiId: 12345,
        apiHash: 'abcdef0123456789abcdef0123456789',
      );

      final types = <Json>[
        {'@type': 'chatTypePrivate', 'user_id': 1},
        {
          '@type': 'chatTypePrivate',
          'user_id': 2,
        }, // Bot conversations use this type too.
        {'@type': 'chatTypeBasicGroup', 'basic_group_id': 3},
        {'@type': 'chatTypeSupergroup', 'is_channel': false},
        {'@type': 'chatTypeSecret', 'secret_chat_id': 5},
        {'@type': 'chatTypeSupergroup'},
        {'@type': 'chatTypeSupergroup', 'is_channel': true},
      ];
      for (var i = 0; i < types.length; i++) {
        td.events.add({
          '@type': 'updateNewChat',
          'chat': {'id': i + 1, 'title': 'Chat ${i + 1}', 'type': types[i]},
        });
      }
      td.events.add({
        '@type': 'updateNewChat',
        'chat': {'id': 8, 'title': 'Unknown type'},
      });
      expect(service.channels.map((c) => c.id), [7]);
      for (var id = 1; id <= 9; id++) {
        td.events.add({
          '@type': 'updateChatTitle',
          'chat_id': id,
          'title': 'Renamed $id',
        });
      }
      expect(service.channels.single.id, 7);
      expect(service.channels.single.title, 'Renamed 7');

      await service.refreshChats();
      expect(
        td.requests
            .where((r) => r['@type'] == 'loadChats')
            .map((r) => r['chat_list']['@type']),
        ['chatListMain', 'chatListArchive'],
      );
      td.events.add({
        '@type': 'updateNewChat',
        'chat': {
          'id': 10,
          'title': 'Archived music',
          'type': {'@type': 'chatTypeSupergroup', 'is_channel': true},
        },
      });
      td.events.add({
        '@type': 'updateNewChat',
        'chat': {
          'id': 11,
          'title': 'New group',
          'type': {'@type': 'chatTypeSupergroup', 'is_channel': false},
        },
      });
      expect(service.channels.map((c) => c.id), [10, 7]);
      // A replacement without channel metadata must not keep an old entry visible.
      td.events.add({
        '@type': 'updateNewChat',
        'chat': {'id': 7, 'title': 'No longer a channel', 'type': types[0]},
      });
      td.events.add({
        '@type': 'updateChatTitle',
        'chat_id': 7,
        'title': 'Still hidden',
      });
      expect(service.channels.map((c) => c.id), [10]);
      await service.logout();
      expect(service.channels, isEmpty);
    },
  );
  test(
    'chat-list updates and refresh discover empty joined channels',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'auralis-live-channels-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final td = FakeTd();
      final service = TelegramService(dir, MemoryVault(), transport: td);
      addTearDown(service.shutdown);
      td.onRequest = (request) async => switch (request['@type']) {
        'getChat' => {
          '@type': 'chat',
          'id': request['chat_id'],
          'title': 'New channel',
          'type': {'@type': 'chatTypeSupergroup', 'is_channel': true},
        },
        'getChats' => {
          '@type': 'chats',
          'chat_ids': [-10022],
        },
        _ => null,
      };
      await service.start(
        apiId: 12345,
        apiHash: 'abcdef0123456789abcdef0123456789',
      );
      td.auth('authorizationStateReady');
      await Future<void>.delayed(Duration.zero);
      td.events.add({
        '@type': 'updateChatAddedToList',
        'chat_id': -10021,
        'chat_list': {'@type': 'chatListMain'},
      });
      await Future<void>.delayed(Duration.zero);
      final joined = service.channels.single;
      expect(joined.id, -10021);
      expect(
        service.browseChannelMatches(joined, mode: AppInterface.music),
        isTrue,
      );

      await service.refreshChats();
      expect(
        service.channels.map((chat) => chat.id),
        containsAll([-10021, -10022]),
      );
    },
  );

  test(
    'invalid credentials fail before any native client is started',
    () async {
      final td = FakeTd();
      final service = TelegramService(
        Directory('unused'),
        MemoryVault(),
        transport: td,
      );
      addTearDown(service.shutdown);
      await service.start(apiId: -1, apiHash: 'invalid');
      expect(service.error, contains('API ID'));
      expect(td.requests, isEmpty);
    },
  );
}
