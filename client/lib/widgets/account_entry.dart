import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../catalog/catalog_controller.dart';

/// Mobile account entry and shortcuts. Playback/likes remain in the parent.
class AccountEntry extends ConsumerWidget {
  const AccountEntry({
    super.key,
    required this.onLogin,
    required this.onSettings,
    required this.onDownloads,
  });
  final VoidCallback onLogin;
  final VoidCallback onSettings;
  final VoidCallback onDownloads;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (access, switching) = ref.watch(
      accountCatalogProvider.select((state) => (state.access, state.switching)),
    );
    final account = access?.account;
    final enabled = access != null && !switching;
    return Column(
      children: [
        ListTile(
          leading: const Icon(Icons.account_circle_outlined),
          title: Text(switching ? '正在切换账号' : account?.username ?? '游客'),
          subtitle: Text(account == null ? '点击登录或注册' : '账号管理'),
          trailing: const Icon(Icons.chevron_right),
          enabled: enabled,
          onTap: enabled ? (account == null ? onLogin : onSettings) : null,
        ),
        Row(
          children: [
            Expanded(
              child: ListTile(
                leading: const Icon(Icons.download_outlined),
                title: const Text('下载'),
                onTap: onDownloads,
              ),
            ),
            Expanded(
              child: ListTile(
                leading: const Icon(Icons.settings_outlined),
                title: const Text('设置'),
                onTap: onSettings,
              ),
            ),
          ],
        ),
        const Divider(height: 1),
      ],
    );
  }
}

class AccountRailFooter extends ConsumerWidget {
  const AccountRailFooter({
    super.key,
    required this.onOpen,
    this.selected = false,
  });
  final VoidCallback onOpen;
  final bool selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (access, switching) = ref.watch(
      accountCatalogProvider.select((state) => (state.access, state.switching)),
    );
    final account = access?.account;
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: SizedBox(
          width: 72,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: '我的',
                onPressed: onOpen,
                isSelected: selected,
                style: IconButton.styleFrom(
                  backgroundColor: selected
                      ? Theme.of(context).colorScheme.secondaryContainer
                      : null,
                  foregroundColor: selected
                      ? Theme.of(context).colorScheme.onSecondaryContainer
                      : color,
                ),
                icon: Icon(
                  account == null ? Icons.person_outline : Icons.person,
                ),
              ),
              Text(
                switching ? '正在切换账号' : account?.username ?? '游客',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
