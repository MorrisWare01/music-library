import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/api/library_client.dart';
import 'package:music_client/api/library_search_repository.dart';
import 'package:music_client/domain/library_entry.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/search.dart';
import 'package:music_client/search/library_search_controller.dart';

class _Request {
  _Request(this.base, this.query);

  final Uri base;
  final String query;
  final result = Completer<LibrarySearch>();

  void succeed() => result.complete(
    LibrarySearch(
      query: query,
      hits: [
        LibraryHit(
          name: '$query.mp3',
          path: LibraryPath('$query.mp3'),
          kind: EntryKind.file,
        ),
      ],
    ),
  );
}

class _Repository extends LibrarySearchRepository {
  _Repository() : super(client: LibraryClient()) {
    addTearDown(client.close);
  }
  final requests = <_Request>[];

  @override
  Future<LibrarySearch> search(Uri base, String query) {
    final request = _Request(base, query);
    requests.add(request);
    return request.result.future;
  }
}

void main() {
  final base = Uri.parse('http://localhost:18473');
  late ProviderContainer container;
  late _Repository repository;
  late LibrarySearchController controller;

  setUp(() {
    repository = _Repository();
    container = ProviderContainer(
      overrides: [
        librarySearchRepositoryProvider.overrideWithValue(repository),
      ],
    );
    container.listen(librarySearchProvider, (_, __) {});
    controller = container.read(librarySearchProvider.notifier);
  });

  tearDown(() => container.dispose());

  testWidgets('debounces, trims and searches only the last input', (
    tester,
  ) async {
    controller.search('first', base: base);
    await tester.pump(const Duration(milliseconds: 200));
    controller.search('  second  ', base: base);
    await tester.pump(const Duration(milliseconds: 249));
    expect(repository.requests, isEmpty);
    expect(container.read(librarySearchProvider).loading, isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    expect(repository.requests.single.query, 'second');
    expect(repository.requests.single.base, base);
    repository.requests.single.succeed();
    await tester.pump();
    final state = container.read(librarySearchProvider);
    expect(state.query, 'second');
    expect(state.hits!.single.name, 'second.mp3');
    expect(state.loading, isFalse);
    expect(state.error, isNull);
  });

  testWidgets('clearing during debounce makes no request', (tester) async {
    controller.search('first', base: base);
    controller.search('   ', base: base);
    await tester.pump(librarySearchDebounce);
    expect(repository.requests, isEmpty);
    final state = container.read(librarySearchProvider);
    expect(state.query, isEmpty);
    expect(state.hits, isNull);
    expect(state.loading, isFalse);
    expect(state.error, isNull);
  });

  testWidgets('clearing invalidates an in-flight success', (tester) async {
    controller.search('first', base: base);
    await tester.pump(librarySearchDebounce);
    controller.clear();
    repository.requests.single.succeed();
    await tester.pump();
    expect(container.read(librarySearchProvider).query, isEmpty);
    expect(container.read(librarySearchProvider).hits, isNull);
  });

  testWidgets('late success cannot replace a newer result', (tester) async {
    controller.search('first', base: base);
    await tester.pump(librarySearchDebounce);
    controller.search('second', base: base);
    await tester.pump(librarySearchDebounce);
    repository.requests[1].succeed();
    await tester.pump();
    repository.requests[0].succeed();
    await tester.pump();
    expect(
      container.read(librarySearchProvider).hits!.single.name,
      'second.mp3',
    );
  });

  testWidgets('old errors are ignored even during the new debounce', (
    tester,
  ) async {
    controller.search('first', base: base);
    await tester.pump(librarySearchDebounce);
    controller.search('second', base: base);
    repository.requests.single.result.completeError(
      const LibraryException(500),
    );
    await tester.pump();
    final state = container.read(librarySearchProvider);
    expect(state.query, 'second');
    expect(state.loading, isTrue);
    expect(state.error, isNull);
    controller.clear();
  });

  testWidgets('clearing invalidates an in-flight error', (tester) async {
    controller.search('first', base: base);
    await tester.pump(librarySearchDebounce);
    controller.clear();
    repository.requests.single.result.completeError(Exception('offline'));
    await tester.pump();
    expect(container.read(librarySearchProvider).query, isEmpty);
    expect(container.read(librarySearchProvider).error, isNull);
  });

  testWidgets('maps HTTP errors and permits the next search', (tester) async {
    controller.search('first', base: base);
    await tester.pump(librarySearchDebounce);
    repository.requests.single.result.completeError(
      const LibraryException(500),
    );
    await tester.pump();
    expect(container.read(librarySearchProvider).error, '加载失败');
    expect(container.read(librarySearchProvider).loading, isFalse);
    controller.search('second', base: base);
    await tester.pump(librarySearchDebounce);
    repository.requests.last.succeed();
    await tester.pump();
    expect(container.read(librarySearchProvider).error, isNull);
    expect(
      container.read(librarySearchProvider).hits!.single.name,
      'second.mp3',
    );
  });

  testWidgets('maps network errors', (tester) async {
    controller.search('first', base: base);
    await tester.pump(librarySearchDebounce);
    repository.requests.single.result.completeError(Exception('offline'));
    await tester.pump();
    expect(container.read(librarySearchProvider).error, '无法连接');
    expect(container.read(librarySearchProvider).loading, isFalse);
  });

  testWidgets('missing server produces an error without a request', (
    tester,
  ) async {
    controller.search('first', base: null);
    await tester.pump(librarySearchDebounce);
    expect(repository.requests, isEmpty);
    expect(container.read(librarySearchProvider).error, '无法连接');
  });

  testWidgets('disposing cancels pending debounce', (tester) async {
    controller.search('first', base: base);
    container.invalidate(librarySearchProvider);
    await tester.pump(librarySearchDebounce);
    expect(repository.requests, isEmpty);
  });

  testWidgets('disposing ignores late request completion', (tester) async {
    controller.search('first', base: base);
    await tester.pump(librarySearchDebounce);
    container.invalidate(librarySearchProvider);
    await tester.pump(Duration.zero);
    repository.requests.single.result.completeError(Exception('late failure'));
    await tester.pump(Duration.zero);
    expect(container.read(librarySearchProvider).query, isEmpty);
    expect(container.read(librarySearchProvider).error, isNull);
  });
}
