import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/library_client.dart';
import '../domain/identity.dart';

typedef AccountAuthentication = Future<AccountSession> Function(
  Uri base,
  String username,
  String password,
);

class AccountDialog extends ConsumerStatefulWidget {
  const AccountDialog({
    super.key,
    required this.base,
    this.login,
    this.register,
  });

  final Uri base;
  final AccountAuthentication? login;
  final AccountAuthentication? register;

  @override
  ConsumerState<AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends ConsumerState<AccountDialog> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  String? _error;
  bool _busy = false;
  bool _register = false;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit(bool register) async {
    if (_busy) return;
    final username = _username.text.trim();
    final password = _password.text;
    final problem = _credentialProblem(username, password);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final override = register ? widget.register : widget.login;
      final authenticate =
          override ??
          (register
              ? ref.read(libraryClientProvider).registerAccount
              : ref.read(libraryClientProvider).openSession);
      final session = await authenticate(widget.base, username, password);
      if (mounted) Navigator.pop(context, session);
    } on LibraryException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _authError(error.status, register);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = register ? '无法注册' : '无法登录';
      });
    }
  }

  void _setRegister(bool register) {
    if (_register == register || _busy) return;
    setState(() {
      _register = register;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final primaryLabel = _register ? '注册' : '登录';
    return AlertDialog(
      title: Text(primaryLabel),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _username,
            autofocus: true,
            enabled: !_busy,
            decoration: const InputDecoration(labelText: '用户名'),
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _password,
            enabled: !_busy,
            obscureText: true,
            decoration: const InputDecoration(labelText: '密码'),
            onSubmitted: (_) {
              if (!_busy) unawaited(_submit(_register));
            },
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 8),
          TextButton(
            onPressed: _busy ? null : () => _setRegister(!_register),
            child: Text(_register ? '已有账号？登录' : '没有账号？注册'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _busy ? null : () => unawaited(_submit(_register)),
          child: Text(primaryLabel),
        ),
      ],
    );
  }
}

String? _credentialProblem(String username, String password) {
  final length = username.runes.length;
  if (length < 2 || length > 32) return '用户名需要 2 到 32 个字符';
  if (password.length < 8) return '密码至少 8 位';
  if (password.length > 72) return '密码过长';
  return null;
}

String _authError(int? status, bool register) => switch (status) {
  401 => '账号或密码错误',
  409 => '账号已存在',
  400 => '用户名或密码不符合要求',
  _ => register ? '无法注册' : '无法登录',
};
