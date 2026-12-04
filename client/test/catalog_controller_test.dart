import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/api/library_client.dart';
import 'package:music_client/catalog/catalog_controller.dart';
import 'package:music_client/domain/identity.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/likes.dart';
import 'package:music_client/domain/local_playlist.dart';
import 'package:music_client/domain/playlists.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Repository extends CatalogRepository {
  _Repository() : super(client: LibraryClient()) {
    addTearDown(client.close);
  }
  final fetched = <CatalogAccess>[];
  final saved = <CatalogAccess>[];
  final snapshots = <CatalogState>[];
  final stored = <AccountSession?>[];
  final revoked = <CatalogAccess>[];
  Completer<CatalogState>? fetchGate;
  Completer<void>? saveGate;
  bool failFetch = false;
  bool failStore = false;
  bool failRevoke = false;
  bool failSave = false;
  LocalCatalog local = LocalCatalog.empty;

  @override
  Future<CatalogState> fetch(Uri base, CatalogAccess access) async {
    fetched.add(access);
    if (failFetch) throw Exception('offline');
    return fetchGate == null
        ? const CatalogState(
            LikesState([LibraryPath('new.mp3')]),
            PlaylistsState.empty,
          )
        : fetchGate!.future;
  }

  @override
  Future<LocalCatalog> loadLocal(AccountSession? account) async => local;

  @override
  Future<void> storeSession(AccountSession? session) async {
    if (failStore) throw Exception('storage');
    stored.add(session);
  }

  @override
  Future<void> revoke(Uri base, CatalogAccess access) async {
    revoked.add(access);
    if (failRevoke) throw Exception('offline');
  }

  @override
  Future<void> save(
    Uri base,
    CatalogAccess access,
    CatalogState catalog,
  ) async {
    saved.add(access);
    snapshots.add(catalog);
    if (failSave) throw Exception('offline');
    await saveGate?.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final base = Uri.parse('https://example.com');
  const account = AccountSession(token: 'token', id: 'ada', username: 'Ada');
  const guest = AccountCatalogState(
    access: CatalogAccess(deviceId: 'device'),
    likes: LikesState([LibraryPath('old.mp3')]),
    remoteReady: true,
  );
  late ProviderContainer container;
  late AccountCatalogController controller;
  late _Repository repository;

  setUp(() {
    repository = _Repository();
    container = ProviderContainer(
      overrides: [catalogRepositoryProvider.overrideWithValue(repository)],
    );
    controller = container.read(accountCatalogProvider.notifier);
    controller.initialize(guest);
  });
  tearDown(() => container.dispose());

  test('switches identity and catalog together after loading', () async {
    final result = controller.switchAccount(base, account);
    expect(container.read(accountCatalogProvider).switching, isTrue);
    expect(container.read(accountCatalogProvider).likes.paths, isEmpty);
    expect(await result, AccountSwitchResult.success);
    final state = container.read(accountCatalogProvider);
    expect(state.access!.account, same(account));
    expect(state.access!.deviceId, 'device');
    expect(state.likes.paths.single.value, 'new.mp3');
    expect(state.remoteReady, isTrue);
    expect(state.switching, isFalse);
    expect(repository.stored.single, same(account));
  });

  test('failed fetch restores the entire previous snapshot', () async {
    repository.failFetch = true;
    expect(
      await controller.switchAccount(base, account),
      AccountSwitchResult.failed,
    );
    expect(container.read(accountCatalogProvider), same(guest));
    expect(repository.stored, isEmpty);
  });

  test('failed session storage rolls back visible identity and data', () async {
    repository.failStore = true;
    expect(
      await controller.switchAccount(base, account),
      AccountSwitchResult.failed,
    );
    expect(container.read(accountCatalogProvider), same(guest));
  });

  test('ignores concurrent switches and edits while switching', () async {
    repository.fetchGate = Completer<CatalogState>();
    final first = controller.switchAccount(base, account);
    controller.update(likes: LikesState.empty);
    controller.initialize(guest);
    expect(container.read(accountCatalogProvider).switching, isTrue);
    expect(
      await controller.switchAccount(base, account),
      AccountSwitchResult.ignored,
    );
    repository.fetchGate!.complete(
      const CatalogState(LikesState.empty, PlaylistsState.empty),
    );
    expect(await first, AccountSwitchResult.success);
    expect(repository.fetched, hasLength(1));
  });

  test('logout restores guest data even if token revocation fails', () async {
    await controller.switchAccount(base, account);
    repository.failRevoke = true;
    expect(
      await controller.switchAccount(base, null),
      AccountSwitchResult.success,
    );
    final state = container.read(accountCatalogProvider);
    expect(state.access!.isGuest, isTrue);
    expect(state.remoteReady, isTrue);
    expect(repository.stored.last, isNull);
    expect(repository.revoked.single.account, same(account));
  });

  test('failed guest fetch leaves the account and token intact', () async {
    await controller.switchAccount(base, account);
    final before = container.read(accountCatalogProvider);
    repository.failFetch = true;
    expect(
      await controller.switchAccount(base, null),
      AccountSwitchResult.failed,
    );
    expect(container.read(accountCatalogProvider), same(before));
    expect(repository.stored.last, same(account));
    expect(repository.revoked, isEmpty);
  });

  test(
    'queued saves capture data and identity before account switching',
    () async {
      repository.saveGate = Completer<void>();
      final first = controller.persist(base);
      controller.update(likes: const LikesState([LibraryPath('second.mp3')]));
      final second = controller.persist(base);
      final switching = controller.switchAccount(base, account);
      await Future<void>.delayed(Duration.zero);
      expect(repository.fetched, isEmpty);
      repository.saveGate!.complete();
      expect(await first, isTrue);
      expect(await second, isTrue);
      expect(await switching, AccountSwitchResult.success);
      expect(repository.saved.every((access) => access.isGuest), isTrue);
      expect(repository.snapshots[0].likes.paths.single.value, 'old.mp3');
      expect(repository.snapshots[1].likes.paths.single.value, 'second.mp3');
    },
  );

  test('failed save does not block later saves', () async {
    repository.failSave = true;
    expect(await controller.persist(base), isFalse);
    repository.failSave = false;
    expect(await controller.persist(base), isTrue);
    expect(repository.saved, hasLength(2));
  });

  test('disposed controller ignores late fetch completion', () async {
    repository.fetchGate = Completer<CatalogState>();
    final result = controller.switchAccount(base, account);
    await Future<void>.delayed(Duration.zero);
    container.dispose();
    repository.fetchGate!.complete(
      const CatalogState(LikesState.empty, PlaylistsState.empty),
    );
    expect(await result, AccountSwitchResult.ignored);
    expect(repository.stored, isEmpty);
  });

  test(
    'repository preserves session preference keys and clears on logout',
    () async {
      SharedPreferences.setMockInitialValues({});
      final client = LibraryClient();
      addTearDown(client.close);
      final storage = CatalogRepository(client: client);
      await storage.storeSession(account);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(sessionTokenKey), 'token');
      expect(prefs.getString(sessionAccountIdKey), 'ada');
      expect(prefs.getString(sessionUsernameKey), 'Ada');
      await storage.storeSession(null);
      expect(prefs.getString(sessionTokenKey), isNull);
      expect(prefs.getString(sessionAccountIdKey), isNull);
      expect(prefs.getString(sessionUsernameKey), isNull);
    },
  );

  test(
    'repository loads local playlists in the correct identity scope',
    () async {
      String encode(String id) => jsonEncode(
        encodeLocalCatalog(
          LocalCatalog(
            tracks: const [],
            playlists: [LocalPlaylist(id: id, name: id, trackIds: const [])],
          ),
        ),
      );
      SharedPreferences.setMockInitialValues({
        'local_playlists': encode('guest'),
        'local_playlists:ada': encode('account'),
      });
      final client = LibraryClient();
      addTearDown(client.close);
      final storage = CatalogRepository(client: client);
      expect((await storage.loadLocal(null)).playlists.single.id, 'guest');
      expect((await storage.loadLocal(account)).playlists.single.id, 'account');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('local_playlists:ada', 'invalid JSON');
      expect((await storage.loadLocal(account)).playlists, isEmpty);
    },
  );
}
