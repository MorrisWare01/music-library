import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/stream_quality.dart';

const streamQualityPrefKey = 'stream_quality';
const closeToTrayPrefKey = 'close_to_tray';
const playbackVolumePrefKey = 'playback_volume';

class AppSettings {
  const AppSettings({
    this.closeToTray = true,
    this.volume = 70,
    this.streamQuality = StreamQuality.aac256,
  });

  final bool closeToTray;
  final double volume;
  final StreamQuality streamQuality;
}

/// Keeps the existing preference keys and serializes writes from rapid changes.
class SettingsRepository {
  SettingsRepository({Future<SharedPreferences> Function()? preferences})
    : _preferences = preferences ?? SharedPreferences.getInstance;

  final Future<SharedPreferences> Function() _preferences;
  Future<void> _pending = Future<void>.value();

  Future<AppSettings> load() async {
    final prefs = await _preferences();
    final volume = prefs.getDouble(playbackVolumePrefKey) ?? 70;
    return AppSettings(
      closeToTray: prefs.getBool(closeToTrayPrefKey) ?? true,
      streamQuality: StreamQuality.parse(prefs.getString(streamQualityPrefKey)),
      volume: volume.isFinite ? volume.clamp(0.0, 100.0) : 70,
    );
  }

  Future<void> _write(Future<bool> Function(SharedPreferences) operation) {
    final result = _pending.then((_) async {
      if (!await operation(await _preferences())) {
        throw StateError('Could not persist settings');
      }
    });
    // A failed write must not block subsequent updates.
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<void> setCloseToTray(bool value) =>
      _write((prefs) => prefs.setBool(closeToTrayPrefKey, value));

  Future<void> setStreamQuality(StreamQuality value) =>
      _write((prefs) => prefs.setString(streamQualityPrefKey, value.wireValue));

  Future<void> setVolume(double value) =>
      _write((prefs) => prefs.setDouble(playbackVolumePrefKey, value));
}

final settingsRepositoryProvider = Provider<SettingsRepository>(
  (ref) => SettingsRepository(),
);

final appSettingsProvider =
    NotifierProvider<AppSettingsController, AppSettings>(
      AppSettingsController.new,
    );

class AppSettingsController extends Notifier<AppSettings> {
  int _revision = 0;

  @override
  AppSettings build() => const AppSettings();

  Future<void> load() async {
    final revision = _revision;
    final loaded = await ref.read(settingsRepositoryProvider).load();
    if (ref.mounted && revision == _revision) {
      state = loaded;
    }
  }

  Future<void> setCloseToTray(bool value) {
    _revision++;
    state = AppSettings(
      closeToTray: value,
      volume: state.volume,
      streamQuality: state.streamQuality,
    );
    return ref.read(settingsRepositoryProvider).setCloseToTray(value);
  }

  Future<void> setStreamQuality(StreamQuality value) {
    _revision++;
    state = AppSettings(
      closeToTray: state.closeToTray,
      volume: state.volume,
      streamQuality: value,
    );
    return ref.read(settingsRepositoryProvider).setStreamQuality(value);
  }

  Future<void> setVolume(double value) {
    if (!value.isFinite) {
      return Future<void>.value();
    }
    _revision++;
    final volume = value.clamp(0.0, 100.0);
    state = AppSettings(
      closeToTray: state.closeToTray,
      volume: volume,
      streamQuality: state.streamQuality,
    );
    return ref.read(settingsRepositoryProvider).setVolume(volume);
  }
}
