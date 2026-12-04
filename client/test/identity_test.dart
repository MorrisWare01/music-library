import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/device/hardware_id.dart';
import 'package:music_client/domain/identity.dart';

void main() {
  test('keeps a stored device id ahead of the hardware id', () async {
    var saved = false;
    final id = await loadDeviceId(
      stored: 'aaaaaaaa',
      readHardware: () async => 'bbbbbbbb',
      persist: (_) async => saved = true,
    );
    expect(id, 'aaaaaaaa');
    expect(saved, isFalse);
  });

  test('uses the hardware id when nothing usable is stored', () async {
    String? saved;
    final id = await loadDeviceId(
      stored: 'bad id',
      readHardware: () async => ' CCCCCCCC-DDDD ',
      persist: (value) async => saved = value,
    );
    expect(id, 'CCCCCCCC-DDDD');
    expect(saved, 'CCCCCCCC-DDDD');
  });

  test('mints an id when the hardware id is missing', () async {
    final id = await loadDeviceId(
      stored: null,
      readHardware: () async => null,
      persist: (_) async {},
      mint: () => '0123456789abcdef',
    );
    expect(id, '0123456789abcdef');
    expect(normalizeHardwareId('account:abcdef'), isNull);
    expect(normalizeHardwareId('short'), isNull);
  });

  test('parses a login session and ignores a partial stored session', () {
    final session = parseAccountSession({
      'token': 'abc',
      'account': {'id': 'id-1', 'username': 'ada'},
    });
    expect(session.token, 'abc');
    expect(session.id, 'id-1');
    expect(scopedPreferenceKey('local_playlists', null), 'local_playlists');
    expect(
      scopedPreferenceKey('local_playlists', session),
      'local_playlists:id-1',
    );
    expect(() => parseAccountSession({'token': 'abc'}), throwsFormatException);
    expect(accountFromStored(token: 'abc', id: 'id-1', username: ''), isNull);
    expect(
      accountFromStored(token: 'abc', id: 'id-1', username: 'ada')?.username,
      'ada',
    );
  });

  test('reads the platform UUID from ioreg output', () {
    const output = '''
+-o Root  <class IORegistryEntry>
  | "IOPlatformUUID" = "A1B2C3D4-E5F6-7890-ABCD-EF1234567890"
''';
    expect(
      platformUuidFromIoreg(output),
      'A1B2C3D4-E5F6-7890-ABCD-EF1234567890',
    );
    expect(platformUuidFromIoreg('no uuid'), isNull);
  });
}
