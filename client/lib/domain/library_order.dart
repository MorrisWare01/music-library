import 'library_entry.dart';

enum LibrarySort {
  nameAsc('名称正序'),
  nameDesc('名称倒序'),
  naturalAsc('自然正序'),
  naturalDesc('自然倒序'),
  manual('手动排序');

  const LibrarySort(this.label);
  final String label;
}

class LibraryOrder {
  const LibraryOrder({this.mode = LibrarySort.nameAsc, this.paths = const []});
  final LibrarySort mode;
  final List<String> paths;

  factory LibraryOrder.parse(Object? raw) {
    if (raw is! Map || raw['paths'] is! List) {
      throw const FormatException('library order');
    }
    final mode = LibrarySort.values
        .where((m) => m.name == raw['mode'])
        .firstOrNull;
    if (mode == null) throw const FormatException('library order mode');
    return LibraryOrder(
      mode: mode,
      paths: List<String>.unmodifiable((raw['paths'] as List).cast<String>()),
    );
  }

  Map<String, Object> toJson() => {'mode': mode.name, 'paths': paths};

  List<LibraryEntry> apply(List<LibraryEntry> entries) {
    final ranks = {for (var i = 0; i < paths.length; i++) paths[i]: i};
    final sorted = entries.toList();
    sorted.sort((a, b) {
      // Folder priority applies to every mode, including saved manual ranks.
      if (a.kind != b.kind) return a.kind == EntryKind.dir ? -1 : 1;
      if (mode == LibrarySort.manual) {
        final rank = (ranks[a.path.value] ?? paths.length).compareTo(
          ranks[b.path.value] ?? paths.length,
        );
        if (rank != 0) return rank;
      }
      // New entries follow saved items within their own group.
      final natural =
          mode == LibrarySort.naturalAsc || mode == LibrarySort.naturalDesc;
      var cmp = natural
          ? naturalNameCompare(a.name, b.name)
          : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      if (cmp == 0) cmp = a.name.compareTo(b.name);
      if (cmp == 0) cmp = a.path.value.compareTo(b.path.value);
      return mode == LibrarySort.nameDesc || mode == LibrarySort.naturalDesc
          ? -cmp
          : cmp;
    });
    return List.unmodifiable(sorted);
  }
}

/// Compare digit runs without parsing integers (arbitrarily long track numbers).
int naturalNameCompare(String a, String b) {
  final chunks = RegExp(r'\d+|\D+');
  final aa = chunks.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final bb = chunks.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < aa.length && i < bb.length; i++) {
    final x = aa[i];
    final y = bb[i];
    final digit = RegExp(r'^\d');
    int cmp;
    if (digit.hasMatch(x) && digit.hasMatch(y)) {
      final xx = x.replaceFirst(RegExp(r'^0+'), '');
      final yy = y.replaceFirst(RegExp(r'^0+'), '');
      cmp = xx.length.compareTo(yy.length);
      if (cmp == 0) cmp = xx.compareTo(yy);
      if (cmp == 0) cmp = x.length.compareTo(y.length);
    } else {
      cmp = x.compareTo(y);
    }
    if (cmp != 0) return cmp;
  }
  return aa.length.compareTo(bb.length);
}
