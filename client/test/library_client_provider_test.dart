import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/api/library_client.dart';
import 'package:music_client/catalog/catalog_controller.dart';
import 'package:music_client/domain/identity.dart';
import 'package:music_client/domain/library_entry.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/likes.dart';
import 'package:music_client/domain/playlists.dart';
import 'package:music_client/domain/search.dart';
import 'package:music_client/library/library_browser_controller.dart';
import 'package:music_client/search/library_search_controller.dart';
import 'package:music_client/widgets/account_dialog.dart';

class _Client extends LibraryClient {
  final calls = <String>[];
  bool closed = false;

  @override
  void close() {
    closed = true;
    super.close();
  }

  @override
  Future<LibraryPage> fetchEntries(Uri base, LibraryPath path) async {
    calls.add('entries:${path.value}');
    return LibraryPage(path: path, entries: const []);
  }

  @override
  Future<LibrarySearch> fetchSearch(Uri base, String query) async {
    calls.add('search:$query');
    return LibrarySearch(query: query, hits: const []);
  }

  @override
  Future<CatalogState> fetchCatalog(Uri base, CatalogAccess access) async {
    calls.add('catalog:${access.deviceId}');
    return const CatalogState(LikesState.empty, PlaylistsState.empty);
  }

  @override
  Future<AccountSession> openSession(
    Uri base,
    String username,
    String password,
  ) async {
    calls.add('login:$username');
    return AccountSession(token: 'token', id: username, username: username);
  }
}

void main() {
  final base = Uri.parse('https://example.com');

  test(
    'default client is shared within a scope and closed on disposal',
    () async {
      final container = ProviderContainer();
      final client = container.read(libraryClientProvider);
      expect(container.read(libraryClientProvider), same(client));
      expect(container.read(catalogRepositoryProvider).client, same(client));
      expect(
        container.read(libraryBrowserRepositoryProvider).client,
        same(client),
      );
      expect(
        container.read(librarySearchRepositoryProvider).client,
        same(client),
      );
      container.dispose();
      // Dio refuses new requests synchronously through its closed-client guard;
      // no request reaches the network.
      await expectLater(
        client.fetchSearch(base, 'song'),
        throwsA(isA<DioException>()),
      );
    },
  );

  test('separate application scopes own separate connection pools', () {
    final first = ProviderContainer();
    final second = ProviderContainer();
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    expect(
      first.read(libraryClientProvider),
      isNot(same(second.read(libraryClientProvider))),
    );
  });

  test('one client override is used by all repositories without closing borrowed resources', () async {
    final client = _Client();
    final container = ProviderContainer(
      overrides: [libraryClientProvider.overrideWithValue(client)],
    );
    addTearDown(client.close);
    await container
        .read(libraryBrowserRepositoryProvider)
        .fetch(base, const LibraryPath('album'));
    await container.read(librarySearchRepositoryProvider).search(base, 'song');
    await container
        .read(catalogRepositoryProvider)
        .fetch(base, const CatalogAccess(deviceId: 'device'));
    expect(client.calls, ['entries:album', 'search:song', 'catalog:device']);
    container.dispose();
    // An overrideWithValue resource is owned by its caller, not repositories.
    expect(client.closed, isFalse);
  });

  testWidgets('account dialog defaults to the scope-owned client', (
    tester,
  ) async {
    final client = _Client();
    addTearDown(client.close);
    AccountSession? result;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [libraryClientProvider.overrideWithValue(client)],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                child: const Text('打开'),
                onPressed: () async {
                  result = await showDialog<AccountSession>(
                    context: context,
                    builder: (_) => AccountDialog(base: base),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Ada');
    await tester.enterText(find.byType(TextField).last, 'password1');
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(client.calls, ['login:Ada']);
    expect(result!.username, 'Ada');
  });
}
