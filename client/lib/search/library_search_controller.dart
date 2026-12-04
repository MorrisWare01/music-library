import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/library_client.dart';
import '../api/library_search_repository.dart';
import '../domain/search.dart';

const librarySearchDebounce = Duration(milliseconds: 250);

class LibrarySearchState {
  const LibrarySearchState({
    this.query = '',
    this.hits,
    this.loading = false,
    this.error,
  });

  final String query;
  final List<LibraryHit>? hits;
  final bool loading;
  final String? error;
}

final librarySearchRepositoryProvider = Provider<LibrarySearchRepository>(
  (ref) => LibrarySearchRepository(client: ref.watch(libraryClientProvider)),
);

// Match the app-owned text controller: switching sections must not discard the
// query/results while leaving the input text intact.
final librarySearchProvider =
    NotifierProvider<LibrarySearchController, LibrarySearchState>(
      LibrarySearchController.new,
    );

class LibrarySearchController extends Notifier<LibrarySearchState> {
  Timer? _debounce;
  int _generation = 0;
  late LibrarySearchRepository _repository;

  @override
  LibrarySearchState build() {
    _repository = ref.watch(librarySearchRepositoryProvider);
    // Also invalidate work if an overridden repository causes a rebuild.
    _generation++;
    _debounce?.cancel();
    ref.onDispose(() {
      _generation++;
      _debounce?.cancel();
    });
    return const LibrarySearchState();
  }

  void search(String raw, {required Uri? base}) {
    // Invalidate immediately, not when the next debounce timer fires. This also
    // prevents an old error from replacing a newer query or a cleared search.
    final generation = ++_generation;
    _debounce?.cancel();
    final query = raw.trim();
    if (query.isEmpty) {
      state = const LibrarySearchState();
      return;
    }
    state = LibrarySearchState(query: query, hits: state.hits, loading: true);
    _debounce = Timer(librarySearchDebounce, () {
      unawaited(_run(base, query, generation));
    });
  }

  /// Re-run the active query immediately, bypassing the typing debounce.
  Future<void> refresh({required Uri? base}) async {
    _debounce?.cancel();
    final generation = ++_generation;
    final query = state.query;
    if (query.isEmpty) return;
    state = LibrarySearchState(query: query, hits: state.hits, loading: true);
    await _run(base, query, generation);
  }

  void clear() => search('', base: null);

  bool _isCurrent(int generation) => ref.mounted && generation == _generation;

  Future<void> _run(Uri? base, String query, int generation) async {
    if (!_isCurrent(generation)) return;
    if (base == null) {
      state = LibrarySearchState(query: query, error: '无法连接');
      return;
    }
    try {
      final result = await _repository.search(base, query);
      if (!_isCurrent(generation)) return;
      state = LibrarySearchState(
        query: query,
        hits: List<LibraryHit>.unmodifiable(result.hits),
      );
    } on LibraryException {
      if (!_isCurrent(generation)) return;
      state = LibrarySearchState(query: query, error: '加载失败');
    } catch (_) {
      if (!_isCurrent(generation)) return;
      state = LibrarySearchState(query: query, error: '无法连接');
    }
  }
}
