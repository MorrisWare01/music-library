import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../catalog/catalog_controller.dart';
import '../domain/sleep_timer.dart';
import '../settings/app_settings.dart';
import '../update/update_tile.dart';
import 'sleep_timer_controls.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({
    super.key,
    required this.sleep,
    required this.traySupported,
    required this.onLogout,
    required this.onCloseToTrayChanged,
    required this.onCancelSleep,
    required this.onArmSleep,
    required this.onCustomSleep,
    this.onExportDiagnostics,
    this.serverAddress,
    this.onConfigureServer,
  });

  final String? serverAddress;
  final VoidCallback? onConfigureServer;
  final SleepTimerState sleep;
  final bool traySupported;
  final VoidCallback onLogout;
  final ValueChanged<bool> onCloseToTrayChanged;
  final VoidCallback onCancelSleep;
  final ValueChanged<int> onArmSleep;
  final VoidCallback onCustomSleep;
  final VoidCallback? onExportDiagnostics;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (access, switching) = ref.watch(
      accountCatalogProvider.select((state) => (state.access, state.switching)),
    );
    final closeToTray = ref.watch(
      appSettingsProvider.select((state) => state.closeToTray),
    );
    return ListView(
      children: [
        ListTile(
          leading: const Icon(Icons.dns_outlined),
          title: const Text('服务器地址'),
          subtitle: Text(serverAddress ?? '尚未配置，点击连接你自己的服务器'),
          onTap: onConfigureServer,
        ),
        ListTile(
          title: const Text('当前账号'),
          subtitle: Text(
            switching ? '正在切换账号' : access?.account?.username ?? '游客',
          ),
        ),
        if (access?.account != null)
          ListTile(
            leading: const Icon(Icons.logout),
            title: const Text('退出登录'),
            enabled: !switching,
            onTap: switching ? null : onLogout,
          ),
        const Divider(height: 1),
        if (traySupported) ...[
          const ListTile(
            title: Text('关闭主窗口'),
            subtitle: Text('点击窗口右上角关闭按钮时的行为'),
          ),
          RadioGroup<bool>(
            groupValue: closeToTray,
            onChanged: (value) {
              if (value != null) onCloseToTrayChanged(value);
            },
            child: const Column(
              children: [
                RadioListTile<bool>(
                  title: Text('最小化到托盘'),
                  subtitle: Text('隐藏窗口，程序继续在托盘运行并可播放音乐'),
                  value: true,
                ),
                RadioListTile<bool>(
                  title: Text('退出程序'),
                  subtitle: Text('完全退出应用'),
                  value: false,
                ),
              ],
            ),
          ),
        ],
        SleepTimerControls(
          sleep: sleep,
          onCancel: onCancelSleep,
          onArm: onArmSleep,
          onCustom: onCustomSleep,
        ),
        const Divider(height: 1),
        ListTile(
          leading: const Icon(Icons.bug_report_outlined),
          title: const Text('导出播放诊断'),
          subtitle: const Text('仅本地保存有限记录，不含账号凭据或文件路径；移动端复制到剪贴板'),
          onTap: onExportDiagnostics,
        ),
        const UpdateTile(),
      ],
    );
  }
}
