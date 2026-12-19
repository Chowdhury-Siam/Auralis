import 'dart:io';

import 'package:auralis/app.dart' show AuthForm;
import 'package:auralis/player.dart';
import 'package:auralis/setup_view.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

const _apiHash = '0123456789abcdef0123456789abcdef';

void main() {
  test('upgrade removes legacy routes without touching the Telegram account', () async {
    final temp = await Directory.systemTemp.createTemp('auralis-direct');
    addTearDown(() => temp.delete(recursive: true));
    final legacy = File('${temp.path}/telegram-proxy.dpapi');
    await legacy.writeAsString('opaque legacy ciphertext');
    final account = MemoryVault()
      ..data = {'apiId': 1, 'apiHash': _apiHash, 'databaseKey': 'test-db-key'};
    final previous = Map.of(account.data);
    final transport = FakeTd()
      ..onRequest = (request) async => request['@type'] == 'getProxies'
          ? {'@type': 'addedProxies', 'proxies': [{'id': 7}, {'id': 9}]}
          : null;
    final service = TelegramService(
      temp,
      account,
      transport: transport,
      retiredProxyFile: legacy,
    );
    addTearDown(service.shutdown);
    await service.start(restoreOnly: true);
    expect(service.error, isNull);
    expect(transport.requests.map((request) => request['@type']), [
      'getAuthorizationState',
      'disableProxy',
      'setTdlibParameters',
      'getProxies',
      'removeProxy',
      'removeProxy',
    ]);
    expect(transport.requests.last['proxy_id'], 9);
    expect(await legacy.exists(), isFalse);
    expect(account.data, containsPair('databaseKey', previous['databaseKey']));
    expect(account.data, containsPair('apiHash', previous['apiHash']));
  });

  test('failed legacy cleanup keeps the migration signal for retry', () async {
    final temp = await Directory.systemTemp.createTemp('auralis-direct-retry');
    addTearDown(() => temp.delete(recursive: true));
    final legacy = File('${temp.path}/telegram-proxy.aesgcm');
    await legacy.writeAsString('opaque legacy ciphertext');
    final transport = FakeTd()
      ..onRequest = (request) async => request['@type'] == 'getProxies'
          ? {'@type': 'error', 'code': 500}
          : null;
    final service = TelegramService(
      temp,
      MemoryVault()
        ..data = {'apiId': 1, 'apiHash': _apiHash, 'databaseKey': 'test-db-key'},
      transport: transport,
      retiredProxyFile: legacy,
    );
    addTearDown(service.shutdown);
    await service.start(restoreOnly: true);
    expect(service.error, isNull);
    expect(await legacy.exists(), isTrue);
  });

  testWidgets('Telegram sign-in and setup no longer offer a proxy', (tester) async {
    tester.view.physicalSize = const Size(390, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final service = TelegramService(
      Directory('unused'),
      MemoryVault(),
      transport: FakeTd(),
      applicationApiId: 1,
      applicationApiHash: _apiHash,
    );
    final player = PlayerController(
      FakeAudio(),
      TelegramStreamProxy((_) async => {}),
      MemorySettings(),
    );
    addTearDown(service.shutdown);
    addTearDown(player.shutdown);
    await tester.pumpWidget(MaterialApp(
      home: SetupView(
        player: player,
        telegram: service,
        version: 'test',
        connectBuilder: (_) => Scaffold(
          body: SingleChildScrollView(child: AuthForm(telegram: service)),
        ),
        onFinished: () {},
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('setup-next')));
    await tester.pumpAndSettle();
    expect(find.text('Telegram proxy'), findsNothing);
    final connect = find.text('Connect Telegram');
    await tester.ensureVisible(connect);
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(find.byType(AuthForm), findsOneWidget);
    expect(find.text('Telegram proxy'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
