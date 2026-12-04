import 'dart:async';
import 'dart:io' show Platform, exit;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../domain/queue.dart';
import 'dev_restart.dart';
import 'tray_menu.dart';

export '../settings/app_settings.dart'
    show closeToTrayPrefKey, playbackVolumePrefKey;

part 'tray_bridge.dart';

const _mainSize = Size(1280, 720);

bool get desktopTraySupported =>
    !kIsWeb &&
    (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

final class DesktopTrayBindings {
  const DesktopTrayBindings({
    this.isPlaying,
    this.trackTitle,
    this.hasTrack,
    this.playbackMode,
    this.liked,
    this.likeVisible,
    this.volume,
    this.accountActionLabel,
    this.canAuth,
    this.onToggle,
    this.onPrevious,
    this.onNext,
    this.onCycleMode,
    this.onToggleLike,
    this.onOpenSettings,
    this.onOpenMain,
    this.onAccount,
    this.onVolumeChanged,
  });

  final bool Function()? isPlaying;
  final String Function()? trackTitle;
  final bool Function()? hasTrack;
  final PlaybackMode Function()? playbackMode;
  final bool Function()? liked;
  final bool Function()? likeVisible;
  final double Function()? volume;
  final String Function()? accountActionLabel;
  final bool Function()? canAuth;
  final Future<void> Function()? onToggle;
  final Future<void> Function()? onPrevious;
  final Future<void> Function()? onNext;
  final VoidCallback? onCycleMode;
  final VoidCallback? onToggleLike;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenMain;
  final VoidCallback? onAccount;
  final ValueChanged<double>? onVolumeChanged;
}

abstract final class DesktopTray {
  static DesktopTrayBindings? _bindings;
  static bool closeToTray = true;
  static bool skipTraySetupOnHotRestart = false;
  static Future<void> Function()? refreshNativeMenu;

  static _TrayPresentation? _lastPresentation;

  static void bind(DesktopTrayBindings bindings) {
    _bindings = bindings;
    _lastPresentation = null;
    unawaited(_refresh());
  }

  static void unbind({bool refreshTray = true}) {
    _bindings = null;
    _lastPresentation = null;
    if (refreshTray) {
      unawaited(_refresh());
    }
  }

  static void setCloseToTray(bool value) {
    closeToTray = value;
    unawaited(windowManager.setPreventClose(value));
  }

  static void syncPlayback() {
    unawaited(_refresh());
  }

  static Future<void> _refresh() async {
    if (!desktopTraySupported) {
      return;
    }
    final bindings = _bindings;
    final toolTip = () {
      final title = bindings?.trackTitle?.call();
      return title == null || title.isEmpty ? '音乐库' : title;
    }();
    final presentation = _TrayPresentation(
      toolTip: toolTip,
      playing: bindings?.isPlaying?.call() ?? false,
      hasTrack: bindings?.hasTrack?.call() ?? false,
      settingsAvailable: bindings?.onOpenSettings != null,
    );
    final previous = _lastPresentation;
    if (previous == presentation) {
      return;
    }
    _lastPresentation = presentation;
    if (previous?.toolTip != toolTip) {
      await trayManager.setToolTip(toolTip);
    }
    if (previous == null ||
        previous.playing != presentation.playing ||
        previous.hasTrack != presentation.hasTrack ||
        previous.settingsAvailable != presentation.settingsAvailable) {
      await refreshNativeMenu?.call();
    }
  }
}

final class _TrayPresentation {
  const _TrayPresentation({
    required this.toolTip,
    required this.playing,
    required this.hasTrack,
    required this.settingsAvailable,
  });

  final String toolTip;
  final bool playing;
  final bool hasTrack;
  final bool settingsAvailable;

  @override
  bool operator ==(Object other) {
    return other is _TrayPresentation &&
        other.toolTip == toolTip &&
        other.playing == playing &&
        other.hasTrack == hasTrack &&
        other.settingsAvailable == settingsAvailable;
  }

  @override
  int get hashCode => Object.hash(toolTip, playing, hasTrack, settingsAvailable);
}

Future<void> initDesktopWindow() async {
  if (!desktopTraySupported) {
    return;
  }
  await windowManager.ensureInitialized();
  const options = WindowOptions(
    size: _mainSize,
    minimumSize: Size(800, 560),
    center: true,
    title: '音乐库',
  );
  windowManager.waitUntilReadyToShow(options, () async {
    await windowManager.show();
    await windowManager.focus();
  });
  await windowManager.setPreventClose(DesktopTray.closeToTray);
}

class DesktopTrayScope extends StatefulWidget {
  const DesktopTrayScope({required this.child, super.key});

  final Widget child;

  @override
  State<DesktopTrayScope> createState() => _DesktopTrayScopeState();
}

class _DesktopTrayScopeState extends State<DesktopTrayScope>
    implements DesktopTrayDelegate {
  bool _trayMenuOpen = false;
  bool _trayMenuRefreshPending = false;
  Future<void>? _popTrayMenuTask;

  @override
  void initState() {
    super.initState();
    if (!desktopTraySupported) {
      return;
    }
    _DesktopTrayBridge.instance.delegate = this;
    clearSuppressNativeExitForHotRestart();
    DesktopTray.refreshNativeMenu = _syncContextMenu;
    if (DesktopTray.skipTraySetupOnHotRestart) {
      unawaited(_syncContextMenu());
      DesktopTray.syncPlayback();
    } else {
      unawaited(_setupTray());
    }
    DesktopTray.skipTraySetupOnHotRestart = false;
  }

  @override
  void dispose() {
    if (desktopTraySupported) {
      DesktopTray.refreshNativeMenu = null;
      if (identical(_DesktopTrayBridge.instance.delegate, this)) {
        _DesktopTrayBridge.instance.delegate = null;
      }
    }
    super.dispose();
  }

  Future<void> _syncContextMenu({bool evenIfMenuOpen = false}) async {
    if (!desktopTraySupported) {
      return;
    }
    if (_trayMenuOpen && !evenIfMenuOpen) {
      _trayMenuRefreshPending = true;
      return;
    }
    await _applyTrayContextMenu();
  }

  Future<void> _applyTrayContextMenu() async {
    final bindings = DesktopTray._bindings;
    final playing = bindings?.isPlaying?.call() ?? false;
    final hasTrack = bindings?.hasTrack?.call() ?? false;
    final menu = buildTrayContextMenu(
      hasTrack: hasTrack,
      playing: playing,
      settingsAvailable: bindings?.onOpenSettings != null,
    );
    await trayManager.setContextMenu(menu);
  }

  Future<void> _setupTray() async {
    final icon = Platform.isWindows
        ? 'assets/tray_icon.ico'
        : 'assets/tray_icon.png';
    await trayManager.setIcon(icon);
    await trayManager.setToolTip('音乐库');
    await DesktopTray._refresh();
    await _syncContextMenu();
  }

  @override
  Future<void> showMainWindowFromTray() async {
    await windowManager.show();
    await windowManager.focus();
    DesktopTray._bindings?.onOpenMain?.call();
  }

  @override
  Future<void> exitApp() async {
    await trayManager.destroy();
    await windowManager.destroy();
    exit(0);
  }

  /// Windows needs the owner HWND focused before [TrackPopupMenu], otherwise the
  /// menu may not dismiss on outside clicks (tray_manager #63).
  @override
  Future<void> popTrayMenu() async {
    final inFlight = _popTrayMenuTask;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    final task = _popTrayMenuImpl();
    _popTrayMenuTask = task;
    await task;
    if (identical(_popTrayMenuTask, task)) {
      _popTrayMenuTask = null;
    }
  }

  Future<void> _popTrayMenuImpl() async {
    await _syncContextMenu(evenIfMenuOpen: true);
    _trayMenuOpen = true;
    final wasVisible = await windowManager.isVisible();
    try {
      // Still needed on Windows so the native menu gets foreground focus.
      // tray_manager has no replacement for this Windows-only option yet.
      // ignore: deprecated_member_use
      await trayManager.popUpContextMenu(bringAppToFront: true);
    } finally {
      _trayMenuOpen = false;
      if (!wasVisible && await windowManager.isVisible()) {
        await windowManager.hide();
      }
      if (_trayMenuRefreshPending) {
        _trayMenuRefreshPending = false;
        await _syncContextMenu();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}