import 'library_entry.dart';
import 'library_path.dart';

final class LikesState {
  final List<LibraryPath> paths;

  const LikesState(this.paths);

  static const empty = LikesState([]);

  bool contains(LibraryPath path) {
    for (final item in paths) {
      if (item.value == path.value) {
        return true;
      }
    }
    return false;
  }
}

sealed class LikesCommand {
  const LikesCommand();
}

final class ToggleLike extends LikesCommand {
  final LibraryPath path;
  const ToggleLike(this.path);
}

LikesState reduceLikes(LikesState state, LikesCommand command) {
  switch (command) {
    case ToggleLike(:final path):
      if (!isLibraryTrack(path)) {
        return state;
      }
      if (state.contains(path)) {
        return LikesState(List.unmodifiable([
          for (final item in state.paths)
            if (item.value != path.value) item,
        ]));
      }
      return LikesState(List.unmodifiable([path, ...state.paths]));
  }
}

List<String> encodeLikes(LikesState state) {
  return [for (final path in state.paths) path.value];
}

LikesState decodeLikes(List<String>? raw) {
  if (raw == null) {
    return LikesState.empty;
  }
  final paths = <LibraryPath>[];
  final seen = <String>{};
  for (final item in raw) {
    final path = LibraryPath.tryParse(item);
    if (path == null || !isLibraryTrack(path) || !seen.add(path.value)) {
      continue;
    }
    paths.add(path);
  }
  return LikesState(List.unmodifiable(paths));
}
