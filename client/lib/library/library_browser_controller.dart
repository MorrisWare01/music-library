import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/library_client.dart';
import '../api/server_failure.dart';
import '../domain/library_entry.dart';
import '../domain/library_path.dart';

class LibraryBrowserRepository {
  LibraryBrowserRepository({required this.client});

  final LibraryClient client;

  Future<LibraryPage> fetch(Uri base, LibraryPath path) =>
      client.fetchEntries(base, path);
}

class LibraryBrowserState {
  const LibraryBrowserState({
    this.base,
    this.path = const LibraryPath(''),
    this.page,
    this.loading = true,
    this.error,
  });

  final Uri? base;
  final LibraryPath path;
  final LibraryPage? page;
  final bool loading;
  final String? error;
}

final libraryBrowserRepositoryProvider = Provider<LibraryBrowserRepository>(
  (ref) => LibraryBrowserRepository(client: ref.watch(libraryClientProvider)),
);
// Startup and playback restoration use this state even when the library page
// is hidden. Keep it for the app's ProviderScope lifetime, not the page lifetime.
final libraryBrowserProvider =
    NotifierProvider<LibraryBrowserController, LibraryBrowserState>(
      LibraryBrowserController.new,
    );

class LibraryBrowserController extends Notifier<LibraryBrowserState> {
  int _generation = 0;

  @override
  LibraryBrowserState build() {
    ref.onDispose(() => _generation++);
    return const LibraryBrowserState();
  }

  /// Reset the directory when startup supplies a server configuration.
  void configure(Uri? base, {String? error}) {
    _generation++;
    state = LibraryBrowserState(
      base: base,
      loading: base != null && error == null,
      error: error ?? (base == null ? '无法连接' : null),
    );
  }

  /// Used when restoring a saved directory before rebuilding the playback queue.
  /// Invalidate both the old request and page immediately; a page from another
  /// directory must never be used to resolve the restored playback source.
  void selectPath(LibraryPath path) {
    _generation++;
    state = LibraryBrowserState(base: state.base, path: path, loading: false);
  }

  void fail(String message) {
    _generation++;
    state = LibraryBrowserState(
      base: state.base,
      path: state.path,
      page: state.page,
      loading: false,
      error: message,
    );
  }

  Future<bool> up() {
    final parent = state.path.parent;
    return parent == null ? Future<bool>.value(false) : load(path: parent);
  }

  /// Returns true only when this request actually publishes a new page.
  Future<bool> load({LibraryPath? path}) async {
    final generation = ++_generation;
    final target = path ?? state.path;
    final base = state.base;
    final repository = ref.read(libraryBrowserRepositoryProvider);
    state = LibraryBrowserState(
      base: base,
      path: target,
      page: target.value == state.path.value ? state.page : null,
      loading: base != null,
      error: base == null ? (state.error ?? '无法连接') : state.error,
    );
    if (base == null) return false;
    bool current() => ref.mounted && generation == _generation;
    try {
      final page = await repository
          .fetch(base, target)
          .timeout(const Duration(seconds: 30));
      if (!current()) return false;
      if (page.path.value != target.value) {
        throw const FormatException('Unexpected library directory');
      }
      state = LibraryBrowserState(
        base: base,
        path: target,
        page: LibraryPage(
          path: page.path,
          entries: List.unmodifiable(page.entries),
        ),
        loading: false,
      );
      return true;
    } catch (error) {
      if (!current()) return false;
      fail(
        error is LibraryException && error.status == 404
            ? '目录不存在，请返回上一级或重试'
            : serverFailureMessage(error),
      );
    }
    return false;
  }
}
