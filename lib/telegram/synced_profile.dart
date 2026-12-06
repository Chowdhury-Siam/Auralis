import 'phone_login.dart';

/// Portable Telegram setup details. TDLib authorization remains device-local.
class SyncedTelegramProfile {
  const SyncedTelegramProfile._(
    this.userId,
    this.apiId,
    this.apiHash,
    this.phone,
  );

  factory SyncedTelegramProfile.fromJson(Map<String, dynamic> json) {
    final userId = json['userId'],
        apiId = json['apiId'],
        hash = json['apiHash'];
    final phone = json['phone'];
    if (userId is! int ||
        userId <= 0 ||
        apiId is! int ||
        apiId <= 0 ||
        apiId > 2147483647 ||
        hash is! String ||
        !RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(hash) ||
        phone is! String) {
      throw const FormatException('Invalid Telegram setup profile.');
    }
    final normalized = internationalLoginNumber(
      phone.startsWith('+') ? phone : '+$phone',
    );
    return SyncedTelegramProfile._(userId, apiId, hash, normalized);
  }

  final int userId, apiId;
  final String apiHash, phone;
  String get maskedPhone => '•••• ${phone.substring(phone.length - 4)}';

  Map<String, dynamic> toJson() => {
    'userId': userId,
    'apiId': apiId,
    'apiHash': apiHash,
    'phone': phone,
  };
}
