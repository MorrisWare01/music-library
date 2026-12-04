import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/likes.dart';

void main() {
  test('toggle like inserts newest first and removes', () {
    final a = LibraryPath.tryParse('a.mp3')!;
    final b = LibraryPath.tryParse('dir/b.wav')!;

    final once = reduceLikes(LikesState.empty, ToggleLike(a));
    final twice = reduceLikes(once, ToggleLike(b));
    expect(twice.paths.map((path) => path.value).toList(), ['dir/b.wav', 'a.mp3']);
    expect(twice.contains(a), isTrue);

    final removed = reduceLikes(twice, ToggleLike(a));
    expect(removed.paths.map((path) => path.value).toList(), ['dir/b.wav']);
    expect(identical(reduceLikes(removed, ToggleLike(const LibraryPath('notes.txt'))), removed), isTrue);
    expect(identical(reduceLikes(removed, ToggleLike(const LibraryPath('.hidden.mp3'))), removed), isTrue);
  });

  test('decode likes drops unsafe, non-audio, and duplicate paths', () {
    final state = decodeLikes([
      'demo/tone.wav',
      '../x.mp3',
      'demo/tone.wav',
      'readme.txt',
      '.secret.mp3',
      'demo/.hidden/a.mp3',
      '',
    ]);
    expect(encodeLikes(state), ['demo/tone.wav']);
    expect(decodeLikes(null).paths, isEmpty);
  });
}
