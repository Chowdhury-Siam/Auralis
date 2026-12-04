import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

class CredentialCipher {
  CredentialCipher(String code, this.scope)
    : _bytes = [
        for (var i = 0; i < code.length; i += 2)
          int.parse(code.substring(i, i + 2), radix: 16),
      ] {
    if (_bytes.length != 32) throw const FormatException('Invalid sync code.');
  }

  final List<int> _bytes;
  final String scope;
  static final _algorithm = AesGcm.with256bits();
  SecretKey get _key => SecretKey(_bytes);

  String digest(String value) => crypto.Hmac(
    crypto.sha256,
    _bytes,
  ).convert(utf8.encode('$scope:$value')).toString();

  List<int> _aad(String id) => utf8.encode('auralis-credential-v1:$scope:$id');

  Future<String> seal(String id, Object value) async {
    final box = await _algorithm.encrypt(
      utf8.encode(jsonEncode(value)),
      secretKey: _key,
      aad: _aad(id),
    );
    return base64Encode(box.concatenation());
  }

  Future<Object?> open(String id, String wire) async {
    final box = SecretBox.fromConcatenation(
      base64Decode(wire),
      nonceLength: 12,
      macLength: 16,
    );
    return jsonDecode(
      utf8.decode(
        await _algorithm.decrypt(box, secretKey: _key, aad: _aad(id)),
      ),
    );
  }
}
