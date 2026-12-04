part of 'tray_scope.dart';

/// Forwards native window and tray events to the active [DesktopTrayScope] state.
abstract interface class DesktopTrayDelegate {
  Future<void> exitApp();
  Future<void> popTrayMenu();
  Future<void> showMainWindowFromTray();
}

Future<void> ensureDesktopTrayBridgeRegistered() async {
  final bridge = _DesktopTrayBridge.instance;
  windowManager.removeListener(bridge);
  windowManager.addListener(bridge);
  trayManager.removeListener(bridge);
  trayManager.addListener(bridge);
}

final class _DesktopTrayBridge with WindowListener, TrayListener {
  _DesktopTrayBridge._();
  static final _DesktopTrayBridge instance = _DesktopTrayBridge._();

  DesktopTrayDelegate? delegate;

  @override
  Future<void> onWindowClose() async {
    if (suppressNativeExitForHotRestart) {
      return;
    }
    if (!DesktopTray.closeToTray) {
      await _exitAppFromBridge();
      return;
    }
    await windowManager.hide();
  }

  Future<void> _exitAppFromBridge() async {
    final active = delegate;
    if (active != null) {
      await active.exitApp();
      return;
    }
    await trayManager.destroy();
    await windowManager.destroy();
    exit(0);
  }

  @override
  void onTrayIconMouseDown() {
    if (Platform.isWindows || Platform.isMacOS) {
      unawaited(delegate?.showMainWindowFromTray());
    }
  }

  @override
  void onTrayIconRightMouseDown() {
    unawaited(delegate?.popTrayMenu());
  }

  @override
  void onTrayIconMouseUp() {
    if (Platform.isLinux) {
      unawaited(delegate?.showMainWindowFromTray());
    }
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case trayMenuShowMain:
        unawaited(delegate?.showMainWindowFromTray());
      case trayMenuToggle:
        unawaited(() async {
          await DesktopTray._bindings?.onToggle?.call();
          await DesktopTray._refresh();
        }());
        return;
      case trayMenuPrevious:
        unawaited(DesktopTray._bindings?.onPrevious?.call());
      case trayMenuNext:
        unawaited(DesktopTray._bindings?.onNext?.call());
      case trayMenuSettings:
        unawaited(() async {
          await delegate?.showMainWindowFromTray();
          DesktopTray._bindings?.onOpenSettings?.call();
        }());
      case trayMenuExit:
        unawaited(delegate?.exitApp());
      default:
        break;
    }
    unawaited(DesktopTray._refresh());
  }
}