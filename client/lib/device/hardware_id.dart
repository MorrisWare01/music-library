import 'dart:io';

final _platformUuid = RegExp(r'"IOPlatformUUID"\s*=\s*"([^"]+)"');

/// Reads the stable hardware id: macOS `IOPlatformUUID`, Linux `/etc/machine-id`.
Future<String?> readPlatformHardwareId() async {
  if (Platform.isMacOS) {
    final result = await Process.run('ioreg', [
      '-rd1',
      '-c',
      'IOPlatformExpertDevice',
    ]);
    if (result.exitCode != 0) {
      return null;
    }
    return platformUuidFromIoreg(result.stdout.toString());
  }
  if (Platform.isLinux) {
    for (final path in const ['/etc/machine-id', '/var/lib/dbus/machine-id']) {
      final file = File(path);
      if (!await file.exists()) {
        continue;
      }
      final text = await file.readAsString();
      if (text.trim().isNotEmpty) {
        return text;
      }
    }
  }
  return null;
}

String? platformUuidFromIoreg(String output) {
  return _platformUuid.firstMatch(output)?.group(1);
}
