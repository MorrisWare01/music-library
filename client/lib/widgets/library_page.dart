import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/library_entry.dart';
import '../domain/library_path.dart';
import '../domain/library_order.dart';
import '../library/library_order_controller.dart';
import '../library/library_batch_selection.dart';
import '../library/library_browser_controller.dart';
import '../search/library_search_controller.dart';
import 'batch_track_selection.dart';
import 'library_order_dialog.dart';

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
    final ordering = ref.watch(libraryOrderProvider);
    final entries = ordering.order.apply(browser.page?.entries ?? const []);
    final loading = searching ? search.loading : browser.loading;
    Future<void> refresh() async {
      if (searching) {
        await ref
            .read(librarySearchProvider.notifier)
            .refresh(base: browser.base);
      } else {
        ref.invalidate(libraryOrderProvider);
        await ref.read(libraryBrowserProvider.notifier).load();
      }
    }

    final List<String> trackIds = searching
        ? <String>[
            for (final hit in search.hits ?? const [])
              if (hit.kind == EntryKind.file) hit.path.value,
          ]
        : [
            for (final entry in entries)
              if (entry.kind == EntryKind.file) entry.path.value,
          ];
    final selectableEntries = searching
        ? [
            for (final hit in search.hits ?? const [])
              LibraryEntry(
                name: hit.name,
                path: hit.path,
                kind: hit.kind,
                sizeBytes: hit.sizeBytes,
              ),
          ]
        : entries;
    final repository = ref.read(libraryBrowserRepositoryProvider);
    Future<void> runBatch(
      List<String> paths,
      Future<void> Function(List<String>) action,
    ) async {
      final base = browser.base;
      if (base == null) throw StateError('Library server is not configured');
      final songs = await resolveLibrarySelection(
        repository: repository,
        base: base,
        entries: selectableEntries,
        selectedPaths: paths,
      );
      if (!context.mounted) return;
      if (songs.isEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('所选项目中没有歌曲')));
        return;
      }
      await action(songs);
    }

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
            trackIds: [for (final entry in selectableEntries) entry.path.value],
            selectionUnit: '项',
            onDownload: onBatchDownload == null
                ? null
                : (paths) => runBatch(paths, onBatchDownload!),
            onAddToPlaylist: onBatchAddToPlaylist == null
                ? null
                : (paths) => runBatch(paths, onBatchAddToPlaylist!),
            header: Row(
              children: [
                Expanded(
                  child: searching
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
                ),
              ],
            ),
            actions: [
              if (!searching)
                PopupMenuButton<LibrarySort>(
                  tooltip: ordering.saving ? '正在保存排序' : '排序',
                  enabled:
                      ordering.ready &&
                      !ordering.saving &&
                      !browser.loading &&
                      browser.error == null,
                  initialValue: ordering.order.mode,
                  icon: const Icon(Icons.sort),
                  itemBuilder: (_) => [
                    for (final mode in LibrarySort.values)
                      PopupMenuItem(value: mode, child: Text(mode.label)),
                  ],
                  onSelected: (mode) async {
                    final controller = ref.read(libraryOrderProvider.notifier);
                    var order = LibraryOrder(
                      mode: mode,
                      paths: ordering.order.paths,
                    );
                    if (mode == LibrarySort.manual) {
                      final paths = await showDialog<List<String>>(
                        context: context,
                        builder: (_) => LibraryOrderDialog(entries: entries),
                      );
                      if (paths == null || !context.mounted) return;
                      if (!identical(
                        ref.read(libraryOrderProvider),
                        ordering,
                      )) {
                        return;
                      }
                      order = LibraryOrder(mode: mode, paths: paths);
                    }
                    await controller.save(order);
                  },
                ),
              IconButton(
                tooltip: '刷新',
                onPressed: loading ? null : refresh,
                icon: const Icon(Icons.refresh),
              ),
            ],
            child: Column(
              children: [
                if (!searching && ordering.error != null)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(ordering.error!),
                  ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: refresh,
                    child: searching
                        ? _searchResults(context, search)
                        : _directory(context, browser, entries),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // Empty and error states must also support pull-to-refresh.
  Widget _status(Widget child) => CustomScrollView(
    physics: const AlwaysScrollableScrollPhysics(),
    slivers: [
      SliverFillRemaining(hasScrollBody: false, child: Center(child: child)),
    ],
  );

  Widget _directory(
    BuildContext context,
    LibraryBrowserState browser,
    List<LibraryEntry> entries,
  ) {
    if (browser.loading && browser.page == null) {
      return _status(const CircularProgressIndicator());
    }
    if (browser.error != null && browser.page == null) {
      return _status(Text(browser.error!));
    }
    if (entries.isEmpty) {
      return _status(const Text('这个目录是空的'));
    }
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: entries.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final entry = entries[index];
        if (entry.kind == EntryKind.dir) {
          return BatchSelectableTrack(
            id: entry.path.value,
            child: ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(entry.name),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => onOpenDirectory(entry),
            ),
          );
        }
        return trackRowBuilder(context, entry, null);
      },
    );
  }

  Widget _searchResults(BuildContext context, LibrarySearchState search) {
    if (search.loading && search.hits == null) {
      return _status(const CircularProgressIndicator());
    }
    if (search.error != null) {
      return _status(Text(search.error!));
    }
    final hits = search.hits ?? const [];
    if (hits.isEmpty) {
      return _status(const Text('没有匹配的曲子'));
    }
    final files = List<LibraryPath>.unmodifiable([
      for (final hit in hits)
        if (hit.kind == EntryKind.file) hit.path,
    ]);
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: hits.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final hit = hits[index];
        if (hit.kind == EntryKind.dir) {
          return BatchSelectableTrack(
            id: hit.path.value,
            child: ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(hit.name),
              subtitle: Text(hit.path.value),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => onOpenSearchDirectory(hit.path),
            ),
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
