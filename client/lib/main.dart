import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'desktop/dev_restart.dart';
import 'desktop/tray_scope.dart';
import 'engine/media_kit_debug.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final hotRestart = isDebugHotMainRestart;
  if (hotRestart) {
    markSuppressNativeExitForHotRestart();
    await releaseStaleMediaKitPlayersForHotRestart();
  }
  DesktopTray.skipTraySetupOnHotRestart = hotRestart;
  if (desktopTraySupported) {
    await ensureDesktopTrayBridgeRegistered();
  }
  await initDesktopWindowForRun(hotRestart: hotRestart);
  if (desktopTraySupported) {
    final prefs = await SharedPreferences.getInstance();
    DesktopTray.setCloseToTray(prefs.getBool(closeToTrayPrefKey) ?? true);
  }
  markMainStartedForDebug();
  MediaKit.ensureInitialized();
  runApp(const MusicApp());
}
