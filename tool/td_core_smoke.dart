import 'dart:io';

import 'package:auralis/telegram/td_transport.dart';

/// No Telegram account, credentials, network requests or database setup.
Future<void> main(List<String> arguments) async {
  if (arguments.length != 1) {
    throw ArgumentError('Usage: dart run tool/td_core_smoke.dart <TDLib path>');
  }

  final library = File(arguments.single).absolute.path;
  final reports = <(Object?, Object?)>[];
  for (final useRust in [false, true]) {
    final client = TdTransport(useRust: useRust);
    try {
      await client.start(library);
      if (client.usesRust != useRust) {
        throw StateError('Expected TDLib transport useRust=$useRust');
      }
      final replies = await Future.wait([
        client.request({'@type': 'getAuthorizationState'}),
        client.request({'@type': 'getOption', 'name': 'version'}),
      ]);
      final state = replies[0]['@type'];
      final version = replies[1]['value'];
      if (state != 'authorizationStateWaitTdlibParameters' ||
          version is! String ||
          version.isEmpty) {
        throw StateError('Incorrect TDLib auth state or version');
      }
      if (client.usesNativeAuthorization) {
        try {
          await client.authorize({'op': 'request_qr'});
          throw StateError('QR sign-in was accepted before configuration');
        } on TdException catch (error) {
          if (error.code != 400) rethrow;
        }
      }
      reports.add((state, version));
    } finally {
      await client.close();
    }
  }
  if (reports.first != reports.last) {
    throw StateError('TDLib transports returned different protocol results');
  }
  stdout.writeln(
    'Dart and Rust TDLib ${reports.last.$2} started, returned '
    'ordered auth/version replies, and closed.',
  );
}
