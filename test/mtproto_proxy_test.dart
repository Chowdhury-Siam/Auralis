import 'dart:io';

import 'package:auralis/app.dart' show AuthForm;
import 'package:auralis/player.dart';
import 'package:auralis/setup_view.dart';
import 'package:auralis/telegram/mtproto_proxy.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/td_transport.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

const _secret = '0123456789abcdef0123456789abcdef';
const _link = 'https://t.me/proxy?server=Example.net&port=443&secret=$_secret';
const _alternate =
    'tg://proxy?server=other.example.net&port=443&secret=$_secret';

FakeTd _transport() =>
    FakeTd()
      ..onRequest = (json) async => switch (json['@type']) {
        'addProxy' => {'@type': 'addedProxy', 'id': 1},
        'pingProxy' => {'@type': 'seconds', 'seconds': .125},
        _ => null,
      };

class _FailingVault extends MemoryVault {
  @override
  Future<void> write(Json secrets) async => throw StateError('Write failed');
}

void main() {
  test(
    'accepts Telegram links and removes invalid and duplicate feed entries',
    () {
      final first = MtprotoProxy.fromLink(_link)!;
      expect(first.endpoint, 'example.net:443');
      expect(
        MtprotoProxy.fromFields(
          server: ' Example.net ',
          port: ' 443 ',
          secret: _secret,
        ),
        first,
      );
      expect(
        MtprotoProxy.fromFields(
          server: 'example.net',
          port: '0xff',
          secret: _secret,
        ),
        isNull,
      );
      expect(
        MtprotoProxy.fromLink(_link.replaceFirst('https://t.me/', 'tg://')),
        first,
      );
      expect(MtprotoProxy.fromLink(_link.replaceFirst('443', '65536')), isNull);
      expect(MtprotoProxy.fromLink('$_link&server=other.example.net'), isNull);
      expect(
        MtprotoProxy.fromLink(_link.replaceFirst('t.me', 't.me.example.net')),
        isNull,
      );
      expect(MtprotoProxy.fromLink(_link.replaceFirst(_secret, '00')), isNull);
      expect(
        MtprotoProxy.fromLink(_link.replaceFirst(_secret, 'dd$_secret')),
        isNotNull,
      );
      expect(
        MtprotoProxy.fromLink(
          _link.replaceFirst(_secret, 'ee${_secret}6578616d706c652e6e6574'),
        ),
        isNotNull,
      );
      expect(
        MtprotoProxy.fromLink(
          _link.replaceFirst('Example.net', '%5B2001%3Adb8%3A%3A1%5D'),
        )?.endpoint,
        '[2001:db8::1]:443',
      );
      expect(
        MtprotoProxyDirectory.parse(
          'not a proxy\r\n$_link\r\n$_alternate\r\n$_link',
        ),
        [first, MtprotoProxy.fromLink(_alternate)],
      );
    },
  );

  test(
    'queues the saved proxy before TDLib connects and can switch to direct',
    () async {
      final temp = await Directory.systemTemp.createTemp('auralis-mtproto');
      addTearDown(() => temp.delete(recursive: true));
      final store = MemoryVault();
      final initial = TelegramService(
        temp,
        MemoryVault(),
        proxyVault: store,
        transport: _transport(),
        applicationApiId: 1,
        applicationApiHash: _secret,
      );
      addTearDown(initial.shutdown);
      await initial.start(restoreOnly: true);
      expect(initial.state, 'disconnected');
      expect((initial.transport as FakeTd).requests, isEmpty);
      final proxy = MtprotoProxy.fromLink(_link)!;
      await initial.setMtprotoProxy(proxy);
      expect((initial.transport as FakeTd).requests, isEmpty);

      final transport = _transport();
      final savedAccount = MemoryVault()
        ..data = {'apiId': 1, 'apiHash': _secret, 'databaseKey': 'test-db-key'};
      final reopened = TelegramService(
        temp,
        savedAccount,
        proxyVault: store,
        transport: transport,
      );
      addTearDown(reopened.shutdown);
      await reopened.start(restoreOnly: true);
      expect(reopened.error, isNull);
      expect(transport.requests.map((request) => request['@type']), [
        'getAuthorizationState',
        'addProxy',
        'setTdlibParameters',
      ]);
      expect(transport.requests[1], {
        '@type': 'addProxy',
        'proxy': {
          '@type': 'proxy',
          'server': 'example.net',
          'port': 443,
          'type': {'@type': 'proxyTypeMtproto', 'secret': _secret},
        },
        'enable': true,
        'comment': 'Auralis',
      });

      transport.auth('authorizationStateWaitPhoneNumber');
      expect(
        await reopened.checkMtprotoProxy(proxy),
        const Duration(milliseconds: 125),
      );
      await reopened.setMtprotoProxy(null);
      expect(transport.requests.last['@type'], 'disableProxy');
      expect(store.data, isEmpty);
      expect(await reopened.readMtprotoProxy(), isNull);
    },
  );

  test('restores the live route when saving a new choice fails', () async {
    final transport = _transport();
    final store = _FailingVault()
      ..data = MtprotoProxy.fromLink(_link)!.toStorage();
    final telegram = TelegramService(
      Directory('unused'),
      MemoryVault(),
      proxyVault: store,
      transport: transport,
    )..state = 'authorizationStateWaitPhoneNumber';
    addTearDown(telegram.shutdown);
    await expectLater(
      telegram.setMtprotoProxy(MtprotoProxy.fromLink(_alternate)),
      throwsFormatException,
    );
    expect(transport.requests.map((request) => request['proxy']?['server']), [
      'other.example.net',
      'example.net',
    ]);
    expect(await telegram.readMtprotoProxy(), MtprotoProxy.fromLink(_link));
  });

  testWidgets('a proxy can be saved from the dialog before Telegram sign-in', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final transport = _transport();
    final store = MemoryVault();
    final telegram = TelegramService(
      Directory('unused'),
      MemoryVault(),
      proxyVault: store,
      transport: transport,
      applicationApiId: 1,
      applicationApiHash: _secret,
    );
    addTearDown(telegram.shutdown);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: AuthForm(telegram: telegram)),
        ),
      ),
    );
    await tester.tap(find.text('Telegram proxy'));
    await tester.pumpAndSettle();
    expect(find.text('Direct connection'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Paste link'));
    await tester.pumpAndSettle();
    final use = find.text('Use proxy link');
    await tester.enterText(
      find.widgetWithText(TextField, 'MTProto proxy link'),
      _link,
    );
    await tester.ensureVisible(use);
    await tester.tap(use);
    await tester.pumpAndSettle();
    expect(find.text('Selected proxy · example.net:443'), findsOneWidget);
    expect(
      find.text('Proxy saved for the next Telegram connection.'),
      findsOneWidget,
    );
    expect(MtprotoProxy.fromStorage(store.data), MtprotoProxy.fromLink(_link));
    expect(transport.requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('setup can save manual proxy details before opening sign-in', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final transport = _transport();
    final store = MemoryVault();
    final telegram = TelegramService(
      Directory('unused'),
      MemoryVault(),
      proxyVault: store,
      transport: transport,
      applicationApiId: 1,
      applicationApiHash: _secret,
    );
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy((_) async => {}),
      MemorySettings(),
    );
    addTearDown(telegram.shutdown);
    addTearDown(player.shutdown);
    await tester.pumpWidget(
      MaterialApp(
        home: SetupView(
          player: player,
          telegram: telegram,
          version: 'test',
          connectBuilder: (_) => Scaffold(
            body: SingleChildScrollView(child: AuthForm(telegram: telegram)),
          ),
          onFinished: () {},
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('setup-next')));
    await tester.pumpAndSettle();
    expect(find.byType(AuthForm), findsNothing);
    final openProxy = find.widgetWithText(OutlinedButton, 'Telegram proxy');
    await tester.ensureVisible(openProxy);
    await tester.tap(openProxy);
    await tester.pumpAndSettle();

    Future<void> enter(String label, String value) async {
      final field = find.widgetWithText(TextField, label);
      await tester.ensureVisible(field);
      await tester.enterText(field, value);
      await tester.pumpAndSettle();
    }

    final useProxy = find.widgetWithText(FilledButton, 'Use proxy');
    Future<void> save() async {
      await tester.ensureVisible(useProxy);
      await tester.tap(useProxy);
      await tester.pumpAndSettle();
    }

    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, 'Secret'))
          .obscureText,
      isTrue,
    );
    await enter('Server', 'example.net');
    await enter('Port', '65536');
    await enter('Secret', _secret);
    await save();
    expect(find.textContaining('port from 1 to 65535'), findsOneWidget);
    expect(store.data, isEmpty);
    await enter('Port', '443');
    await save();
    expect(MtprotoProxy.fromStorage(store.data), MtprotoProxy.fromLink(_link));
    expect(find.text('Selected proxy · example.net:443'), findsOneWidget);
    expect(find.text('Fetch public proxies'), findsOneWidget);
    expect(transport.requests, isEmpty);

    await tester.tap(find.widgetWithText(TextButton, 'Close'));
    await tester.pumpAndSettle();
    final signIn = find.widgetWithText(FilledButton, 'Connect Telegram');
    await tester.ensureVisible(signIn);
    await tester.tap(signIn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(AuthForm), findsOneWidget);
    expect(transport.requests, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
