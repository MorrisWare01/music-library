import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/identity.dart';
import '../domain/library_entry.dart';
import '../domain/library_path.dart';
import '../domain/stream_quality.dart';
import '../domain/library_order.dart';
import '../domain/likes.dart';
import '../domain/playlists.dart';
import '../domain/search.dart';

final class LibraryException implements Exception {
  final int? status;
  const LibraryException(this.status);
}

final class CatalogState {
  final LikesState likes;
  final PlaylistsState playlists;
  const CatalogState(this.likes, this.playlists);
}

Uri parseBaseUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw const FormatException('base url');
  }
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
  );
}

Uri listUri(Uri base, LibraryPath path) {
  return base.replace(
    pathSegments: const ['v1', 'entries'],
    queryParameters: {'path': path.value},
  );
}

Uri audioUri(
  Uri base,
  LibraryPath path, {
  StreamQuality quality = StreamQuality.original,
}) {
  return base.replace(
    pathSegments: ['v1', 'audio', ...path.segments],
    queryParameters: quality == StreamQuality.original
        ? const <String, String>{}
        : {'quality': quality.wireValue},
  );
}

Uri searchUri(Uri base, String query) {
  return base.replace(
    pathSegments: const ['v1', 'search'],
    queryParameters: {'q': query},
  );
}

Uri stateUri(Uri base) {
  return base.replace(pathSegments: const ['v1', 'state']);
}

CatalogState parseCatalog(Object? decoded) {
  if (decoded is! Map) {
    throw const FormatException('state');
  }
  final likesRaw = decoded['likes'];
  final playlistsRaw = decoded['playlists'];
  if (likesRaw is! List || playlistsRaw is! List) {
    throw const FormatException('state');
  }
  final likes = <String>[];
  for (final item in likesRaw) {
    if (item is! String) {
      throw const FormatException('state');
    }
    likes.add(item);
  }
  return CatalogState(decodeLikes(likes), decodePlaylists(playlistsRaw));
}

/// One connection pool per application scope. Repositories borrow this client;
/// only the owning provider closes it, including when its scope is disposed.
final libraryClientProvider = Provider<LibraryClient>((ref) {
  final client = LibraryClient();
  ref.onDispose(client.close);
  return client;
});

class LibraryClient {
  LibraryClient({Dio? dio}) : _dio = dio ?? Dio() {
    _dio.options
      ..connectTimeout = const Duration(seconds: 20)
      ..sendTimeout = const Duration(seconds: 20)
      ..receiveTimeout = const Duration(seconds: 20);
  }

  final Dio _dio;

  void close() => _dio.close(force: true);

  Future<String> _request(
    Uri uri, {
    String method = 'GET',
    int status = 200,
    CatalogAccess? access,
    Object? data,
  }) async {
    // Credentials are request-scoped: concurrent guest/account requests must
    // never inherit another identity through mutable default headers.
    final token = access?.account?.token;
    final response = await _dio.requestUri<String>(
      uri,
      data: data,
      options: Options(
        method: method,
        headers: {
          if (access != null) 'X-Device-Id': access.deviceId,
          if (token != null && token.isNotEmpty)
            'Authorization': 'Bearer $token',
        },
        contentType: data == null ? null : Headers.jsonContentType,
        responseType: ResponseType.plain,
        // Check status before parsing so even an HTML 401/500 preserves the
        // existing LibraryException contract. No automatic retries.
        validateStatus: (_) => true,
        followRedirects: false,
      ),
    );
    if (response.statusCode != status) {
      throw LibraryException(response.statusCode);
    }
    return response.data ?? '';
  }

  Future<LibraryPage> fetchEntries(Uri base, LibraryPath path) async =>
      LibraryPage.parse(jsonDecode(await _request(listUri(base, path))));

  Future<LibrarySearch> fetchSearch(Uri base, String query) async =>
      LibrarySearch.parse(jsonDecode(await _request(searchUri(base, query))));

  Future<LibraryOrder> fetchLibraryOrder(
    Uri base,
    CatalogAccess access,
    LibraryPath path,
  ) async => LibraryOrder.parse(
    jsonDecode(
      await _request(
        base.replace(
          pathSegments: const ['v1', 'library-order'],
          queryParameters: {'path': path.value},
        ),
        access: access,
      ),
    ),
  );

  Future<void> saveLibraryOrder(
    Uri base,
    CatalogAccess access,
    LibraryPath path,
    LibraryOrder order,
  ) async {
    await _request(
      base.replace(
        pathSegments: const ['v1', 'library-order'],
        queryParameters: {'path': path.value},
      ),
      method: 'PUT',
      access: access,
      data: order.toJson(),
    );
  }

  Future<CatalogState> fetchCatalog(Uri base, CatalogAccess access) async =>
      parseCatalog(jsonDecode(await _request(stateUri(base), access: access)));

  Future<void> saveCatalog(
    Uri base,
    CatalogAccess access,
    LikesState likes,
    PlaylistsState playlists,
  ) async {
    await _request(
      stateUri(base),
      method: 'PUT',
      access: access,
      data: {
        'likes': encodeLikes(likes),
        'playlists': encodePlaylists(playlists),
      },
    );
  }

  Future<AccountSession> openSession(
    Uri base,
    String username,
    String password,
  ) => _postSession(base, 'session', username, password, 200);

  Future<AccountSession> registerAccount(
    Uri base,
    String username,
    String password,
  ) => _postSession(base, 'accounts', username, password, 201);

  Future<AccountSession> _postSession(
    Uri base,
    String endpoint,
    String username,
    String password,
    int status,
  ) async => parseAccountSession(
    jsonDecode(
      await _request(
        base.replace(pathSegments: ['v1', endpoint]),
        method: 'POST',
        status: status,
        data: {'username': username, 'password': password},
      ),
    ),
  );

  Future<void> closeSession(Uri base, CatalogAccess access) async {
    await _request(
      base.replace(pathSegments: const ['v1', 'session']),
      method: 'DELETE',
      status: 204,
      access: access,
    );
  }
}
