import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/settings/app_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    container = ProviderContainer();
  });

  tearDown(() => container.dispose());

  test('loads defaults without changing preference keys', () async {
    await container.read(appSettingsProvider.notifier).load();
    final state = container.read(appSettingsProvider);
    expect(state.closeToTray, isTrue);
    expect(state.volume, 70);
  });

  test('restores existing preferences and clamps volume', () async {
    SharedPreferences.setMockInitialValues({
      closeToTrayPrefKey: false,
      playbackVolumePrefKey: 150.0,
    });
    await container.read(appSettingsProvider.notifier).load();
    expect(container.read(appSettingsProvider).closeToTray, isFalse);
    expect(container.read(appSettingsProvider).volume, 100);
  });

  test('updates state immediately and persists the last rapid change', () async {
    final controller = container.read(appSettingsProvider.notifier);
    final first = controller.setVolume(20);
    expect(container.read(appSettingsProvider).volume, 20);
    final second = controller.setVolume(80);
    final third = controller.setCloseToTray(false);
    await Future.wait([first, second, third]);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getDouble(playbackVolumePrefKey), 80);
    expect(prefs.getBool(closeToTrayPrefKey), isFalse);
    expect(container.read(appSettingsProvider).volume, 80);
  });

  test('ignores non-finite volume', () async {
    await container.read(appSettingsProvider.notifier).setVolume(double.nan);
    expect(container.read(appSettingsProvider).volume, 70);
  });

  test('late load cannot overwrite a newer user change', () async {
    final ready = Completer<SharedPreferences>();
    final delayed = ProviderContainer(overrides: [
      settingsRepositoryProvider.overrideWithValue(
        SettingsRepository(preferences: () => ready.future),
      ),
    ]);
    addTearDown(delayed.dispose);
    final controller = delayed.read(appSettingsProvider.notifier);
    final load = controller.load();
    final save = controller.setVolume(35);
    ready.complete(await SharedPreferences.getInstance());
    await Future.wait([load, save]);
    expect(delayed.read(appSettingsProvider).volume, 35);
  });
}
