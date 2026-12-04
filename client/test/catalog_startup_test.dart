import 'dart:async';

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

const _empty = CatalogState(LikesState.empty, PlaylistsState.empty);
const _legacy = CatalogState(
  LikesState([LibraryPath('legacy.mp3')]),
  PlaylistsState.empty,
);
const _remote = CatalogState(
  LikesState([LibraryPath('remote.mp3')]),
  PlaylistsState.empty,
);
const _account = AccountSession(token: 'token', id: 'ada', username: 'Ada');

class _Repository extends CatalogRepository {
  _Repository() : super(client: LibraryClient()) {
    addTearDown(client.close);
  }
  CatalogAccess access = const CatalogAccess(deviceId: 'device');
  CatalogState legacy = _legacy;
  CatalogState remote = _remote;
  Object? error;
  bool expireAccount = false;
  bool failSave = false;
  int cleared = 0;
  final saved = <CatalogState>[];
  final fetched = <CatalogAccess>[];
  final sessions = <AccountSession?>[];
  final localScopes = <AccountSession?>[];
  Completer<CatalogState>? gate;

  @override
  Future<CatalogAccess> loadAccess() async => access;
  @override
  Future<CatalogState> loadLegacy() async => legacy;
  @override
  Future<void> clearLegacy() async {
    cleared++;
  }

  @override
  Future<CatalogState> fetch(Uri base, CatalogAccess access) async {
    fetched.add(access);
    if (expireAccount && !access.isGuest) throw const LibraryException(401);
    if (error != null) throw error!;
    return gate == null ? remote : gate!.future;
  }

  @override
  Future<void> save(
    Uri base,
    CatalogAccess access,
    CatalogState catalog,
  ) async {
    if (failSave) throw Exception('offline');
    saved.add(catalog);
  }

  @override
  Future<void> storeSession(AccountSession? session) async {
    sessions.add(session);
  }

  @override
  Future<LocalCatalog> loadLocal(AccountSession? account) async {
    localScopes.add(account);
    return LocalCatalog(
      tracks: const [],
      playlists: [
        LocalPlaylist(
          id: account?.id ?? 'guest',
          name: 'Local',
          trackIds: const [],
        ),
      ],
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final base = Uri.parse('https://example.com');
  late _Repository repository;
  late ProviderContainer container;
  late AccountCatalogController controller;

  setUp(() {
    repository = _Repository();
    container = ProviderContainer(
      overrides: [catalogRepositoryProvider.overrideWithValue(repository)],
    );
    controller = container.read(accountCatalogProvider.notifier);
  });
  tearDown(() => container.dispose());

  test('disconnect invalidates an old server startup response', () async {
    repository.gate = Completer<CatalogState>();
    final startup = controller.loadInitial(base);
    while (repository.fetched.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    await controller.disconnect();
    repository.gate!.complete(_remote);
    expect((await startup).applied, isFalse);
    expect(container.read(accountCatalogProvider).access, isNull);
    expect(container.read(accountCatalogProvider).likes.paths, isEmpty);
  });

  test('guest migrates legacy data only when remote is empty', () async {
    repository.remote = _empty;
    final result = await controller.loadInitial(base);
    expect(result.applied, isTrue);
    expect(result.failed, isFalse);
    expect(repository.saved.single, same(_legacy));
    expect(repository.cleared, 1);
    final state = container.read(accountCatalogProvider);
    expect(state.likes.paths.single.value, 'legacy.mp3');
    expect(state.remoteReady, isTrue);
    expect(state.local.playlists.single.id, 'guest');
  });

  test('existing remote catalog wins without uploading legacy data', () async {
    await controller.loadInitial(base);
    expect(repository.saved, isEmpty);
    expect(repository.cleared, 1);
    expect(
      container.read(accountCatalogProvider).likes.paths.single.value,
      'remote.mp3',
    );
  });

  test(
    'failed migration preserves legacy data and disables remote writes',
    () async {
      repository.remote = _empty;
      repository.failSave = true;
      final result = await controller.loadInitial(base);
      expect(result.failed, isTrue);
      expect(repository.cleared, 0);
      final state = container.read(accountCatalogProvider);
      expect(state.likes.paths.single.value, 'legacy.mp3');
      expect(state.remoteReady, isFalse);
    },
  );

  test('offline guest falls back to legacy without deleting it', () async {
    repository.error = Exception('offline');
    final result = await controller.loadInitial(base);
    expect(result.failed, isTrue);
    expect(repository.cleared, 0);
    expect(
      container.read(accountCatalogProvider).likes.paths.single.value,
      'legacy.mp3',
    );
  });

  test('signed-in account never imports or clears guest legacy data', () async {
    repository.access = const CatalogAccess(
      deviceId: 'device',
      account: _account,
    );
    repository.remote = _empty;
    await controller.loadInitial(base);
    expect(repository.saved, isEmpty);
    expect(repository.cleared, 0);
    final state = container.read(accountCatalogProvider);
    expect(state.likes.paths, isEmpty);
    expect(state.local.playlists.single.id, 'ada');
  });

  test('offline account does not expose guest legacy data', () async {
    repository.access = const CatalogAccess(
      deviceId: 'device',
      account: _account,
    );
    repository.error = Exception('offline');
    final result = await controller.loadInitial(base);
    expect(result.failed, isTrue);
    final state = container.read(accountCatalogProvider);
    expect(state.access!.account, same(_account));
    expect(state.likes.paths, isEmpty);
    expect(state.remoteReady, isFalse);
    expect(repository.sessions, isEmpty);
  });

  test(
    'expired account clears session and reloads guest catalog and local scope',
    () async {
      repository.access = const CatalogAccess(
        deviceId: 'device',
        account: _account,
      );
      repository.expireAccount = true;
      repository.remote = _empty;
      final result = await controller.loadInitial(base);
      expect(result.sessionExpired, isTrue);
      expect(result.failed, isFalse);
      expect(repository.sessions, [null]);
      expect(repository.fetched.map((a) => a.isGuest), [false, true]);
      final state = container.read(accountCatalogProvider);
      expect(state.access!.isGuest, isTrue);
      expect(state.access!.deviceId, 'device');
      expect(state.likes.paths.single.value, 'legacy.mp3');
      expect(state.local.playlists.single.id, 'guest');
    },
  );

  test('guest 401 fails without retrying forever', () async {
    repository.error = const LibraryException(401);
    final result = await controller.loadInitial(base);
    expect(result.failed, isTrue);
    expect(result.sessionExpired, isFalse);
    expect(repository.fetched, hasLength(1));
  });

  test(
    'missing server still restores identity and scoped local playlists',
    () async {
      repository.access = const CatalogAccess(
        deviceId: 'device',
        account: _account,
      );
      final result = await controller.loadInitial(null);
      expect(result.applied, isTrue);
      expect(repository.fetched, isEmpty);
      expect(repository.cleared, 0);
      final state = container.read(accountCatalogProvider);
      expect(state.access!.account, same(_account));
      expect(state.remoteReady, isFalse);
      expect(state.local.playlists.single.id, 'ada');
    },
  );

  test('late startup cannot overwrite a newer initialized snapshot', () async {
    repository.gate = Completer<CatalogState>();
    final pending = controller.loadInitial(base);
    await Future<void>.delayed(Duration.zero);
    const newer = AccountCatalogState(
      access: CatalogAccess(deviceId: 'device', account: _account),
      remoteReady: true,
    );
    controller.initialize(newer);
    repository.gate!.complete(_remote);
    expect((await pending).applied, isFalse);
    expect(container.read(accountCatalogProvider), same(newer));
    expect(repository.cleared, 0);
    expect(repository.localScopes, isEmpty);
  });

  test('late startup 401 cannot clear a newly switched account', () async {
    controller.initialize(
      const AccountCatalogState(
        access: CatalogAccess(deviceId: 'device'),
        remoteReady: true,
      ),
    );
    final gate = Completer<CatalogState>();
    repository.gate = gate;
    final pending = controller.loadInitial(base);
    await Future<void>.delayed(Duration.zero);
    repository.gate = null;
    expect(
      await controller.switchAccount(base, _account),
      AccountSwitchResult.success,
    );
    gate.completeError(const LibraryException(401));
    expect((await pending).applied, isFalse);
    expect(
      container.read(accountCatalogProvider).access!.account,
      same(_account),
    );
    expect(repository.sessions, [_account]);
  });

  test('disposed startup ignores late success', () async {
    repository.gate = Completer<CatalogState>();
    final pending = controller.loadInitial(base);
    await Future<void>.delayed(Duration.zero);
    container.dispose();
    repository.gate!.complete(_empty);
    expect((await pending).applied, isFalse);
    expect(repository.saved, isEmpty);
    expect(repository.cleared, 0);
  });

  test('repository restores stored identity without hardware access', () async {
    SharedPreferences.setMockInitialValues({
      deviceIdKey: 'device-12345678',
      sessionTokenKey: 'stored-token',
      sessionAccountIdKey: 'ada',
      sessionUsernameKey: 'Ada',
      'liked_paths': ['legacy.mp3'],
      'playlists': 'invalid JSON',
    });
    final client = LibraryClient();
    addTearDown(client.close);
    final storage = CatalogRepository(client: client);
    final access = await storage.loadAccess();
    expect(access.deviceId, 'device-12345678');
    expect(access.account!.token, 'stored-token');
    final legacy = await storage.loadLegacy();
    expect(legacy.likes.paths.single.value, 'legacy.mp3');
    expect(legacy.playlists.items, isEmpty);
    await storage.clearLegacy();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('liked_paths'), isTrue);
    await storage.storeSession(null);
    await storage.clearLegacy();
    expect(prefs.containsKey('liked_paths'), isFalse);
    expect(prefs.containsKey('playlists'), isFalse);
  });
}
