import 'dart:ffi';
import 'dart:io';

class UpdateTarget {
  const UpdateTarget(this.platform, this.arch);
  final String platform;
  final String arch;

  static UpdateTarget current() {
    final arch = switch (Abi.current()) {
      Abi.androidArm64 ||
      Abi.macosArm64 ||
      Abi.linuxArm64 ||
      Abi.windowsArm64 => 'arm64',
      Abi.androidArm || Abi.linuxArm => 'arm',
      Abi.androidX64 || Abi.macosX64 || Abi.linuxX64 || Abi.windowsX64 => 'x64',
      Abi.androidIA32 || Abi.linuxIA32 || Abi.windowsIA32 => 'x86',
      _ => 'unknown',
    };
    return UpdateTarget(Platform.operatingSystem, arch);
  }
}

class UpdateAsset {
  const UpdateAsset({
    required this.name,
    required this.url,
    required this.size,
    this.sha256,
  });
  final String name;
  final Uri url;
  final int size;
  final String? sha256;

  factory UpdateAsset.fromJson(Map<String, dynamic> json) {
    final name = json['name'];
    final rawUrl = json['browser_download_url'];
    final size = json['size'];
    final digest = json['digest'];
    if (name is! String ||
        name.isEmpty ||
        name.contains('/') ||
        name.contains('\\') ||
        rawUrl is! String ||
        size is! int ||
        size <= 0) {
      throw const FormatException('无效的安装包信息');
    }
    final url = Uri.parse(rawUrl);
    if (url.scheme != 'https' ||
        url.host != 'github.com' ||
        url.hasPort ||
        url.userInfo.isNotEmpty) {
      throw const FormatException('无效的安装包地址');
    }
    String? hash;
    if (digest != null) {
      if (digest is! String ||
          !RegExp(r'^sha256:[a-fA-F0-9]{64}$').hasMatch(digest)) {
        throw const FormatException('无效的安装包校验值');
      }
      hash = digest.substring(7).toLowerCase();
    }
    return UpdateAsset(name: name, url: url, size: size, sha256: hash);
  }

  int _score(UpdateTarget target) {
    final lower = name.toLowerCase();
    bool token(String pattern) =>
        RegExp('(^|[._-])($pattern)([._-]|\$)').hasMatch(lower);
    final validPlatform = switch (target.platform) {
      'android' => lower.endsWith('.apk'),
      'windows' =>
        token('windows|win') &&
            (lower.endsWith('.exe') || lower.endsWith('.msi')),
      'macos' =>
        token('macos|mac|darwin') &&
            (lower.endsWith('.dmg') || lower.endsWith('.pkg')),
      'linux' =>
        token('linux') && (lower.endsWith('.deb') || lower.endsWith('.rpm')),
      _ => false,
    };
    if (!validPlatform || target.arch == 'unknown') return -1;
    final arch = token('arm64-v8a|arm64|aarch64')
        ? 'arm64'
        : token('armeabi-v7a|armv7|arm')
        ? 'arm'
        : token('x86_64|x64|amd64')
        ? 'x64'
        : token('x86|ia32|i686')
        ? 'x86'
        : null;
    if (arch != null) return arch == target.arch ? 2 : -1;
    // APKs without ABI suffixes (e.g. app-release.apk) are universal builds.
    return target.platform == 'android' || token('universal') ? 1 : -1;
  }
}

/// Prefer an exact ABI match; never guess between equally suitable installers.
UpdateAsset? selectUpdateAsset(List<UpdateAsset> assets, UpdateTarget target) {
  var score = -1;
  UpdateAsset? selected;
  for (final asset in assets) {
    final next = asset._score(target);
    if (next < 0) continue;
    if (next > score) {
      score = next;
      selected = asset;
    } else if (next == score) {
      selected = null;
    }
  }
  return selected;
}
