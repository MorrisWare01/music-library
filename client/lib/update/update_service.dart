import 'package:dio/dio.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pub_semver/pub_semver.dart';

import 'update_asset.dart';

const updateRepository = String.fromEnvironment(
  'UPDATE_GITHUB_REPOSITORY',
  defaultValue: 'MorrisWare01/music-library',
);

class AppRelease {
  const AppRelease({
    required this.version,
    required this.notes,
    required this.page,
    this.assets = const [],
  });

  final Version version;
  final String notes;
  final Uri page;
  final List<UpdateAsset> assets;

  factory AppRelease.fromJson(Map<String, dynamic> json) {
    if (json['draft'] != false || json['prerelease'] != false) {
      throw const FormatException('不是正式发布版本');
    }
    final tag = json['tag_name'];
    final url = json['html_url'];
    if (tag is! String || url is! String) {
      throw const FormatException('缺少版本或下载地址');
    }
    final version = parseAppVersion(tag);
    final page = Uri.parse(url);
    if (version.isPreRelease ||
        page.scheme != 'https' ||
        page.host != 'github.com' ||
        page.userInfo.isNotEmpty ||
        page.hasPort) {
      throw const FormatException('无效的正式版本或发布地址');
    }
    return AppRelease(
      version: version,
      notes: json['body'] is String ? json['body'] as String : '',
      page: page,
      assets: [
        for (final asset in (json['assets'] as List? ?? const []))
          UpdateAsset.fromJson(Map<String, dynamic>.from(asset as Map)),
      ],
    );
  }
}

/// Git tags may use a leading v. Build metadata does not affect precedence.
Version parseAppVersion(String value) {
  final version = Version.parse(
    value.trim().replaceFirst(RegExp(r'^[vV]'), ''),
  );
  return Version.parse(version.toString().split('+').first);
}

class UpdateResult {
  const UpdateResult({required this.currentVersion, this.release});

  final String currentVersion;
  final AppRelease? release;
}

class UpdateCheckException implements Exception {
  const UpdateCheckException(this.message);
  final String message;
  @override
  String toString() => message;
}

class UpdateService {
  UpdateService({
    Dio? dio,
    Future<String> Function()? currentVersion,
    this.repository = updateRepository,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 10),
               receiveTimeout: const Duration(seconds: 15),
             ),
           ),
       _currentVersion = currentVersion ?? _installedVersion;

  final Dio _dio;
  final Future<String> Function() _currentVersion;
  final String repository;

  static Future<String> _installedVersion() async =>
      (await PackageInfo.fromPlatform()).version;

  Future<UpdateResult> check() async {
    try {
      if (!RegExp(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$').hasMatch(repository)) {
        throw const UpdateCheckException('更新仓库配置无效');
      }
      final current = await _currentVersion();
      final installed = parseAppVersion(current);
      final response = await _dio.get<Map<String, dynamic>>(
        'https://api.github.com/repos/$repository/releases/latest',
        options: Options(headers: {'Accept': 'application/vnd.github+json'}),
      );
      final release = AppRelease.fromJson(response.data ?? {});
      if (!release.page.path.startsWith('/$repository/releases/') ||
          release.assets.any(
            (asset) =>
                !asset.url.path.startsWith('/$repository/releases/download/'),
          )) {
        throw const FormatException('发布地址与更新仓库不匹配');
      }
      return UpdateResult(
        currentVersion: current,
        release: release.version > installed ? release : null,
      );
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      if (status == 404) {
        throw const UpdateCheckException('尚无正式版本发布，或更新仓库不可访问');
      }
      if (status == 403 || status == 429) {
        throw const UpdateCheckException('检查更新过于频繁，请稍后重试');
      }
      throw const UpdateCheckException('无法连接更新服务，请检查网络后重试');
    } on FormatException {
      throw const UpdateCheckException('版本信息格式无效，暂时无法检查更新');
    }
  }

  void close() => _dio.close(force: true);
}
