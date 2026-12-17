import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/domain/library_entry.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/search.dart';
import 'package:music_client/library/library_browser_controller.dart';
import 'package:music_client/search/library_search_controller.dart';
import 'package:music_client/api/library_search_repository.dart';
import 'package:music_client/api/library_client.dart';
import 'package:music_client/widgets/library_page.dart';
import 'package:music_client/widgets/batch_track_selection.dart';

class _BrowserRepository extends LibraryBrowserRepository {
  _BrowserRepository() : super(client: LibraryClient()) {
    addTearDown(client.close);
  }
  List<LibraryEntry> entries = const [];
  final directories = <String, List<LibraryEntry>>{};
  bool fail = false;
  @override
  Future<LibraryPage> fetch(Uri base, LibraryPath path) async {
    if (fail) throw StateError('offline');
    return LibraryPage(path: path, entries: directories[path.value] ?? entries);
  }
}

class _SearchRepository extends LibrarySearchRepository {
  _SearchRepository() : super(client: LibraryClient()) {
    addTearDown(client.close);
  }
  List<LibraryHit> hits = const [];
  @override
  Future<LibrarySearch> search(Uri base, String query) async =>
      LibrarySearch(query: query, hits: hits);
}

class _BuildProbe extends StatelessWidget {
  const _BuildProbe({required this.onBuild, required this.child});
  final VoidCallback onBuild;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    onBuild();
    return child;
  }
}

void main() {
  final base = Uri.parse('https://example.com');
  late ProviderContainer container;
  late TextEditingController input;
  late _BrowserRepository browser;
  late _SearchRepository search;
  late LibraryPageView page;
  late List<LibraryEntry> opened;
  late List<LibraryPath> searchedDirectories;
  late List<LibraryPath>? playedFiles;
  late String? played;
  late int upCount;
  late int parentBuilds;
  late int siblingBuilds;
  late List<List<String>> downloaded;
  late List<List<String>> added;

  setUp(() {
    input = TextEditingController();
    browser = _BrowserRepository();
    search = _SearchRepository();
    opened = [];
    searchedDirectories = [];
    playedFiles = null;
    played = null;
    upCount = 0;
    parentBuilds = 0;
    siblingBuilds = 0;
    downloaded = [];
    added = [];
    container = ProviderContainer(
      overrides: [
        libraryBrowserRepositoryProvider.overrideWithValue(browser),
        librarySearchRepositoryProvider.overrideWithValue(search),
      ],
    );
    container.read(libraryBrowserProvider.notifier).configure(base);
    page = LibraryPageView(
      searchController: input,
      onSearchChanged: (raw) => container
          .read(librarySearchProvider.notifier)
          .search(raw, base: base),
      onOpenDirectory: opened.add,
      onOpenSearchDirectory: searchedDirectories.add,
      onUp: () => upCount++,
      onBatchDownload: (ids) async => downloaded.add(ids),
      onBatchAddToPlaylist: (ids) async => added.add(ids),
      trackRowBuilder: (_, entry, files) => BatchSelectableTrack(
        id: entry.path.value,
        child: ListTile(
          title: Text(entry.name),
          onTap: () {
            played = entry.path.value;
            playedFiles = files;
          },
        ),
      ),
    );
  });

  tearDown(() {
    container.dispose();
    input.dispose();
  });

  Future<void> mount(WidgetTester tester, {bool visible = true}) =>
      tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: _BuildProbe(
                onBuild: () => parentBuilds++,
                child: Column(
                  children: [
                    _BuildProbe(
                      onBuild: () => siblingBuilds++,
                      child: const Text('播放器区域'),
                    ),
                    Expanded(child: visible ? page : const SizedBox.shrink()),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

  for (final searching in [false, true]) {
    testWidgets('mixed batch selection resolves folders (search: $searching)', (
      tester,
    ) async {
      const folder = LibraryEntry(
        name: 'album',
        path: LibraryPath('album'),
        kind: EntryKind.dir,
      );
      const song = LibraryEntry(
        name: 'a.mp3',
        path: LibraryPath('album/a.mp3'),
        kind: EntryKind.file,
      );
      const nested = LibraryEntry(
        name: 'disc',
        path: LibraryPath('album/disc'),
        kind: EntryKind.dir,
      );
      const nestedSong = LibraryEntry(
        name: 'b.mp3',
        path: LibraryPath('album/disc/b.mp3'),
        kind: EntryKind.file,
      );
      browser.entries = [folder, song];
      browser.directories['album'] = [song, nested];
      browser.directories['album/disc'] = [nestedSong];
      search.hits = [
        for (final entry in [folder, song])
          LibraryHit(name: entry.name, path: entry.path, kind: entry.kind),
      ];
      await container.read(libraryBrowserProvider.notifier).load();
      await mount(tester);
      if (searching) {
        await tester.enterText(find.byType(TextField), 'album');
        await tester.pump(librarySearchDebounce);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('批量'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('batch-track-album')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('batch-track-album/a.mp3')));
      await tester.pump();
      expect(find.text('全选 | 已选中 2 项'), findsOneWidget);
      expect(opened, isEmpty);
      expect(searchedDirectories, isEmpty);
      expect(played, isNull);
      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();
      expect(downloaded.single, ['album/a.mp3', 'album/disc/b.mp3']);
      await tester.tap(find.text('添加歌单'));
      await tester.pumpAndSettle();
      expect(added.single, downloaded.single);
      browser.fail = true;
      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();
      expect(downloaded, hasLength(1));
      expect(find.text('部分操作未完成，请重试'), findsOneWidget);
      expect(find.text('全选 | 已选中 2 项'), findsOneWidget);
    });
  }

  testWidgets('empty folders can be selected and do not invoke actions', (
    tester,
  ) async {
    browser.entries = const [
      LibraryEntry(
        name: 'empty',
        path: LibraryPath('empty'),
        kind: EntryKind.dir,
      ),
    ];
    browser.directories['empty'] = [];
    await container.read(libraryBrowserProvider.notifier).load();
    await mount(tester);
    await tester.tap(find.text('批量'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('batch-select-all')));
    await tester.pump();
    expect(find.text('全选 | 已选中 1 项'), findsOneWidget);
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    expect(downloaded, isEmpty);
    expect(find.text('所选项目中没有歌曲'), findsOneWidget);
  });

  testWidgets('refresh reloads the current directory without navigating', (
    tester,
  ) async {
    await container
        .read(libraryBrowserProvider.notifier)
        .load(path: const LibraryPath('album'));
    await mount(tester);
    browser.entries = const [
      LibraryEntry(
        name: 'new.mp3',
        path: LibraryPath('album/new.mp3'),
        kind: EntryKind.file,
      ),
    ];
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('new.mp3'), findsOneWidget);
    expect(container.read(libraryBrowserProvider).path.value, 'album');
    expect(parentBuilds, 1);
    expect(siblingBuilds, 1);
  });

  testWidgets('pull-to-refresh works from empty and error states', (
    tester,
  ) async {
    await container.read(libraryBrowserProvider.notifier).load();
    await mount(tester);
    for (final failed in [false, true]) {
      if (failed) {
        container.read(libraryBrowserProvider.notifier).fail('无法连接');
        await tester.pump();
      }
      browser.entries = const [
        LibraryEntry(
          name: 'new.mp3',
          path: LibraryPath('new.mp3'),
          kind: EntryKind.file,
        ),
      ];
      await tester.drag(
        find
            .byWidgetPredicate(
              (widget) => widget is CustomScrollView || widget is ListView,
            )
            .last,
        const Offset(0, 350),
      );
      await tester.pumpAndSettle();
      expect(find.text('new.mp3'), findsOneWidget);
      expect(container.read(libraryBrowserProvider).error, isNull);
    }
  });

  testWidgets('refresh updates search results and preserves the query', (
    tester,
  ) async {
    await mount(tester);
    await tester.enterText(find.byType(TextField), 'new');
    await tester.pump(librarySearchDebounce);
    await tester.pumpAndSettle();
    search.hits = const [
      LibraryHit(
        name: 'new.mp3',
        path: LibraryPath('new.mp3'),
        kind: EntryKind.file,
      ),
    ];
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('new.mp3'), findsOneWidget);
    expect(input.text, 'new');
    expect(container.read(librarySearchProvider).query, 'new');
  });

  testWidgets('renders loading, errors and empty directories locally', (
    tester,
  ) async {
    await mount(tester);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('根目录'), findsOneWidget);
    container.read(libraryBrowserProvider.notifier).fail('目录不存在');
    await tester.pump();
    expect(find.text('目录不存在'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await container.read(libraryBrowserProvider.notifier).load();
    await tester.pump();
    expect(find.text('这个目录是空的'), findsOneWidget);
    expect(parentBuilds, 1);
    expect(siblingBuilds, 1);
  });

  testWidgets('directory rows, tracks and up button call their callbacks', (
    tester,
  ) async {
    browser.entries = const [
      LibraryEntry(
        name: 'disc',
        path: LibraryPath('album/disc'),
        kind: EntryKind.dir,
      ),
      LibraryEntry(
        name: 'song.mp3',
        path: LibraryPath('album/song.mp3'),
        kind: EntryKind.file,
      ),
    ];
    await container
        .read(libraryBrowserProvider.notifier)
        .load(path: const LibraryPath('album'));
    await mount(tester);
    expect(find.text('album'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('批量')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.byType(TextField)).dy),
    );
    expect(
      tester.getCenter(find.text('album')).dy,
      closeTo(tester.getCenter(find.text('批量')).dy, 1),
    );
    expect(
      tester.getTopLeft(find.text('album')).dx,
      lessThan(tester.getTopLeft(find.text('批量')).dx),
    );
    await tester.tap(find.text('disc'));
    expect(opened.single.path.value, 'album/disc');
    await tester.tap(find.text('song.mp3'));
    expect(played, 'album/song.mp3');
    expect(playedFiles, isNull);
    await tester.tap(find.byTooltip('上级'));
    expect(upCount, 1);
  });

  testWidgets('search results pass only matching files to playback', (
    tester,
  ) async {
    search.hits = const [
      LibraryHit(
        name: 'album',
        path: LibraryPath('album'),
        kind: EntryKind.dir,
      ),
      LibraryHit(
        name: 'a.mp3',
        path: LibraryPath('album/a.mp3'),
        kind: EntryKind.file,
      ),
      LibraryHit(
        name: 'b.mp3',
        path: LibraryPath('other/b.mp3'),
        kind: EntryKind.file,
      ),
    ];
    await mount(tester);
    await tester.enterText(find.byType(TextField), 'song');
    await tester.pump();
    expect(find.text('根目录'), findsNothing);
    await tester.pump(librarySearchDebounce);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('批量')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.byType(TextField)).dy),
    );
    expect(find.text('搜索结果 · 2 首'), findsOneWidget);
    expect(
      tester.getCenter(find.text('搜索结果 · 2 首')).dy,
      closeTo(tester.getCenter(find.text('批量')).dy, 1),
    );
    await tester.tap(find.text('b.mp3'));
    expect(played, 'other/b.mp3');
    expect(playedFiles!.map((path) => path.value), [
      'album/a.mp3',
      'other/b.mp3',
    ]);
    await tester.tap(find.widgetWithIcon(ListTile, Icons.folder_outlined));
    expect(searchedDirectories.single.value, 'album');
    expect(parentBuilds, 1);
    expect(siblingBuilds, 1);
  });

  testWidgets('clearing search restores the existing directory view', (
    tester,
  ) async {
    await container
        .read(libraryBrowserProvider.notifier)
        .load(path: const LibraryPath('album'));
    await mount(tester);
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pump(librarySearchDebounce);
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的曲子'), findsOneWidget);
    await tester.tap(find.byTooltip('清除'));
    await tester.pumpAndSettle();
    expect(input.text, isEmpty);
    expect(container.read(librarySearchProvider).query, isEmpty);
    expect(find.text('album'), findsOneWidget);
    expect(find.text('这个目录是空的'), findsOneWidget);
    expect(find.byTooltip('清除'), findsNothing);
    expect(parentBuilds, 1);
    expect(siblingBuilds, 1);
  });

  testWidgets('search and directory survive a hidden page without listeners', (
    tester,
  ) async {
    await container
        .read(libraryBrowserProvider.notifier)
        .load(path: const LibraryPath('album'));
    search.hits = const [
      LibraryHit(
        name: 'a.mp3',
        path: LibraryPath('album/a.mp3'),
        kind: EntryKind.file,
      ),
    ];
    await mount(tester);
    await tester.enterText(find.byType(TextField), 'a');
    await tester.pump(librarySearchDebounce);
    await tester.pumpAndSettle();
    await mount(tester, visible: false);
    await tester.pumpAndSettle();
    expect(container.read(libraryBrowserProvider).path.value, 'album');
    expect(container.read(librarySearchProvider).query, 'a');
    await mount(tester);
    await tester.pumpAndSettle();
    expect(input.text, 'a');
    expect(find.text('a.mp3'), findsOneWidget);
  });
}
