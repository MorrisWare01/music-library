import 'dart:math';

final class AccountSession {
  final String token;
  final String id;
  final String username;

  const AccountSession({
    required this.token,
    required this.id,
    required this.username,
  });
}

final class CatalogAccess {
  final String deviceId;
  final AccountSession? account;

  const CatalogAccess({required this.deviceId, this.account});

  bool get isGuest => account == null;
}

/// Guest data keeps [base]. An account gets its own key.
String scopedPreferenceKey(String base, AccountSession? account) {
  final id = account?.id;
  if (id == null || id.isEmpty) {
    return base;
  }
  return '$base:$id';
}

const deviceIdKey = 'device_id';
const sessionTokenKey = 'session_token';
const sessionAccountIdKey = 'account_id';
const sessionUsernameKey = 'account_name';

final _hardwareIdPattern = RegExp(r'^[A-Za-z0-9-]{8,128}$');

String? normalizeHardwareId(String? raw) {
  if (raw == null) {
    return null;
  }
  final trimmed = raw.trim();
  if (!_hardwareIdPattern.hasMatch(trimmed)) {
    return null;
  }
  return trimmed;
}

AccountSession? accountFromStored({
  String? token,
  String? id,
  String? username,
}) {
  if (token == null ||
      token.isEmpty ||
      id == null ||
      id.isEmpty ||
      username == null ||
      username.isEmpty) {
    return null;
  }
  return AccountSession(token: token, id: id, username: username);
}

AccountSession parseAccountSession(Object? decoded) {
  if (decoded is! Map) {
    throw const FormatException('session');
  }
  final token = decoded['token'];
  final account = decoded['account'];
  if (token is! String || token.isEmpty || account is! Map) {
    throw const FormatException('session');
  }
  final id = account['id'];
  final username = account['username'];
  if (id is! String || id.isEmpty || username is! String || username.isEmpty) {
    throw const FormatException('session');
  }
  return AccountSession(token: token, id: id, username: username);
}

/// Stored id wins. Otherwise the hardware id. Otherwise [mint].
Future<String> loadDeviceId({
  required String? stored,
  required Future<String?> Function() readHardware,
  required Future<void> Function(String id) persist,
  String Function()? mint,
}) async {
  final kept = normalizeHardwareId(stored);
  if (kept != null) {
    return kept;
  }
  String? hardware;
  try {
    hardware = await readHardware();
  } catch (_) {
    hardware = null;
  }
  final id = normalizeHardwareId(hardware) ?? (mint ?? mintDeviceId)();
  final normalized = normalizeHardwareId(id);
  if (normalized == null) {
    throw const FormatException('device id');
  }
  await persist(normalized);
  return normalized;
}

String mintDeviceId() {
  final random = Random.secure();
  final buffer = StringBuffer();
  for (var i = 0; i < 16; i++) {
    buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}
