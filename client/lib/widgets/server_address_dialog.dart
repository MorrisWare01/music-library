import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../settings/server_settings.dart';

class ServerAddressDialog extends StatefulWidget {
  const ServerAddressDialog({
    super.key,
    this.initialAddress,
    this.reconnectRequired = false,
  });

  final String? initialAddress;
  final bool reconnectRequired;

  @override
  State<ServerAddressDialog> createState() => _ServerAddressDialogState();
}

class _ServerAddressDialogState extends State<ServerAddressDialog> {
  late final _controller = TextEditingController(text: widget.initialAddress);
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await ServerSettings.save(prefs, _controller.text);
      if (mounted) Navigator.pop(context, ServerSettings.read(prefs));
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message.toString());
    } catch (_) {
      if (mounted) setState(() => _error = '无法保存服务器地址，请重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      title: const Text('连接服务器'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('请填写你自己的音乐服务端地址。地址仅保存在本机，应用不会提供默认服务器。'),
            if (widget.reconnectRequired)
              const Text('确认后将停止当前播放和下载，自动重新连接新服务器。旧服务器的登录状态会清除，本地音乐和已下载文件保留。'),
            const SizedBox(height: 16),
            TextField(
              controller: _controller,
              enabled: !_saving,
              autocorrect: false,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: '服务器地址',
                hintText: 'https://music.example.com:9443',
                errorText: _error,
              ),
              onSubmitted: (_) => _save(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('稍后配置'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(
            _saving
                ? '保存中…'
                : widget.reconnectRequired
                ? '确认并重新连接'
                : '保存',
          ),
        ),
      ],
    ),
  );
}
