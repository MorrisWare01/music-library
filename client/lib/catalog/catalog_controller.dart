import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/library_client.dart';
import '../api/server_failure.dart';
import '../device/hardware_id.dart';
import '../domain/identity.dart';
import '../domain/likes.dart';
import '../domain/local_playlist.dart';
import '../domain/playlists.dart';

class CatalogRepository {
  CatalogRepository({required this.client});

  final LibraryClient client;

  Future<CatalogAccess> loadAccess() async {
    final prefs = await SharedPreferences.getInstance();
    final deviceId = await loadDeviceId(
      stored: prefs.getString(deviceIdKey),
      readHardware: readPlatformHardwareId,
      persist: (id) => prefs.setString(deviceIdKey, id),
    );
    return CatalogAccess(
      deviceId: deviceId,
      account: accountFromStored(
        token: prefs.getString(sessionTokenKey),
        id: prefs.getString(sessionAccountIdKey),
        username: prefs.getString(sessionUsernameKey),
      ),
    );
  }

  Future<CatalogState> loadLegacy() async {
    final prefs = await SharedPreferences.getInstance();
    Object? playlists;
    try {
      final raw = prefs.getString('playlists');
      playlists = raw == null ? null : jsonDecode(raw);
    } catch (_) {}
    return CatalogState(
      decodeLikes(prefs.getStringList('liked_paths')),
      decodePlaylists(playlists),
    );
  }

  Future<void> clearLegacy() async {
    final prefs = await SharedPreferences.getInstance();
    // Legacy data belongs to the guest. Never delete it for an active account.
    if (accountFromStored(
          token: prefs.getString(sessionTokenKey),
          id: prefs.getString(sessionAccountIdKey),
          username: prefs.getString(sessionUsernameKey),
        ) !=
        null) {
      return;
    }
    if (!await prefs.remove('liked_paths') ||
        !await prefs.remove('playlists')) {
      throw StateError('Could not clear migrated catalog');
    }
  }

  Future<CatalogState> fetch(Uri base, CatalogAccess access) =>
      client.fetchCatalog(base, access);

  Future<void> save(Uri base, CatalogAccess access, CatalogState catalog) =>
      client.saveCatalog(base, access, catalog.likes, catalog.playlists);

  Future<void> revoke(Uri base, CatalogAccess access) =>
      client.closeSession(base, access);

  Future<LocalCatalog> loadLocal(AccountSession? account) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(
      scopedPreferenceKey('local_playlists', account),
    );
    Object? decoded;
    try {
      decoded = raw == null ? null : jsonDecode(raw);
    } catch (_) {
      // Preserve the existing fallback for invalid local data.
    }
    return decodeLocalCatalog(decoded);
  }

  Future<void> saveLocal(AccountSession? account, LocalCatalog catalog) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(
      scopedPreferenceKey('local_playlists', account),
      jsonEncode(encodeLocalCatalog(catalog)),
    );
    if (!saved) throw StateError('Could not persist local playlists');
  }

  Future<void> storeSession(AccountSession? session) async {
    final prefs = await SharedPreferences.getInstance();
    final values = {
      sessionTokenKey: session?.token,
      sessionAccountIdKey: session?.id,
      sessionUsernameKey: session?.username,
    };
    // Restore the old session if any individual write fails.
    final previous = {for (final key in values.keys) key: prefs.getString(key)};
    Future<void> write(Map<String, String?> data) async {
      for (final entry in data.entries) {
        final ok = entry.value == null
            ? await prefs.remove(entry.key)
            : await prefs.setString(entry.key, entry.value!);
        if (!ok) throw StateError('Could not persist account session');
      }
    }

    try {
      await write(values);
    } catch (_) {
      await write(previous);
      rethrow;
    }
  }
}

class AccountCatalogState {
  const AccountCatalogState({
    this.access,
    this.likes = LikesState.empty,
    this.playlists = PlaylistsState.empty,
    this.local = LocalCatalog.empty,
    this.remoteReady = false,
    this.switching = false,
    this.error,
  });

  final CatalogAccess? access;
  final LikesState likes;
  final PlaylistsState playlists;
  final LocalCatalog local;
  final bool remoteReady;
  final bool switching;
  final String? error;
}

enum AccountSwitchResult { success, failed, ignored }

class CatalogStartupResult {
  const CatalogStartupResult({
    this.applied = false,
    this.sessionExpired = false,
    this.failed = false,
  });

  final bool applied;
  final bool sessionExpired;
  final bool failed;
}

final catalogRepositoryProvider = Provider<CatalogRepository>(
  (ref) => CatalogRepository(client: ref.watch(libraryClientProvider)),
);
final accountCatalogProvider =
    NotifierProvider<AccountCatalogController, AccountCatalogState>(
      AccountCatalogController.new,
    );

class AccountCatalogController extends Notifier<AccountCatalogState> {
  Future<void> _pending = Future<void>.value();
  Future<void> _localPending = Future<void>.value();
  bool _localSaveFailed = false;

  /// Publish immediately, but serialize durable writes using the identity and
  /// data captured at invocation. Failed writes never poison the next save.
  Future<bool> commitLocal(LocalCatalog catalog) {
    final access = state.access;
    if (access == null || state.switching) return Future<bool>.value(false);
    final repository = ref.read(catalogRepositoryProvider);
    update(local: catalog);
    final result = _localPending.then((_) async {
      try {
        await repository.saveLocal(access.account, catalog);
        _localSaveFailed = false;
        return true;
      } catch (_) {
        _localSaveFailed = true;
        return false;
      }
    });
    _localPending = result.then<void>((_) {});
    return result;
  }

  /// Invalidate startup/account responses, then drain writes captured with the
  /// old identity before clearing persisted credentials for a server switch.
  Future<void> disconnect() async {
    ++_revision;
    _refreshing = null;
    state = AccountCatalogState(
      access: state.access,
      local: state.local,
      switching: true,
    );
    await Future.wait<void>([_pending, _localPending, _sessionWrites]);
    if (ref.mounted) state = const AccountCatalogState();
  }

  int _revision = 0;
  Future<void> _sessionWrites = Future<void>.value();

  Future<void> _storeSession(
    CatalogRepository repository,
    AccountSession? session, {
    bool Function()? current,
  }) {
    final result = _sessionWrites.then((_) async {
      if (!ref.mounted || (current != null && !current())) return;
      await repository.storeSession(session);
    });
    _sessionWrites = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  /// Restore identity, reconcile the guest's legacy catalog, and publish one
  /// coherent snapshot. Newer edits/switches invalidate this startup operation.
  Future<CatalogStartupResult> loadInitial(Uri? base) async {
    if (state.switching) return const CatalogStartupResult();
    final revision = ++_revision;
    final repository = ref.read(catalogRepositoryProvider);
    bool current() => ref.mounted && revision == _revision;
    var access = await repository.loadAccess();
    if (!current()) return const CatalogStartupResult();
    final legacy = await repository.loadLegacy();
    if (!current()) return const CatalogStartupResult();
    var catalog = const CatalogState(LikesState.empty, PlaylistsState.empty);
    var ready = false;
    var failed = false;
    var expired = false;
    String? failure;
    if (base != null) {
      while (true) {
        try {
          catalog = await repository.fetch(base, access);
          if (!current()) return const CatalogStartupResult();
          final remoteEmpty =
              catalog.likes.paths.isEmpty && catalog.playlists.items.isEmpty;
          final hasLegacy =
              legacy.likes.paths.isNotEmpty ||
              legacy.playlists.items.isNotEmpty;
          if (access.isGuest && remoteEmpty && hasLegacy) {
            await repository.save(base, access, legacy);
            if (!current()) return const CatalogStartupResult();
            catalog = legacy;
          }
          if (access.isGuest) {
            await repository.clearLegacy();
            if (!current()) return const CatalogStartupResult();
          }
          ready = true;
          break;
        } catch (error) {
          if (!current()) return const CatalogStartupResult();
          if (error is LibraryException &&
              error.status == 401 &&
              !access.isGuest) {
            await _storeSession(repository, null, current: current);
            if (!current()) return const CatalogStartupResult();
            access = CatalogAccess(deviceId: access.deviceId);
            expired = true;
            continue;
          }
          catalog = access.isGuest
              ? legacy
              : const CatalogState(LikesState.empty, PlaylistsState.empty);
          failed = true;
          failure = serverFailureMessage(error);
          break;
        }
      }
    }
    final local = await repository.loadLocal(access.account);
    if (!current()) return const CatalogStartupResult();
    state = AccountCatalogState(
      access: access,
      likes: catalog.likes,
      playlists: catalog.playlists,
      local: local,
      remoteReady: ready,
      error: failure,
    );
    return CatalogStartupResult(
      applied: true,
      sessionExpired: expired,
      failed: failed,
    );
  }

  @override
  AccountCatalogState build() => const AccountCatalogState();

  void initialize(AccountCatalogState loaded) {
    if (!state.switching) {
      _revision++;
      state = loaded;
    }
  }

  void update({
    LikesState? likes,
    PlaylistsState? playlists,
    LocalCatalog? local,
  }) {
    if (state.switching) return;
    _revision++;
    state = AccountCatalogState(
      access: state.access,
      likes: likes ?? state.likes,
      playlists: playlists ?? state.playlists,
      local: local ?? state.local,
      remoteReady: state.remoteReady,
      error: state.error,
    );
  }

  Future<bool>? _refreshing;

  /// Drain captured writes before reading; failed reads preserve the snapshot.
  /// A switch or edit invalidates the response rather than replacing newer data.
  Future<bool> refresh(Uri base) {
    final existing = _refreshing;
    if (existing != null) return existing;
    late final Future<bool> operation;
    operation = _refresh(base).whenComplete(() {
      if (identical(_refreshing, operation)) _refreshing = null;
    });
    return _refreshing = operation;
  }

  Future<bool> _refresh(Uri base) async {
    final snapshot = state;
    final access = snapshot.access;
    if (access == null || snapshot.switching) return false;
    final revision = ++_revision;
    bool current() => ref.mounted && revision == _revision;
    final repository = ref.read(catalogRepositoryProvider);
    try {
      await Future.wait<void>([_pending, _localPending]);
      if (!current()) return false;
      // A failed local write must never be overwritten by a disk reread.
      if (_localSaveFailed) {
        await repository.saveLocal(access.account, snapshot.local);
        if (!current()) return false;
        _localSaveFailed = false;
      }
      final local = await repository.loadLocal(access.account);
      if (!current()) return false;
      state = AccountCatalogState(
        access: access,
        likes: snapshot.likes,
        playlists: snapshot.playlists,
        local: local,
        remoteReady: snapshot.remoteReady,
        error: snapshot.error,
      );
      var remote = await repository
          .fetch(base, access)
          .timeout(const Duration(seconds: 30));
      if (!current()) return false;
      if (!snapshot.remoteReady && access.isGuest) {
        final legacy = await repository.loadLegacy();
        if (!current()) return false;
        if (remote.likes.paths.isEmpty &&
            remote.playlists.items.isEmpty &&
            (legacy.likes.paths.isNotEmpty ||
                legacy.playlists.items.isNotEmpty)) {
          await repository.save(base, access, legacy);
          if (!current()) return false;
          remote = legacy;
        }
        await repository.clearLegacy();
        if (!current()) return false;
      }
      state = AccountCatalogState(
        access: access,
        likes: remote.likes,
        playlists: remote.playlists,
        local: local,
        remoteReady: true,
      );
      return true;
    } catch (error) {
      if (!current()) return false;
      state = AccountCatalogState(
        access: access,
        likes: state.likes,
        playlists: state.playlists,
        local: state.local,
        remoteReady: state.remoteReady,
        error: serverFailureMessage(error),
      );
      return false;
    }
  }

  /// Capture identity and data before queueing, never when the write starts.
  Future<bool> persist(Uri? base) {
    final snapshot = state;
    final access = snapshot.access;
    if (base == null ||
        access == null ||
        !snapshot.remoteReady ||
        snapshot.switching) {
      return Future<bool>.value(true);
    }
    final repository = ref.read(catalogRepositoryProvider);
    final result = _pending.then((_) async {
      try {
        await repository.save(
          base,
          access,
          CatalogState(snapshot.likes, snapshot.playlists),
        );
        return true;
      } catch (_) {
        return false;
      }
    });
    _pending = result.then<void>((_) {});
    return result;
  }

  Future<AccountSwitchResult> switchAccount(
    Uri base,
    AccountSession? session,
  ) async {
    final previous = state;
    final current = previous.access;
    if (current == null ||
        previous.switching ||
        (session == null && current.isGuest)) {
      return AccountSwitchResult.ignored;
    }
    _revision++;
    final repository = ref.read(catalogRepositoryProvider);
    final next = CatalogAccess(deviceId: current.deviceId, account: session);
    state = AccountCatalogState(access: current, switching: true);
    try {
      // Finish writes under the old identity before revoking its session.
      await Future.wait<void>([_pending, _localPending]);
      if (!ref.mounted) return AccountSwitchResult.ignored;
      if (_localSaveFailed) {
        // Do not silently abandon unsaved local edits when leaving an identity.
        // Retry the latest snapshot; failure restores the original account.
        await repository.saveLocal(current.account, previous.local);
        _localSaveFailed = false;
      }
      final remote = await repository.fetch(base, next);
      if (!ref.mounted) return AccountSwitchResult.ignored;
      final local = await repository.loadLocal(session);
      if (!ref.mounted) return AccountSwitchResult.ignored;
      await _storeSession(repository, session);
      if (!ref.mounted) return AccountSwitchResult.ignored;
      state = AccountCatalogState(
        access: next,
        likes: remote.likes,
        playlists: remote.playlists,
        local: local,
        remoteReady: true,
      );
    } catch (_) {
      if (!ref.mounted) return AccountSwitchResult.ignored;
      state = previous;
      return AccountSwitchResult.failed;
    }
    // Local switching is committed before best-effort token revocation.
    if (session == null) {
      try {
        await repository.revoke(base, current);
      } catch (_) {}
    }
    return AccountSwitchResult.success;
  }
}
