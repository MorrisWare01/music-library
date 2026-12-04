import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/library_entry.dart';
import '../domain/library_path.dart';
import '../library/library_browser_controller.dart';
import '../search/library_search_controller.dart';
import 'batch_track_selection.dart';

/// A null searchFiles means a normal directory row; otherwise playback should
/// use the files in the displayed search result, not the current directory.
typedef LibraryTrackRowBuilder = Widget Function(
  BuildContext context,
  LibraryEntry entry,
  List<LibraryPath>? searchFiles,
);

class LibraryPageView extends ConsumerWidget {
  const LibraryPageView({
    super.key,
    required this.searchController,
    required this.onSearchChanged,
    required this.onOpenDirectory,
    required this.onOpenSearchDirectory,
    required this.onUp,
    required this.trackRowBuilder,
    this.onBatchDownload,
    this.onBatchAddToPlaylist,
  });

  final TextEditingController searchController;
  final ValueChanged<String> onSearchChanged;
  final ValueChanged<LibraryEntry> onOpenDirectory;
  final ValueChanged<LibraryPath> onOpenSearchDirectory;
  final VoidCallback onUp;
  final LibraryTrackRowBuilder trackRowBuilder;
  final Future<void> Function(List<String>)? onBatchDownload;
  final Future<void> Function(List<String>)? onBatchAddToPlaylist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final searching = ref.watch(
      librarySearchProvider.select((state) => state.query.isNotEmpty),
    );
    final browser = ref.watch(libraryBrowserProvider);
    final search = ref.watch(librarySearchProvider);
    final List<String> trackIds = searching
        ? <String>[
            for (final hit in search.hits ?? const [])
              if (hit.kind == EntryKind.file) hit.path.value,
          ]
        : [
            for (final entry in browser.page?.entries ?? const <LibraryEntry>[])
              if (entry.kind == EntryKind.file) entry.path.value,
          ];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: ValueListenableBuilder<TextEditingValue>(
            valueListenable: searchController,
            builder: (context, value, _) => TextField(
              controller: searchController,
              decoration: InputDecoration(
                hintText: '搜索',
                isDense: true,
                prefixIcon: const Icon(Icons.search),
                border: const OutlineInputBorder(),
                suffixIcon: value.text.trim().isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清除',
                        onPressed: () {
                          searchController.clear();
                          onSearchChanged('');
                        },
                        icon: const Icon(Icons.close),
                      ),
              ),
              onChanged: onSearchChanged,
            ),
          ),
        ),
        Expanded(
          child: BatchTrackSelection(
            key: ValueKey('library-${browser.path.value}-${search.query}'),
            trackIds: trackIds,
            onDownload: onBatchDownload,
            onAddToPlaylist: onBatchAddToPlaylist,
            header: searching
                ? Text(
                    '搜索结果 · ${trackIds.length} 首',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )
                : Row(
                    children: [
                      if (browser.path.parent != null)
                        IconButton(
                          tooltip: '上级',
                          icon: const Icon(Icons.arrow_upward),
                          onPressed: onUp,
                        ),
                      Expanded(
                        child: Text(
                          browser.path.value.isEmpty
                              ? '根目录'
                              : browser.path.value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
            child: searching
                ? _searchResults(context, search)
                : _directory(context, browser),
          ),
        ),
      ],
    );
  }

  Widget _directory(BuildContext context, LibraryBrowserState browser) {
    if (browser.loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (browser.error != null) {
      return Center(child: Text(browser.error!));
    }
    final entries = browser.page?.entries ?? const <LibraryEntry>[];
    if (entries.isEmpty) {
      return const Center(child: Text('这个目录是空的'));
    }
    return ListView.separated(
      itemCount: entries.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final entry = entries[index];
        if (entry.kind == EntryKind.dir) {
          return ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: Text(entry.name),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => onOpenDirectory(entry),
          );
        }
        return trackRowBuilder(context, entry, null);
      },
    );
  }

  Widget _searchResults(BuildContext context, LibrarySearchState search) {
    if (search.loading && search.hits == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (search.error != null) {
      return Center(child: Text(search.error!));
    }
    final hits = search.hits ?? const [];
    if (hits.isEmpty) {
      return const Center(child: Text('没有匹配的曲子'));
    }
    final files = List<LibraryPath>.unmodifiable([
      for (final hit in hits)
        if (hit.kind == EntryKind.file) hit.path,
    ]);
    return ListView.separated(
      itemCount: hits.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final hit = hits[index];
        if (hit.kind == EntryKind.dir) {
          return ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: Text(hit.name),
            subtitle: Text(hit.path.value),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => onOpenSearchDirectory(hit.path),
          );
        }
        return trackRowBuilder(
          context,
          LibraryEntry(
            name: hit.name,
            path: hit.path,
            kind: hit.kind,
            sizeBytes: hit.sizeBytes,
          ),
          files,
        );
      },
    );
  }
}
