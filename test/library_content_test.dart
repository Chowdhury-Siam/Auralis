import 'dart:io';
import 'dart:math';

import 'package:auralis/library_content.dart';
import 'package:auralis/models.dart';
import 'package:auralis/storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'local lyric translations follow the media fingerprint on this device',
    () {
      final phone = AppSettings(File('android'));
      final desktop = AppSettings(File('windows'));
      final a = PortableContent(phone), b = PortableContent(desktop);
      Track copy(String id) => Track(
        id: id,
        title: 'Song',
        artist: 'Artist',
        source: 'Local',
        localUri: Uri.parse('file:///music/$id.mp3'),
      );
      const variant = 'translation-en-fixture';
      expect(
        a.trackKey('translation', copy('phone'), variant: variant),
        isNull,
      );
      phone.localMediaLinks['phone'] = 'a' * 64;
      desktop.localMediaLinks['desktop'] = 'a' * 64;
      desktop.localMediaLinks['other'] = 'b' * 64;
      final shared = a.trackKey('translation', copy('phone'), variant: variant);
      expect(shared, isNotNull);
      expect(
        b.trackKey('translation', copy('desktop'), variant: variant),
        shared,
      );
      expect(
        b.trackKey('translation', copy('other'), variant: variant),
        isNot(shared),
      );
    },
  );

  test(
    'saved library content and previous device data survive restart',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'auralis-content-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/settings.json');
      final settings = AppSettings(file)
        ..favoriteIds = {'-12:19'}
        ..syncState = {
          'scope': 'existing-device',
          'dirty': ['pending'],
        };
      final content = PortableContent(settings);
      final random = Random(27);
      final lyrics = List.generate(50000, (_) => random.nextInt(256));
      final id = PortableContent.key('lyrics', '-12:19');
      await content.write(id, lyrics);

      final reopened = AppSettings(file);
      await reopened.load();
      final savedContent = PortableContent(reopened);
      expect(reopened.favoriteIds, {'-12:19'});
      expect(reopened.syncState, settings.syncState);
      expect(await savedContent.read(id), lyrics);

      await savedContent.write(id, null);
      expect(await savedContent.read(id), isNull);
    },
  );
}
