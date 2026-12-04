import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:path/path.dart' as p;

void main() {
  test('accepts a relative path and rejects escape segments', () {
    expect(LibraryPath.tryParse('')!.value, '');
    expect(LibraryPath.tryParse('a/b')!.value, 'a/b');
    expect(LibraryPath.tryParse('a/b')!.parent!.value, 'a');
    expect(LibraryPath.tryParse('a')!.parent!.value, '');
    expect(LibraryPath.tryParse('')!.parent, isNull);
    expect(LibraryPath.tryParse('/etc/passwd'), isNull);
    expect(LibraryPath.tryParse(r'a\b'), isNull);
    expect(LibraryPath.tryParse('a/../b'), isNull);
    expect(LibraryPath.tryParse('../b'), isNull);
    expect(LibraryPath.tryParse('a/./b'), isNull);
    expect(LibraryPath.tryParse('a//b'), isNull);
  });

  test('download destination stays under the library folder in Music', () {
    expect(
      downloadDestination('/Music', 'a/b.mp3'),
      p.normalize(p.join('/Music', downloadLibraryDirName, 'a', 'b.mp3')),
    );
    expect(downloadDestination('/docs', '../etc/passwd'), isNull);
    expect(downloadDestination('/docs', '/etc/passwd'), isNull);
    expect(downloadDestination('/docs', 'a/../../etc/passwd'), isNull);
    expect(downloadDestination('/docs', r'..\secret.mp3'), isNull);
  });

  test('macOS downloads live directly under Music/音乐库', () {
    const music = '/Users/test/Music';
    expect(
      downloadLibraryRoot(music, directoryName: macOSDownloadDirName),
      p.normalize(p.join(music, '音乐库')),
    );
    expect(
      downloadDestination(
        music,
        'album/track.mp3',
        directoryName: macOSDownloadDirName,
      ),
      p.normalize(p.join(music, '音乐库', 'album', 'track.mp3')),
    );
    expect(
      downloadDestination(
        music,
        '../outside.mp3',
        directoryName: macOSDownloadDirName,
      ),
      isNull,
    );
  });

  test('playback cache destination stays under .playback-cache', () {
    expect(
      playbackCacheDestination('/docs', 'a/b.mp3'),
      p.normalize(p.join('/docs', 'music', '.playback-cache', 'a', 'b.mp3')),
    );
    expect(playbackCacheDestination('/docs', '../etc/passwd'), isNull);
  });
}
