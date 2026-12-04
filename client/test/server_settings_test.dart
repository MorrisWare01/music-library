import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:music_client/settings/server_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'fresh install has no server and never uses a bundled default',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(ServerSettings.read(prefs), isNull);
    },
  );

  test('saved address persists across settings reload', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await ServerSettings.save(prefs, ' https://music.example.com:9443/ ');
    await prefs.reload();
    expect(
      ServerSettings.read(prefs).toString(),
      'https://music.example.com:9443',
    );
  });

  test('invalid persisted address is unconfigured', () async {
    SharedPreferences.setMockInitialValues({'server_url': 'not a URL'});
    expect(ServerSettings.read(await SharedPreferences.getInstance()), isNull);
  });

  test('server changes never forward an old login token', () async {
    SharedPreferences.setMockInitialValues({
      'server_url': 'https://new.example.com',
      'session_server_url': 'https://old.example.com',
      'session_token': 'old-token',
      'account_id': 'old-account',
      'account_name': 'Old account',
    });
    final prefs = await SharedPreferences.getInstance();
    await ServerSettings.prepareAccess(prefs, ServerSettings.read(prefs));
    expect(prefs.getString('session_token'), isNull);
    expect(prefs.getString('account_id'), isNull);
    expect(prefs.getString('account_name'), isNull);
    await prefs.setString('session_token', 'new-token');
    await ServerSettings.prepareAccess(prefs, ServerSettings.read(prefs));
    expect(prefs.getString('session_token'), 'new-token');
    await ServerSettings.save(prefs, 'https://next.example.com');
    // Editing does not mutate credentials used by the still-active server.
    expect(prefs.getString('session_token'), 'new-token');
  });

  test('media namespace preserves legacy files but isolates other servers across restarts', () async {
    SharedPreferences.setMockInitialValues({
      'session_server_url': 'http://old.example.com',
    });
    final prefs = await SharedPreferences.getInstance();
    final old = Uri.parse('http://old.example.com');
    final next = Uri.parse('http://next.example.com');
    final namespace = await ServerSettings.mediaNamespace(prefs, next);
    expect(namespace, matches(RegExp(r'^[a-f0-9]{64}$')));
    await ServerSettings.prepareAccess(prefs, next);
    await prefs.reload();
    expect(await ServerSettings.mediaNamespace(prefs, next), namespace);
    expect(await ServerSettings.mediaNamespace(prefs, old), '');
    expect(
      await ServerSettings.mediaNamespace(
        prefs,
        Uri.parse('http://third.example.com'),
      ),
      isNot(namespace),
    );
  });

  test('rejects credentials, paths, parameters and invalid schemes', () {
    for (final raw in [
      '',
      'ftp://host',
      'https://user:pass@host',
      'https://host/path',
      'https://host?token=value',
      'https://host#fragment',
      'https://bad host',
      'https://host:99999',
      'https://host:0',
    ]) {
      expect(
        () => ServerSettings.validate(raw),
        throwsFormatException,
        reason: raw,
      );
    }
  });
}
