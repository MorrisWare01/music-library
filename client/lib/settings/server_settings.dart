import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/library_client.dart';
import '../domain/identity.dart';

/// Device-local configuration, independent of bundled assets and app updates.
class ServerSettings {
  static const key = 'server_url';

  static Uri? read(SharedPreferences prefs) {
    final raw = prefs.getString(key);
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      return validate(raw);
    } on FormatException {
      return null;
    }
  }

  static Uri validate(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        RegExp(r'\s').hasMatch(raw.trim())) {
      throw const FormatException('请输入不含账号、路径或参数的 HTTP(S) 服务器地址');
    }
    try {
      if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) {
        throw const FormatException('服务器端口必须在 1–65535 之间');
      }
      return parseBaseUrl(raw);
    } on ArgumentError {
      throw const FormatException('服务器地址或端口无效');
    }
  }

  /// Existing downloads/cache belong to the first configured server. Other
  /// servers get a stable namespace, so identical relative paths never alias.
  static Future<String> mediaNamespace(
    SharedPreferences prefs,
    Uri? server,
  ) async {
    if (server == null) return '';
    const key = 'media_legacy_server_url';
    var legacy = prefs.getString(key);
    if (legacy == null) {
      legacy = prefs.getString('session_server_url') ?? server.toString();
      if (!await prefs.setString(key, legacy)) throw StateError('无法保存媒体服务器');
    }
    return legacy == server.toString()
        ? ''
        : sha256.convert(utf8.encode(server.toString())).toString();
  }

  /// Bind credentials to the active server before any authenticated request.
  static Future<void> prepareAccess(
    SharedPreferences prefs,
    Uri? server,
  ) async {
    if (server == null) return;
    final address = server.toString();
    if (prefs.getString('session_server_url') == address) return;
    for (final key in [
      sessionTokenKey,
      sessionAccountIdKey,
      sessionUsernameKey,
    ]) {
      if (!await prefs.remove(key)) throw StateError('无法清理旧服务器登录状态');
    }
    if (!await prefs.setString('session_server_url', address)) {
      throw StateError('无法保存登录服务器');
    }
  }

  static Future<void> save(SharedPreferences prefs, String raw) async {
    final uri = validate(raw);
    if (!await prefs.setString(key, uri.toString())) {
      throw StateError('无法保存服务器地址');
    }
  }
}
