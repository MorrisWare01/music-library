import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../diagnostics/diagnostic_event.dart';

/// Cancellation closes the active connection, even while waiting for data.
final class AudioFetchHandle {
  final _cancelled = Completer<void>();
  void Function()? _abort;

  bool get cancelRequested => _cancelled.isCompleted;
  set cancelRequested(bool value) {
    if (!value || cancelRequested) return;
    _cancelled.complete();
    _abort?.call();
  }
}

enum _FetchResult { complete, retry, failed }

/// Atomically publishes a complete download. A partial is resumed only with a
/// matching URI and a server validator (ETag or Last-Modified), using If-Range.
/// Callers must serialize writers to the same destination.
Future<bool> fetchAudioToFile({
  required Uri uri,
  required String destinationPath,
  AudioFetchHandle? handle,
  Duration requestTimeout = const Duration(seconds: 15),
  Duration retryDelay = const Duration(milliseconds: 500),
  int maxAttempts = 3,
  Future<bool> Function(int? totalBytes)? admit,
  DiagnosticEvent? onDiagnostic,
}) async {
  final control = handle ?? AudioFetchHandle();
  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    if (control.cancelRequested) return false;
    onDiagnostic?.call('fetch_attempt', {'attempt': attempt + 1});
    final result = await _fetchAttempt(
      uri,
      destinationPath,
      control,
      requestTimeout,
      admit,
      onDiagnostic,
    );
    if (result == _FetchResult.complete) return true;
    if (result == _FetchResult.failed || control.cancelRequested) return false;
    if (attempt + 1 < maxAttempts) {
      onDiagnostic?.call('fetch_retry', {'attempt': attempt + 1});
      await Future.any<void>([
        Future<void>.delayed(retryDelay * (attempt + 1)),
        control._cancelled.future,
      ]);
    }
  }
  return false;
}

Future<_FetchResult> _fetchAttempt(
  Uri uri,
  String destination,
  AudioFetchHandle handle,
  Duration timeout,
  Future<bool> Function(int? totalBytes)? admit,
  DiagnosticEvent? onDiagnostic,
) async {
  final part = File('$destination.part');
  final metadata = File('$destination.part.json');
  final complete = File(destination);
  final client = HttpClient()..connectionTimeout = timeout;
  handle._abort = () => client.close(force: true);
  IOSink? sink;
  final elapsed = Stopwatch()..start();
  var transferred = 0;
  try {
    if (handle.cancelRequested) return _FetchResult.failed;
    if (await complete.exists()) return _FetchResult.complete;
    await Directory(p.dirname(destination)).create(recursive: true);

    var offset = 0;
    String? validator;
    int? originalTotal;
    if (await part.exists() && await metadata.exists()) {
      try {
        final data = jsonDecode(await metadata.readAsString());
        if (data is Map &&
            data['uri'] == uri.toString() &&
            data['validator'] is String &&
            data['total'] is int) {
          validator = data['validator'] as String;
          originalTotal = data['total'] as int;
          offset = await part.length();
        }
      } on FormatException {
        // Invalid metadata must never allow appending to an unrelated file.
      }
    }
    if (validator == null || offset <= 0 || offset >= (originalTotal ?? 0)) {
      offset = 0;
      validator = null;
    }
    if (handle.cancelRequested) return _FetchResult.failed;
    final request = await client.getUrl(uri).timeout(timeout);
    if (offset > 0) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
      request.headers.set(HttpHeaders.ifRangeHeader, validator!);
    }
    final response = await request.close().timeout(timeout);
    onDiagnostic?.call('fetch_headers', {
      'status': response.statusCode,
      'elapsed_ms': elapsed.elapsedMilliseconds,
    });
    if (handle.cancelRequested) return _FetchResult.failed;
    if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
      await _discardPartial(part, metadata);
      return _FetchResult.retry;
    }
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      return response.statusCode == 408 ||
              response.statusCode == 429 ||
              response.statusCode >= 500
          ? _FetchResult.retry
          : _FetchResult.failed;
    }

    int? total;
    if (response.statusCode == HttpStatus.partialContent) {
      final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(
        response.headers.value(HttpHeaders.contentRangeHeader) ?? '',
      );
      if (offset == 0 ||
          range == null ||
          int.parse(range[1]!) != offset ||
          int.parse(range[2]!) != int.parse(range[3]!) - 1 ||
          int.parse(range[3]!) != originalTotal ||
          (response.contentLength >= 0 &&
              response.contentLength != originalTotal! - offset)) {
        await _discardPartial(part, metadata);
        return _FetchResult.retry;
      }
      total = int.parse(range[3]!);
    } else {
      // Range ignored or If-Range detected a changed file: replace, never append.
      offset = 0;
      total = response.contentLength >= 0 ? response.contentLength : null;
    }

    final etag = response.headers.value(HttpHeaders.etagHeader);
    final responseValidator = etag != null && !etag.startsWith('W/')
        ? etag
        : response.headers.value(HttpHeaders.lastModifiedHeader);
    if (offset > 0 &&
        responseValidator != null &&
        responseValidator != validator) {
      await _discardPartial(part, metadata);
      return _FetchResult.retry;
    }
    // Check capacity against the complete size before writing any body bytes.
    // Refusal is policy, not a transient error: do not retry the same response.
    if (admit != null && !await admit(total)) return _FetchResult.failed;
    if (handle.cancelRequested) return _FetchResult.failed;

    final nextValidator = responseValidator ?? (offset > 0 ? validator : null);
    if (offset == 0) {
      // Invalidate old metadata before replacing its bytes. Cancellation between
      // these writes must not pair a new validator with an old partial body.
      await _discardPartial(part, metadata);
      await part.writeAsBytes(const []);
    }
    if (nextValidator != null && total != null) {
      await metadata.writeAsString(
        jsonEncode({
          'uri': uri.toString(),
          'validator': nextValidator,
          'total': total,
        }),
        flush: true,
      );
    } else if (await metadata.exists()) {
      await metadata.delete();
    }
    if (handle.cancelRequested) return _FetchResult.failed;
    final out = part.openWrite(
      mode: offset > 0 ? FileMode.append : FileMode.write,
    );
    sink = out;
    var received = offset;
    await for (final chunk in response.timeout(timeout)) {
      if (handle.cancelRequested) return _FetchResult.failed;
      if (total != null && chunk.length > total - received) {
        // Do not let a transformed/misreported response exceed its reservation.
        return _FetchResult.failed;
      }
      out.add(chunk);
      // Apply disk backpressure rather than accumulating the entire response.
      await out.flush();
      received += chunk.length;
      transferred += chunk.length;
    }
    await out.close();
    sink = null;
    if (handle.cancelRequested) return _FetchResult.failed;
    if (total != null && received != total) return _FetchResult.retry;
    await part.rename(destination);
    if (await metadata.exists()) await metadata.delete();
    return _FetchResult.complete;
  } on Exception {
    return _FetchResult.retry;
  } finally {
    if (sink != null) {
      try {
        await sink.close();
      } on Exception {
        /* Connection was aborted. */
      }
    }
    handle._abort = null;
    client.close(force: true);
    onDiagnostic?.call(handle.cancelRequested ? 'fetch_cancel' : 'fetch_end', {
      'bytes': transferred,
      'elapsed_ms': elapsed.elapsedMilliseconds,
      'bytes_per_second': transferred * 1000 ~/ (elapsed.elapsedMilliseconds + 1),
    });
  }
}

Future<void> _discardPartial(File part, File metadata) async {
  if (await part.exists()) await part.delete();
  if (await metadata.exists()) await metadata.delete();
}
