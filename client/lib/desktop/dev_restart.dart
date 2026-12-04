import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import 'tray_scope.dart' show DesktopTray, desktopTraySupported, initDesktopWindow;

File _mainRunMarkerFile() {
  return File(
    p.join(
      Directory.systemTemp.path,
      'music_client.main_started.$pid',
    ),
  );
}

/// Whether [main] is running again in the same OS process (Flutter hot restart).
bool get isDebugHotMainRestart => kDebugMode && _mainRunMarkerFile().existsSync();

void markMainStartedForDebug() {
  if (!kDebugMode) {
    return;
  }
  _mainRunMarkerFile().writeAsStringSync('1', flush: true);
}

File _suppressNativeExitMarkerFile() {
  return File(
    p.join(
      Directory.systemTemp.path,
      'music_client.suppress_native_exit.$pid',
    ),
  );
}

/// Survives isolate hot restart within the same process (WM_CLOSE guard).
void markSuppressNativeExitForHotRestart() {
  if (!kDebugMode) {
    return;
  }
  _suppressNativeExitMarkerFile().writeAsStringSync('1', flush: true);
}

bool get suppressNativeExitForHotRestart =>
    kDebugMode && _suppressNativeExitMarkerFile().existsSync();

void clearSuppressNativeExitForHotRestart() {
  if (!kDebugMode) {
    return;
  }
  try {
    _suppressNativeExitMarkerFile().deleteSync();
  } on Object {
    // Marker cleanup is best-effort; it may already have been removed.
  }
}

/// First cold start: create window. Hot restart: window already exists.
Future<void> initDesktopWindowForRun({required bool hotRestart}) async {
  if (!desktopTraySupported) {
    return;
  }
  if (hotRestart) {
    try {
      await windowManager.setPreventClose(DesktopTray.closeToTray);
    } on Object {
      // A surviving native window may still be tearing down during hot restart.
    }
    return;
  }
  await initDesktopWindow();
}