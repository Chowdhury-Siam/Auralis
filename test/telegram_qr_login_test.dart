import 'dart:io';

import 'package:auralis/app.dart';
import 'package:auralis/qr_code_painter.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

const _waitPhone = 'authorizationStateWaitPhoneNumber';
const _waitQr = 'authorizationStateWaitOtherDeviceConfirmation';

class _QrLoginTd extends FakeTd {
  _QrLoginTd() {
    onRequest = (request) async {
      switch (request['@type']) {
        case 'getAuthorizationState':
          return {'@type': _waitPhone};
        case 'requestQrCodeAuthentication':
          showQr('first-token');
        case 'logOut':
          auth('authorizationStateLoggingOut');
          auth('authorizationStateClosed');
      }
      return null;
    };
  }

  void showQr(String token) => events.add({
    '@type': 'updateAuthorizationState',
    'authorization_state': {
      '@type': _waitQr,
      'link': 'tg://login?token=$token',
    },
  });
}

void main() {
  late Directory directory;
  late _QrLoginTd td;
  late MemoryVault vault;
  late TelegramService service;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('auralis-qr-login-');
    td = _QrLoginTd();
    vault = MemoryVault();
    service = TelegramService(
      directory,
      vault,
      transport: td,
      createTransport: _QrLoginTd.new,
      applicationApiId: 12345,
      applicationApiHash: 'a' * 32,
    );
    await service.start();
  });

  tearDown(() async {
    await service.shutdown();
    service.dispose();
    await directory.delete(recursive: true);
  });

  Future<void> showSignIn(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ListenableBuilder(
            listenable: service,
            builder: (_, _) => AuthForm(telegram: service),
          ),
        ),
      ),
    ),
  );

  testWidgets('Telegram updates the login QR and can require a password', (
    tester,
  ) async {
    await showSignIn(tester);
    await tester.tap(find.text('Sign in with QR code'));
    await tester.pumpAndSettle();
    final qr = find.bySemanticsLabel('Telegram sign-in QR code');
    expect(qr, findsOneWidget);
    expect(td.requests.last, {
      '@type': 'requestQrCodeAuthentication',
      'other_user_ids': <int>[],
    });

    QrCodePainter painter() =>
        tester
                .widget<CustomPaint>(
                  find.descendant(of: qr, matching: find.byType(CustomPaint)),
                )
                .painter!
            as QrCodePainter;
    final first = painter();
    td.showQr('second-test-token');
    await tester.pumpAndSettle();
    expect(service.authenticationQrLink, 'tg://login?token=second-test-token');
    expect(painter().shouldRepaint(first), isTrue);
    expect(find.textContaining('second-test-token'), findsNothing);
    expect(
      vault.data.keys,
      unorderedEquals(['apiId', 'apiHash', 'databaseKey']),
    );

    td.auth('authorizationStateWaitPassword');
    await tester.pumpAndSettle();
    expect(qr, findsNothing);
    expect(service.authenticationQrLink, isNull);
    expect(find.text('Two-step verification password'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'test-password');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(td.requests.last['@type'], 'checkAuthenticationPassword');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Cancel QR sign-in returns to phone sign-in', (tester) async {
    await showSignIn(tester);
    final before = Map.of(vault.data);
    await tester.tap(find.text('Sign in with QR code'));
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      final button = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, 'Use phone number instead'),
      );
      expect(button.onPressed, service.cancelQrLogin);
      await service.cancelQrLogin();
      expect(service.transport, isNot(same(td)));
    });
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('login-phone')), findsOneWidget);
    expect(find.bySemanticsLabel('Telegram sign-in QR code'), findsNothing);
    expect(service.authenticationQrLink, isNull);
    expect(vault.data, before);
    await tester.pumpWidget(const SizedBox());
  });
}
