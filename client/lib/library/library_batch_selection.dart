import '../domain/library_entry.dart';
import '../domain/library_path.dart';
import 'library_browser_controller.dart';

/// Resolves a mixed selection to unique songs before performing any action.
/// A failed directory read aborts the whole operation so it can be retried.
Future<List<String>> resolveLibrarySelection({
  required LibraryBrowserRepository repository,
  required Uri base,
  required List<LibraryEntry> entries,
  required List<String> selectedPaths,
}) async {
  final songs = <String>{};
  final visited = <String>{};

  Future<void> collect(LibraryEntry entry) async {
    if (entry.kind == EntryKind.file) {
      songs.add(entry.path.value);
      return;
    }
    if (!visited.add(entry.path.value)) return;
    final page = await repository
        .fetch(base, entry.path)
        .timeout(const Duration(seconds: 30));
    if (page.path.value != entry.path.value) {
      throw const FormatException('Unexpected library directory');
    }
    for (final child in page.entries) {
      // Only descend into this directory, never a parent or sibling.
      if (LibraryPath.tryParse(child.path.value) == null ||
          child.path.parent?.value != entry.path.value) {
        throw const FormatException('Unexpected library entry');
      }
      await collect(child);
    }
  }

  final byPath = {for (final entry in entries) entry.path.value: entry};
  for (final path in selectedPaths) {
    final entry = byPath[path];
    if (entry != null) await collect(entry);
  }
  return songs.toList();
}
