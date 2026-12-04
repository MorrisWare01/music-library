import '../engine/playback_engine.dart';
import 'now_playing.dart';

enum SessionPermission { granted, denied, unavailable }

abstract class PlaybackSession {
  Future<SessionPermission> start(void Function(SessionCommand command) onCommand);
  Future<void> sync(PlaybackSnapshot snapshot);
  Future<void> dispose();
}
