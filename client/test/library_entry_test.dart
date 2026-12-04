import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/library_entry.dart';

void main() {
  test('parses a directory page into typed entries', () {
    final page = LibraryPage.parse(jsonDecode('''
{"path":"albums","entries":[
  {"name":"Live","path":"albums/Live","kind":"dir"},
  {"name":"b.mp3","path":"albums/b.mp3","kind":"file","sizeBytes":12}
]}
'''));
    expect(page.path.value, 'albums');
    expect(page.entries, hasLength(2));
    expect(page.entries[0].kind, EntryKind.dir);
    expect(page.entries[0].path.value, 'albums/Live');
    expect(page.entries[0].sizeBytes, isNull);
    expect(page.entries[1].kind, EntryKind.file);
    expect(page.entries[1].name, 'b.mp3');
    expect(page.entries[1].path.value, 'albums/b.mp3');
    expect(page.entries[1].sizeBytes, 12);
  });

  test('rejects an entry path with a parent segment', () {
    expect(
      () => LibraryPage.parse(jsonDecode('''
{"path":"","entries":[{"name":"x.mp3","path":"../x.mp3","kind":"file","sizeBytes":1}]}
''')),
      throwsFormatException,
    );
  });

  test('rejects a page path with a parent segment', () {
    expect(
      () => LibraryPage.parse(jsonDecode('{"path":"a/../b","entries":[]}')),
      throwsFormatException,
    );
  });
}
