import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/desktop/tray_menu.dart';

void main() {
  test('tray context menu includes core actions', () {
    final menu = buildTrayContextMenu(
      hasTrack: true,
      playing: false,
      settingsAvailable: true,
    );
    expect(menu.items, isNotNull);
    expect(menu.getMenuItem(trayMenuShowMain)?.label, '打开主窗口');
    expect(menu.getMenuItem(trayMenuToggle)?.label, '播放');
    expect(menu.getMenuItem(trayMenuExit)?.label, '退出音乐库');
    expect(menu.getMenuItem(trayMenuSettings)?.label, '设置');
    expect(menu.items!.where((i) => i.label == '登录').length, 0);
  });
}