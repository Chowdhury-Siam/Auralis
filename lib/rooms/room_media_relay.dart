import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// Only the local native player receives the loopback URL. The Worker token is
/// kept in Dart and is never attached to native playback, redirects or disk.
class RoomMediaRelay {
  RoomMediaRelay(this.client, this.remote, this.token);
  final HttpClient client;
  final Uri Function(String songId) remote;
  final String token;
  final _capability = base64UrlEncode(
    List.generate(24, (index) => Random.secure().nextInt(256)),
  );
  HttpServer? _server;
  String? _active;
  bool _closed = false;

  Future<Uri> open(String id) async {
    final server = _server ??= await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    if (_closed) {
      await server.close(force: true);
      throw StateError('The room is no longer active.');
    }
    if (_active == null) server.listen(_serve);
    _active = id;
    return Uri.parse('http://127.0.0.1:${server.port}/$_capability/$id');
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    final parts = request.uri.pathSegments;
    try {
      if (_closed ||
          parts.length != 2 ||
          parts.first != _capability ||
          parts.last != _active ||
          !['GET', 'HEAD'].contains(request.method)) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      final forwarded = await client.openUrl(
        request.method,
        remote(parts.last),
      );
      forwarded.followRedirects = false;
      forwarded.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      forwarded.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (request.headers.value(HttpHeaders.rangeHeader) case final range?) {
        forwarded.headers.set(HttpHeaders.rangeHeader, range);
      }
      final audio = await forwarded.close().timeout(
        const Duration(seconds: 20),
      );
      response.statusCode = audio.statusCode;
      for (final name in [
        HttpHeaders.contentTypeHeader,
        HttpHeaders.contentLengthHeader,
        HttpHeaders.contentRangeHeader,
        HttpHeaders.acceptRangesHeader,
      ]) {
        if (audio.headers.value(name) case final value?) {
          response.headers.set(name, value);
        }
      }
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      await response.addStream(audio.timeout(const Duration(seconds: 25)));
    } catch (_) {
      try {
        response.statusCode = HttpStatus.badGateway;
      } catch (_) {
        // The player may have cancelled the range while seeking.
      }
    } finally {
      try {
        await response.close();
      } catch (_) {
        // The native player disconnected.
      }
    }
  }

  Future<void> close() async {
    _closed = true;
    await _server?.close(force: true);
  }
}
