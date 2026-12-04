import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/library_entry.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/library_order.dart';

LibraryEntry entry(String name, {bool folder = false}) => LibraryEntry(
  name: name,
  path: LibraryPath('album/$name'),
  kind: folder ? EntryKind.dir : EntryKind.file,
);

void main() {
  final entries = [
    entry('10.mp3'),
    entry('2.mp3'),
    entry('Folder', folder: true),
    entry('1.mp3'),
  ];
  List<String> names(LibraryOrder order) =>
      order.apply(entries).map((e) => e.name).toList();

  test('name and natural rules retain folder priority in both directions', () {
    expect(names(const LibraryOrder()), ['Folder', '1.mp3', '10.mp3', '2.mp3']);
    expect(names(const LibraryOrder(mode: LibrarySort.nameDesc)), [
      'Folder',
      '2.mp3',
      '10.mp3',
      '1.mp3',
    ]);
    expect(names(const LibraryOrder(mode: LibrarySort.naturalAsc)), [
      'Folder',
      '1.mp3',
      '2.mp3',
      '10.mp3',
    ]);
    expect(names(const LibraryOrder(mode: LibrarySort.naturalDesc)), [
      'Folder',
      '10.mp3',
      '2.mp3',
      '1.mp3',
    ]);
    expect(entries.first.name, '10.mp3'); // Input is never mutated.
  });

  test('manual order keeps folders first and appends new entries within each group', () {
    expect(
      names(
        const LibraryOrder(
          mode: LibrarySort.manual,
          paths: ['album/2.mp3', 'album/deleted.mp3', 'album/Folder'],
        ),
      ),
      ['Folder', '2.mp3', '1.mp3', '10.mp3'],
    );
  });

  test('directories support all sorting rules and always precede songs', () {
    final mixed = [
      entry('0.mp3'),
      entry('Dir 10', folder: true),
      entry('Dir 2', folder: true),
    ];
    for (final mode in LibrarySort.values) {
      final order = LibraryOrder(
        mode: mode,
        paths: ['album/0.mp3', 'album/Dir 2', 'album/Dir 10'],
      );
      final result = order.apply(mixed);
      expect(
        result.take(2).every((entry) => entry.kind == EntryKind.dir),
        isTrue,
      );
      final expected = switch (mode) {
        LibrarySort.nameAsc || LibrarySort.naturalDesc => ['Dir 10', 'Dir 2'],
        _ => ['Dir 2', 'Dir 10'],
      };
      expect(result.take(2).map((entry) => entry.name), expected);
    }
    final result = const LibraryOrder(
      mode: LibrarySort.manual,
      paths: ['album/0.mp3'],
    ).apply(mixed);
    expect(
      result.last.name,
      '0.mp3',
    ); // New folders still precede ranked songs.
  });

  test(
    'natural comparison handles leading zeroes and very long digit runs',
    () {
      expect(naturalNameCompare('Track 2', 'track 10'), lessThan(0));
      expect(naturalNameCompare('2', '02'), lessThan(0));
      expect(
        naturalNameCompare(
          '999999999999999999999999999',
          '1000000000000000000000000000',
        ),
        lessThan(0),
      );
    },
  );

  test('preferences round trip and reject invalid modes', () {
    const order = LibraryOrder(
      mode: LibrarySort.manual,
      paths: ['album/2.mp3'],
    );
    expect(LibraryOrder.parse(order.toJson()).paths, order.paths);
    expect(LibraryOrder.parse(order.toJson()).mode, order.mode);
    expect(
      () => LibraryOrder.parse({'mode': 'bad', 'paths': []}),
      throwsFormatException,
    );
  });
}
