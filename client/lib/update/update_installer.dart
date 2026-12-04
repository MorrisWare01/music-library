import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'update_asset.dart';
import 'update_service.dart';

class UpdateInstaller {
  UpdateInstaller({Dio? dio, Future<Directory> Function()? directory})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 60),
            ),
          ),
      _directory = directory ?? getTemporaryDirectory;

  final Dio _dio;
  final Future<Directory> Function() _directory;
  static const _channel = MethodChannel('app.music/update');

  Future<File> download(
    UpdateAsset asset, {
    required CancelToken cancelToken,
    required void Function(int received, int total) onProgress,
  }) async {
    File? partial;
    try {
      final root = await _directory();
      final directory = Directory(p.join(root.path, 'updates'));
      await directory.create(recursive: true);
      // Never use a server supplied filename as a local path.
      final extension = p.extension(asset.name).toLowerCase();
      if (![
        '.apk',
        '.exe',
        '.msi',
        '.dmg',
        '.pkg',
        '.deb',
        '.rpm',
      ].contains(extension)) {
        throw const UpdateCheckException('不支持此安装包格式');
      }
      final destination = File(p.join(directory.path, 'update$extension'));
      partial = File('${destination.path}.part');
      await _dio.download(
        asset.url.toString(),
        partial.path,
        cancelToken: cancelToken,
        deleteOnError: true,
        onReceiveProgress: (received, _) => onProgress(received, asset.size),
      );
      if (cancelToken.isCancelled) throw cancelToken.cancelError!;
      if (await partial.length() != asset.size) {
        throw const UpdateCheckException('安装包大小不匹配，请重新下载');
      }
      if (asset.sha256 != null) {
        final digest = await sha256.bind(partial.openRead()).first;
        if (digest.toString() != asset.sha256) {
          throw const UpdateCheckException('安装包校验失败，请重新下载');
        }
      }
      if (cancelToken.isCancelled) throw cancelToken.cancelError!;
      if (await destination.exists()) await destination.delete();
      return await partial.rename(destination.path);
    } finally {
      if (partial != null && await partial.exists()) await partial.delete();
    }
  }

  /// Returns false when Android first needs the user to grant install access.
  Future<bool> install(File file) async {
    if (!await file.exists()) {
      throw const UpdateCheckException('安装包已被清理，请重新下载');
    }
    if (Platform.isAndroid) {
      return await _channel.invokeMethod<bool>('install', {
            'path': file.path,
          }) ??
          false;
    }
    final ProcessResult? result;
    if (Platform.isWindows) {
      // ShellExecute via url_launcher supports installer UAC elevation and MSI
      // associations without passing server-controlled text through a shell.
      if (!await launchUrl(file.uri, mode: LaunchMode.externalApplication)) {
        throw const UpdateCheckException('无法打开系统安装程序');
      }
      return true;
    } else if (Platform.isMacOS) {
      result = await Process.run('/usr/bin/open', [file.path]);
    } else if (Platform.isLinux) {
      result = await Process.run('xdg-open', [file.path]);
    } else {
      throw const UpdateCheckException('当前系统不支持应用内安装');
    }
    if (result.exitCode != 0) {
      throw const UpdateCheckException('无法打开系统安装程序');
    }
    return true;
  }

  void close() => _dio.close(force: true);
}
