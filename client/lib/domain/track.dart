import 'library_path.dart';

sealed class TrackSource {
  const TrackSource();
}

final class RemoteSource extends TrackSource {
  final Uri uri;
  const RemoteSource(this.uri);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RemoteSource && uri == other.uri;

  @override
  int get hashCode => uri.hashCode;
}

final class LocalSource extends TrackSource {
  final String filePath;
  const LocalSource(this.filePath);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocalSource && filePath == other.filePath;

  @override
  int get hashCode => filePath.hashCode;
}

final class Track {
  final String name;
  final LibraryPath relativePath;
  final TrackSource source;

  const Track({
    required this.name,
    required this.relativePath,
    required this.source,
  });

  Track withSource(TrackSource source) {
    return Track(name: name, relativePath: relativePath, source: source);
  }
}
