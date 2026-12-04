import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../catalog/catalog_controller.dart';
import '../domain/sleep_timer.dart';
import '../domain/stream_quality.dart';
import '../settings/app_settings.dart';
import '../update/update_tile.dart';
import 'confirm_action_dialog.dart';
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
    final quality = ref.watch(
      appSettingsProvider.select((state) => state.streamQuality),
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
            onTap: switching
                ? null
                : () async {
                    final account = access!.account!;
                    final confirmed = await confirmAction(
                      context,
                      title: '退出登录',
                      message: '确定退出「${account.username}」的登录吗？退出后将回到游客模式。',
                      confirmLabel: '退出登录',
                    );
                    if (!context.mounted || !confirmed) return;
                    final current = ref.read(accountCatalogProvider);
                    if (!current.switching &&
                        current.access?.account == account) {
                      onLogout();
                    }
                  },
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
        const ListTile(
          leading: Icon(Icons.high_quality_outlined),
          title: Text('在线播放音质'),
          subtitle: Text('下次从列表开始播放时生效，不中断当前播放。下载及已有本地文件保持原音质；首次转码可能需要等待。'),
        ),
        RadioGroup<StreamQuality>(
          groupValue: quality,
          onChanged: (value) async {
            if (value == null) return;
            try {
              await ref
                  .read(appSettingsProvider.notifier)
                  .setStreamQuality(value);
            } catch (_) {
              if (context.mounted) {
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(const SnackBar(content: Text('音质已更改，但无法保存设置')));
              }
            }
          },
          child: Column(
            children: [
              for (final value in StreamQuality.values)
                RadioListTile<StreamQuality>(
                  title: Text(value.label),
                  subtitle: Text(value.description),
                  value: value,
                ),
            ],
          ),
        ),
        const Divider(height: 1),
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
