import 'dart:async';
import 'dart:math';

import 'package:media_kit/media_kit.dart' as mk;

import '../diagnostics/diagnostic_event.dart';
import '../domain/playback_tuning.dart';
import '../domain/queue.dart';
import '../domain/track.dart';
import 'playback_engine.dart';
import 'audio_focus.dart';

final class MediaKitEngine implements PlaybackEngine, PlaybackSourceCache {
  MediaKitEngine({
    this._player,
    PlaybackTuning? tuning,
    AudioFocus? audioFocus,
    this.onDiagnostic,
  }) : _tuning = tuning ?? PlaybackTuning.defaults,
       _focus = audioFocus ?? AudioFocus() {
    _focus.onEvent = _onFocusEvent;
    _focus.start();
    if (_player != null) {
      _attachListeners(_player!);
    }
  }

  final AudioFocus _focus;
  final DiagnosticEvent? onDiagnostic;
  bool _resumeAfterInterruption = false;
  bool _interrupted = false;
  bool _ducked = false;
  bool _wantsPlayback = false;

  void _onFocusEvent(String event) {
    unawaited(
      _serialize(() async {
        switch (event) {
          case 'duck':
            _ducked = true;
            await _applyVolume();
          case 'gain':
            _ducked = false;
            await _applyVolume();
            final resume = _resumeAfterInterruption;
            _resumeAfterInterruption = false;
            if (resume) {
              _interrupted = false;
              await _play();
            }
          case 'transientLoss':
            if (!_interrupted) _resumeAfterInterruption = _wantsPlayback;
            _interrupted = true;
            await _pauseForFocus();
          case 'loss':
          case 'noisy':
            _resumeAfterInterruption = false;
            _interrupted = true;
            await _pauseForFocus();
            await _focus.abandon();
        }
      }).catchError((Object _) {}),
    );
  }

  Future<void> _pauseForFocus() async {
    _wantsPlayback = false;
    await _player?.pause();
    _emit();
  }

  Future<bool> _activate() async {
    if (_interrupted) return false;
    final granted = await _focus.request();
    _wantsPlayback = granted;
    return granted;
  }

  Future<void> _applyVolume() async {
    await _player?.setVolume(_volume * (_ducked ? 0.2 : 1));
  }

  final PlaybackTuning _tuning;
  mk.Player? _player;
  final StreamController<PlaybackSnapshot> _snapshots =
      StreamController<PlaybackSnapshot>.broadcast();
  final Random _random = Random();
  List<Track> _tracks = const [];
  int _index = 0;
  PlaybackMode _mode = PlaybackMode.sequence;
  Duration _position = Duration.zero;
  Duration? _duration;
  bool _playing = false;
  bool _buffering = false;
  Duration? _bufferedUntil;
  double _volume = 70;
  bool _opened = false;
  bool _opening = false;
  bool _handlingEnd = false;
  Future<void> _pendingCommand = Future<void>.value();

  // Queue changes, transport controls and auto-advance must not interleave.
  Future<void> _serialize(Future<void> Function() command) {
    final result = _pendingCommand.then((_) => command());
    _pendingCommand = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<Duration>? _bufferSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<mk.AudioDevice>? _audioDeviceSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<bool>? _completedSub;

  mk.Player get _ensurePlayer {
    final existing = _player;
    if (existing != null) {
      return existing;
    }
    final player = mk.Player(
      configuration: mk.PlayerConfiguration(
        bufferSize: _tuning.bufferSizeBytes,
      ),
    );
    _player = player;
    _attachListeners(player);
    unawaited(_applyVolume());
    return player;
  }

  void _attachListeners(mk.Player player) {
    _playingSub = player.stream.playing.listen((playing) {
      _playing = playing;
      _emit();
    });
    _bufferingSub = player.stream.buffering.listen((buffering) {
      _buffering = buffering;
      _emit();
    });
    _bufferSub = player.stream.buffer.listen((end) {
      _bufferedUntil = end;
      _emit();
    });
    _errorSub = player.stream.error.listen((_) {
      // Native errors may embed URLs, headers or file paths: do not forward text.
      onDiagnostic?.call('player_error', const {});
    });
    _audioDeviceSub = player.stream.audioDevice.listen((_) {
      onDiagnostic?.call('audio_device_changed', const {});
    });
    _positionSub = player.stream.position.listen((position) {
      _position = position;
      _emit();
    });
    _durationSub = player.stream.duration.listen((duration) {
      _duration = duration > Duration.zero ? duration : null;
      _emit();
    });
    _completedSub = player.stream.completed.listen((completed) {
      if (!completed || _interrupted) {
        return;
      }
      unawaited(_onTrackEnded());
    });
  }

  @override
  Stream<PlaybackSnapshot> get snapshots => _snapshots.stream;

  @override
  Future<void> setQueue(List<Track> tracks, int index) {
    final snapshot = List<Track>.unmodifiable(tracks);
    return _serialize(() => _setQueue(snapshot, index));
  }

  Future<void> _setQueue(List<Track> tracks, int index) async {
    final nextIndex = clampIndex(index, tracks.length);
    final current = _track();
    final next = nextIndex < tracks.length ? tracks[nextIndex] : null;
    final sameCurrent =
        _opened &&
        current != null &&
        next != null &&
        current.relativePath.value == next.relativePath.value &&
        current.source == next.source;

    _tracks = List.unmodifiable(tracks);
    _index = nextIndex;
    if (tracks.isEmpty) {
      _resumeAfterInterruption = false;
      _wantsPlayback = false;
      await _focus.abandon();
      _opened = false;
      _position = Duration.zero;
      if (_player != null) {
        await _player!.stop();
      }
      _emit();
      return;
    }
    if (sameCurrent) {
      _emit();
      return;
    }
    _resumeAfterInterruption = false;
    _wantsPlayback = false;
    await _focus.abandon();
    _position = Duration.zero;
    await _openCurrent(play: false);
  }

  @override
  Future<void> cacheTrack(String libraryKey, String filePath) => _serialize(() async {
    // Check the active index inside the command queue, not at download time:
    // the user may have skipped while the cache completion was in flight.
    _tracks = List.unmodifiable([
      for (var i = 0; i < _tracks.length; i++)
        if (i != _index &&
            _tracks[i].relativePath.value == libraryKey &&
            _tracks[i].source is RemoteSource)
          _tracks[i].withSource(LocalSource(filePath))
        else
          _tracks[i],
    ]);
  });

  @override
  Future<void> setPlaybackMode(PlaybackMode mode) async {
    _mode = mode;
  }

  @override
  Future<void> play() => _serialize(() async {
    _interrupted = false;
    _resumeAfterInterruption = false;
    await _play();
  });

  Future<void> _play() async {
    if (_tracks.isEmpty) {
      return;
    }
    if (await _activate()) {
      _emit();
      await _ensurePlayer.play();
    }
  }

  @override
  Future<void> pause() => _serialize(_pause);

  Future<void> _pause() async {
    _resumeAfterInterruption = false;
    _wantsPlayback = false;
    await _player?.pause();
    await _focus.abandon();
    _ducked = false;
    await _applyVolume();
    _emit();
  }

  @override
  Future<void> seek(Duration position) => _serialize(() => _seek(position));

  Future<void> _seek(Duration position) async {
    if (_player == null) {
      return;
    }
    await _player!.seek(position);
  }

  @override
  double get volume => _volume;

  @override
  Future<void> setVolume(double percent) async {
    _volume = percent.clamp(0, 100);
    final player = _player;
    if (player == null) {
      return;
    }
    await _applyVolume();
  }

  @override
  Future<void> skipBy(int delta) => _serialize(() => _skipBy(delta));

  Future<void> _skipBy(int delta) async {
    if (_tracks.isEmpty || delta == 0) {
      return;
    }
    final next = indexAfterTrackEnded(
      delta > 0 ? _mode : PlaybackMode.sequence,
      _index,
      _tracks.length,
      _random.nextInt(_tracks.length),
    );
    if (delta < 0) {
      final previous = _index - 1;
      if (previous < 0) {
        return;
      }
      await _openIndex(previous, play: _playing);
      return;
    }
    if (next == null) {
      return;
    }
    await _openIndex(next, play: true);
  }

  @override
  Future<void> dispose() async {
    await _focus.dispose();
    await _playingSub?.cancel();
    await _bufferingSub?.cancel();
    await _bufferSub?.cancel();
    await _errorSub?.cancel();
    await _audioDeviceSub?.cancel();
    await _positionSub?.cancel();
    await _durationSub?.cancel();
    await _completedSub?.cancel();
    _opened = false;
    final player = _player;
    _player = null;
    if (player == null) {
      if (!_snapshots.isClosed) {
        await _snapshots.close();
      }
      return;
    }
    try {
      await player.stop();
    } on Object {
      // A native player may already be stopped; still attempt its disposal.
    }
    try {
      await player.dispose();
    } on Object {
      // Native shutdown errors must not prevent closing the Dart snapshot stream.
    }
    if (!_snapshots.isClosed) {
      await _snapshots.close();
    }
  }

  Future<void> _onTrackEnded() => _serialize(_advanceAfterEnd);

  Future<void> _advanceAfterEnd() async {
    if (_interrupted ||
        _handlingEnd ||
        !_opened ||
        _tracks.isEmpty ||
        _position < const Duration(milliseconds: 200)) {
      return;
    }
    final next = indexAfterTrackEnded(
      _mode,
      _index,
      _tracks.length,
      _random.nextInt(_tracks.length),
    );
    if (next == null) {
      _wantsPlayback = false;
      _playing = false;
      await _focus.abandon();
      _emit();
      return;
    }
    _handlingEnd = true;
    try {
      if (next == _index) {
        _position = Duration.zero;
        await _ensurePlayer.seek(Duration.zero);
        await _play();
        _emit();
        return;
      }
      await _openIndex(next, play: true);
    } finally {
      _handlingEnd = false;
    }
  }

  Future<void> _openCurrent({required bool play}) async {
    if (_tracks.isEmpty) {
      _opened = false;
      if (_player != null) {
        await _player!.stop();
      }
      _emit();
      return;
    }
    await _openIndex(_index, play: play);
  }

  Future<void> _openIndex(int index, {required bool play}) async {
    _opened = false;
    _opening = true;
    _playing = false;
    _buffering = false;
    _bufferedUntil = null;
    _index = clampIndex(index, _tracks.length);
    _position = Duration.zero;
    _duration = null;
    _emit();
    try {
      if (!play) _wantsPlayback = false;
      final allowed = play && await _activate();
      await _ensurePlayer.open(
        mk.Playlist([_media(_tracks[_index])]),
        play: allowed,
      );
      _opened = true;
    } catch (_) {
      _wantsPlayback = false;
      _resumeAfterInterruption = false;
      await _focus.abandon();
      rethrow;
    } finally {
      // Keep system controls alive throughout open(), including intermediate
      // player events. A failed open must not leave a permanent loading state.
      _opening = false;
      _emit();
    }
  }

  mk.Media _media(Track track) {
    return switch (track.source) {
      RemoteSource(:final uri) => mk.Media(uri.toString()),
      LocalSource(:final filePath) => mk.Media(
        filePath.contains('://') ? filePath : Uri.file(filePath).toString(),
      ),
    };
  }

  void _emit() {
    if (_snapshots.isClosed) {
      return;
    }
    _snapshots.add(
      PlaybackSnapshot(
        phase: _phase(),
        track: _track(),
        position: _position,
        duration: _duration,
        buffering: _buffering,
        bufferedUntil: _bufferedUntil,
      ),
    );
  }

  PlaybackPhase _phase() {
    if (_tracks.isEmpty) {
      return PlaybackPhase.idle;
    }
    if (_opening) {
      return PlaybackPhase.loading;
    }
    if (!_opened) {
      return PlaybackPhase.idle;
    }
    // mpv reports playing=false before completed=true, and open() may return
    // before the next playing=true event. Neither gap is a user pause: keep
    // the foreground service and wake lock across the entire hand-off.
    if (!_playing && (_buffering || _wantsPlayback)) {
      return PlaybackPhase.loading;
    }
    if (_playing) {
      return PlaybackPhase.playing;
    }
    return PlaybackPhase.paused;
  }

  Track? _track() {
    if (_index < 0 || _index >= _tracks.length) {
      return null;
    }
    return _tracks[_index];
  }
}
