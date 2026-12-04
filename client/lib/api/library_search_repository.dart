import '../domain/search.dart';
import 'library_client.dart';

/// Keeps search state independent of the Dio-backed JSON API transport.
class LibrarySearchRepository {
  LibrarySearchRepository({required this.client});

  final LibraryClient client;

  Future<LibrarySearch> search(Uri base, String query) =>
      client.fetchSearch(base, query);
}
