import 'dart:convert';
import 'dart:io';

import 'td_transport.dart';

class MtprotoProxy {
  const MtprotoProxy._(this.server, this.port, this._secret);

  final String server;
  final int port;
  final String _secret;

  String get endpoint => '${server.contains(':') ? '[$server]' : server}:$port';

  static final _dnsLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
  static final _decimalPort = RegExp(r'^[0-9]{1,5}$');
  static final _hex = RegExp(r'^[0-9a-fA-F]{32,510}$');
  static final _base64Url = RegExp(r'^[A-Za-z0-9_-]{22,340}={0,2}$');

  static MtprotoProxy? fromFields({
    required String server,
    required String port,
    required String secret,
  }) {
    final rawPort = port.trim();
    if (!_decimalPort.hasMatch(rawPort)) return null;
    return _validated(server.trim(), int.parse(rawPort), secret.trim());
  }

  static MtprotoProxy? fromLink(String text) {
    final value = text.trim();
    if (value.isEmpty || value.length > 2048) return null;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.hasFragment) {
      return null;
    }
    final telegramLink =
        uri.scheme == 'tg' && uri.host == 'proxy' && uri.path.isEmpty;
    final webLink =
        uri.scheme == 'https' &&
        (uri.host == 't.me' || uri.host == 'telegram.me') &&
        uri.path == '/proxy';
    if (!telegramLink && !webLink) return null;
    try {
      final fields = uri.queryParametersAll;
      final server = fields['server']?.singleOrNull;
      final rawPort = fields['port']?.singleOrNull;
      final secret = fields['secret']?.singleOrNull;
      if (server == null || rawPort == null || secret == null) return null;
      return fromFields(server: server, port: rawPort, secret: secret);
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  static MtprotoProxy? fromStorage(Json data) => switch (data) {
    {
      'server': final String server,
      'port': final int port,
      'secret': final String secret,
    } =>
      _validated(server, port, secret),
    _ => null,
  };

  static MtprotoProxy? _validated(String host, int port, String secret) {
    if (host.isEmpty || host.length > 253 || port < 1 || port > 65535) {
      return null;
    }
    var server = host.toLowerCase();
    if (server.startsWith('[') && server.endsWith(']')) {
      server = server.substring(1, server.length - 1);
      if (!server.contains(':')) return null;
    }
    final ip = InternetAddress.tryParse(server);
    if (ip == null && !server.split('.').every(_dnsLabel.hasMatch)) return null;

    final List<int> bytes;
    if (secret.length.isEven && _hex.hasMatch(secret)) {
      bytes = [
        for (var i = 0; i < secret.length; i += 2)
          int.parse(secret.substring(i, i + 2), radix: 16),
      ];
    } else if (_base64Url.hasMatch(secret)) {
      try {
        bytes = base64Url.decode(base64Url.normalize(secret));
      } on FormatException {
        return null;
      }
    } else {
      return null;
    }
    if (bytes.length != 16 &&
        !(bytes.length == 17 && bytes.first == 0xdd) &&
        !(bytes.length >= 18 && bytes.length <= 255 && bytes.first == 0xee)) {
      return null;
    }
    final hex = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return MtprotoProxy._(ip?.address ?? server, port, hex);
  }

  Json toStorage() => {'server': server, 'port': port, 'secret': _secret};

  Json toTdlib() => {
    '@type': 'proxy',
    'server': server,
    'port': port,
    'type': {'@type': 'proxyTypeMtproto', 'secret': _secret},
  };

  @override
  bool operator ==(Object other) =>
      other is MtprotoProxy &&
      other.server == server &&
      other.port == port &&
      other._secret == _secret;

  @override
  int get hashCode => Object.hash(server, port, _secret);
}

class MtprotoProxyDirectory {
  static final _verified = Uri.https(
    'raw.githubusercontent.com',
    '/SoliSpirit/mtproto/master/verified.txt',
  );

  static List<MtprotoProxy> parse(String body) {
    final proxies = <MtprotoProxy>{};
    for (final line in const LineSplitter().convert(body)) {
      if (MtprotoProxy.fromLink(line) case final proxy?) proxies.add(proxy);
      if (proxies.length == 100) break;
    }
    return List.unmodifiable(proxies);
  }

  static Future<List<MtprotoProxy>> fetch() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    Future<List<MtprotoProxy>> download() async {
      final request = await client.getUrl(_verified);
      request.followRedirects = false;
      final response = await request.close();
      const maxBytes = 128 * 1024;
      if (response.statusCode != HttpStatus.ok ||
          response.contentLength > maxBytes) {
        throw const HttpException('Proxy list is unavailable.');
      }
      final bytes = <int>[];
      await for (final chunk in response) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const HttpException('Proxy list is too large.');
        }
        bytes.addAll(chunk);
      }
      return parse(utf8.decode(bytes));
    }

    try {
      return await download().timeout(const Duration(seconds: 12));
    } finally {
      client.close(force: true);
    }
  }
}
