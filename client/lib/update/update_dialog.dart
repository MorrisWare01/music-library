import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'update_asset.dart';
import 'update_installer.dart';
import 'update_service.dart';

class UpdateDialog extends StatefulWidget {
  const UpdateDialog({
    super.key,
    required this.result,
    this.target,
    this.createInstaller,
  });
  final UpdateResult result;
  final UpdateTarget? target;
  final UpdateInstaller Function()? createInstaller;

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  late final UpdateInstaller _installer;
  late final UpdateAsset? _asset;
  CancelToken? _cancel;
  File? _file;
  bool _busy = false;
  int _received = 0;
  int _total = 0;
  String? _message;

  @override
  void initState() {
    super.initState();
    _installer = widget.createInstaller?.call() ?? UpdateInstaller();
    _asset = selectUpdateAsset(
      widget.result.release!.assets,
      widget.target ?? UpdateTarget.current(),
    );
  }

  @override
  void dispose() {
    _cancel?.cancel();
    _installer.close();
    super.dispose();
  }

  Future<void> _download() async {
    if (_busy) return;
    final cancel = CancelToken();
    setState(() {
      _busy = true;
      _cancel = cancel;
      _message = null;
      _file = null;
      _received = 0;
      _total = _asset!.size;
    });
    try {
      final file = await _installer.download(
        _asset!,
        cancelToken: cancel,
        onProgress: (received, total) {
          if (mounted) {
            setState(() {
              _received = received;
              _total = total;
            });
          }
        },
      );
      if (!mounted) return;
      setState(() {
        _file = file;
        _message = '下载完成，请点击“安装更新”。系统会要求确认安装。';
      });
    } on DioException catch (error) {
      if (mounted) {
        setState(
          () => _message = CancelToken.isCancel(error)
              ? '下载已取消'
              : '下载失败，请检查网络后重试',
        );
      }
    } on UpdateCheckException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } catch (_) {
      if (mounted) setState(() => _message = '下载失败，请检查网络和存储空间后重试');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _cancel = null;
        });
      }
    }
  }

  Future<void> _install() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final opened = await _installer.install(_file!);
      if (mounted) {
        setState(
          () => _message = opened
              ? '已打开系统安装程序，请按系统提示完成更新；桌面端如需替换文件，请先退出本应用。'
              : '请允许安装未知应用，返回后再次点击“安装更新”。',
        );
      }
    } on UpdateCheckException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on PlatformException catch (error) {
      if (mounted) setState(() => _message = error.message ?? '无法打开安装程序');
    } catch (_) {
      if (mounted) {
        setState(() => _message = '无法安装，请重试。Android 安装包需与当前应用使用相同签名。');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openPage() async {
    try {
      if (await launchUrl(
        widget.result.release!.page,
        mode: LaunchMode.externalApplication,
      )) {
        return;
      }
    } catch (_) {
      // Keep the fallback failure visible in the dialog.
    }
    if (mounted) setState(() => _message = '无法打开浏览器，请稍后重试');
  }

  @override
  Widget build(BuildContext context) {
    final release = widget.result.release!;
    final downloading = _cancel != null;
    final progress = _total > 0 ? (_received / _total).clamp(0.0, 1.0) : null;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text('发现新版本 ${release.version}'),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  '当前版本：${widget.result.currentVersion}\n\n'
                  '${release.notes.trim().isEmpty ? '暂无更新说明' : release.notes}',
                ),
                const SizedBox(height: 16),
                Text(
                  _asset == null
                      ? '此版本没有可唯一匹配当前系统和架构的安装包，请前往发布页手动选择。'
                      : '安装包：${_asset.name}\n将在应用内下载，然后打开系统安装程序。',
                ),
                if (downloading) ...[
                  const SizedBox(height: 12),
                  LinearProgressIndicator(value: progress),
                  Text(
                    '下载中 ${(_received / 1048576).toStringAsFixed(1)} / '
                    '${(_total / 1048576).toStringAsFixed(1)} MB'
                    '${progress == null ? '' : '（${(progress * 100).toStringAsFixed(0)}%）'}',
                  ),
                ],
                if (_message != null) ...[
                  const SizedBox(height: 12),
                  Text(_message!),
                ],
              ],
            ),
          ),
        ),
        actions: [
          if (downloading)
            TextButton(
              onPressed: () => _cancel?.cancel(),
              child: const Text('取消下载'),
            )
          else
            TextButton(
              onPressed: _busy ? null : () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          if (_file != null)
            TextButton(
              onPressed: _busy ? null : _download,
              child: const Text('重新下载'),
            ),
          if (_asset == null)
            FilledButton(onPressed: _openPage, child: const Text('前往发布页'))
          else
            FilledButton(
              onPressed: _busy ? null : (_file == null ? _download : _install),
              child: Text(_file == null ? '下载更新' : '安装更新'),
            ),
        ],
      ),
    );
  }
}
