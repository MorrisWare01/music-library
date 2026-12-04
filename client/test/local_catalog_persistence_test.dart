import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/api/library_client.dart';
import 'package:music_client/catalog/catalog_controller.dart';
import 'package:music_client/domain/identity.dart';
import 'package:music_client/domain/likes.dart';
import 'package:music_client/domain/local_playlist.dart';
import 'package:music_client/domain/playlists.dart';
import 'package:shared_preferences/shared_preferences.dart';

LocalCatalog catalog(String id) => LocalCatalog(
  tracks: const [],
  playlists: [LocalPlaylist(id: id, name: id, trackIds: const [])],
);

class _Repository extends CatalogRepository {
  _Repository(LibraryClient client) : super(client: client);
  final writes = <(AccountSession?, LocalCatalog)>[];
  Completer<void>? gate;
  bool fail = false;
  int fetches = 0;

  @override
  Future<void> saveLocal(AccountSession? account, LocalCatalog catalog) async {
    writes.add((account, catalog));
    await gate?.future;
    if (fail) throw StateError('disk unavailable');
  }

  @override
  Future<CatalogState> fetch(Uri base, CatalogAccess access) async {
    fetches++;
    return const CatalogState(LikesState.empty, PlaylistsState.empty);
  }

  @override
  Future<LocalCatalog> loadLocal(AccountSession? account) async =>
      catalog(account?.id ?? 'guest');
  @override
  Future<void> storeSession(AccountSession? session) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const account = AccountSession(token: 'token', id: 'ada', username: 'Ada');
  final base = Uri.parse('https://example.com');
  late LibraryClient client;
  late _Repository repository;
  late ProviderContainer container;
  late AccountCatalogController controller;

  setUp(() {
    client = LibraryClient();
    repository = _Repository(client);
    container = ProviderContainer(
      overrides: [catalogRepositoryProvider.overrideWithValue(repository)],
    );
    controller = container.read(accountCatalogProvider.notifier);
    controller.initialize(
      const AccountCatalogState(access: CatalogAccess(deviceId: 'device')),
    );
  });
  tearDown(() {
    container.dispose();
    client.close();
  });

  test(
    'rapid writes are serialized and publish the newest state immediately',
    () async {
      repository.gate = Completer<void>();
      final first = controller.commitLocal(catalog('one'));
      final second = controller.commitLocal(catalog('two'));
      expect(
        container.read(accountCatalogProvider).local.playlists.single.id,
        'two',
      );
      await Future<void>.delayed(Duration.zero);
      expect(repository.writes, hasLength(1));
      repository.gate!.complete();
      expect(await first, isTrue);
      expect(await second, isTrue);
      expect(repository.writes.map((w) => w.$2.playlists.single.id), [
        'one',
        'two',
      ]);
    },
  );

  test(
    'switch waits for guest saves and next save uses the account scope',
    () async {
      repository.gate = Completer<void>();
      final save = controller.commitLocal(catalog('guest-edit'));
      final switching = controller.switchAccount(base, account);
      await Future<void>.delayed(Duration.zero);
      expect(repository.fetches, 0);
      expect(await controller.commitLocal(catalog('blocked')), isFalse);
      repository.gate!.complete();
      expect(await save, isTrue);
      expect(await switching, AccountSwitchResult.success);
      await controller.commitLocal(catalog('account-edit'));
      expect(repository.writes[0].$1, isNull);
      expect(repository.writes[1].$1, same(account));
    },
  );

  test('a failed write does not block the next save', () async {
    repository.fail = true;
    expect(await controller.commitLocal(catalog('one')), isFalse);
    repository.fail = false;
    expect(await controller.commitLocal(catalog('two')), isTrue);
    expect(repository.writes, hasLength(2));
  });

  test('switch cannot abandon unsaved edits if retry also fails', () async {
    repository.fail = true;
    expect(await controller.commitLocal(catalog('unsaved')), isFalse);
    expect(
      await controller.switchAccount(base, account),
      AccountSwitchResult.failed,
    );
    expect(repository.fetches, 0);
    final state = container.read(accountCatalogProvider);
    expect(state.access!.isGuest, isTrue);
    expect(state.local.playlists.single.id, 'unsaved');
    expect(state.switching, isFalse);
    repository.fail = false;
    expect(
      await controller.switchAccount(base, account),
      AccountSwitchResult.success,
    );
    expect(repository.writes.last.$2.playlists.single.id, 'unsaved');
    expect(repository.writes.last.$1, isNull);
  });

  test(
    'repository keeps guest and account catalogs under separate existing keys',
    () async {
      SharedPreferences.setMockInitialValues({});
      final storage = CatalogRepository(client: client);
      await storage.saveLocal(null, catalog('guest'));
      await storage.saveLocal(account, catalog('account'));
      expect((await storage.loadLocal(null)).playlists.single.id, 'guest');
      expect((await storage.loadLocal(account)).playlists.single.id, 'account');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('local_playlists'), isTrue);
      expect(prefs.containsKey('local_playlists:ada'), isTrue);
    },
  );
}
