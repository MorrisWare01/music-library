import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Resolves the OS user Music folder, or [getApplicationDocumentsDirectory] as fallback.
Future<String> resolveSystemMusicDirectory() async {
  if (Platform.isWindows) {
    final profile = Platform.environment['USERPROFILE'];
    if (profile != null && profile.isNotEmpty) {
      return p.join(profile, 'Music');
    }
  }
  if (Platform.isMacOS) {
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      return p.join(home, 'Music');
    }
  }
  if (Platform.isLinux) {
    final home = Platform.environment['HOME'] ?? '';
    var dir = Platform.environment['XDG_MUSIC_DIR'];
    if (dir != null && dir.isNotEmpty) {
      dir = dir.replaceAll(r'$HOME', home);
      return dir;
    }
    if (home.isNotEmpty) {
      return p.join(home, 'Music');
    }
  }
  if (Platform.isAndroid) {
    final dirs = await getExternalStorageDirectories(
      type: StorageDirectory.music,
    );
    if (dirs != null && dirs.isNotEmpty) {
      return dirs.first.path;
    }
  }
  return (await getApplicationDocumentsDirectory()).path;
}