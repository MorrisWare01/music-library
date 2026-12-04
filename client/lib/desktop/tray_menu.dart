import 'package:tray_manager/tray_manager.dart';

const trayMenuShowMain = 'tray_show_main';
const trayMenuToggle = 'tray_toggle';
const trayMenuPrevious = 'tray_previous';
const trayMenuNext = 'tray_next';
const trayMenuSettings = 'tray_settings';
const trayMenuExit = 'tray_exit';

Menu buildTrayContextMenu({
  required bool hasTrack,
  required bool playing,
  required bool settingsAvailable,
}) {
  return Menu(
    items: [
      MenuItem(key: trayMenuShowMain, label: '打开主窗口'),
      MenuItem.separator(),
      MenuItem(
        key: trayMenuToggle,
        label: playing ? '暂停' : '播放',
        disabled: !hasTrack,
      ),
      MenuItem(
        key: trayMenuPrevious,
        label: '上一首',
        disabled: !hasTrack,
      ),
      MenuItem(
        key: trayMenuNext,
        label: '下一首',
        disabled: !hasTrack,
      ),
      MenuItem.separator(),
      MenuItem(
        key: trayMenuSettings,
        label: '设置',
        disabled: !settingsAvailable,
      ),
      MenuItem.separator(),
      MenuItem(key: trayMenuExit, label: '退出音乐库'),
    ],
  );
}