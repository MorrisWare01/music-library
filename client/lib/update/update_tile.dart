import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'update_dialog.dart';

import 'update_service.dart';

class UpdateTile extends StatefulWidget {
  const UpdateTile({super.key, this.createService});

  final UpdateService Function()? createService;

  @override
  State<UpdateTile> createState() => _UpdateTileState();
}

class _UpdateTileState extends State<UpdateTile> {
  late final UpdateService _service;
  String? _version;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _service = widget.createService?.call() ?? UpdateService();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) setState(() => _version = info.version);
    } catch (_) {
      // A version lookup failure must not prevent opening settings.
    }
  }

  @override
  void dispose() {
    _service.close();
    super.dispose();
  }

  void _message(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _check() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final result = await _service.check();
      if (!mounted) return;
      setState(() => _version = result.currentVersion);
      final release = result.release;
      if (release == null) {
        _message('当前已是最新版本（${result.currentVersion}）');
        return;
      }
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => UpdateDialog(result: result),
      );
    } on UpdateCheckException catch (error) {
      if (mounted) _message(error.message);
    } catch (_) {
      if (mounted) _message('检查更新失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.system_update_alt),
    title: const Text('检查更新'),
    subtitle: Text(_checking ? '正在检查更新…' : '当前版本：${_version ?? '未知'}'),
    trailing: _checking
        ? const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.chevron_right),
    onTap: _checking ? null : _check,
  );
}
