# macOS DMG 构建与分发

## Actions 环境

`.github/workflows/macos-release.yml` 使用两台 GitHub 托管 Runner 分别构建：

| 包标记 | Runner | 构建架构 |
| --- | --- | --- |
| `arm64` | `macos-15` | Apple Silicon `arm64` |
| `x64` | `macos-15-intel` | Intel `x86_64` |

Runner 标签按 [actions/runner-images 的当前镜像表](https://github.com/actions/runner-images#available-images) 配置；工作流同时检查 `uname -m`，架构与预期不符时失败，不静默生成错标包。未来标签下线或镜像迁移时应重新检查，而不是随意改为 `macos-latest`。

工具链：Flutter 3.50.1、Python 3.12、Ruby 3.3、CocoaPods 1.16.2，以及 Runner 自带的 Xcode。构建日志输出 Xcode 版本；暂未固定 Xcode 补丁版本。使用仓库 lockfile，`flutter pub get --enforce-lockfile` 不允许无意重解依赖。当前工程仍用 CocoaPods，不在此次发布中迁移 Swift Package Manager。

官方构建不生成或打包服务器配置，地址由用户首次启动时填写，后续保存在本机。本流程不需要 Apple 账号或签名 Secrets。

## 触发与产物

- 推送新的 `vX.Y.Z` 标签：两种架构均成功后，发布到该标签的 GitHub Release，与 Android/Windows 共存。任一架构失败会阻止 macOS 发布；已成功的构建 Artifact 仍可下载排查。
- 手动运行 **macOS Release** 并填写版本：只上传 Artifact，不修改 Release。
- 新工作流不会追溯触发既有 `v0.2.0`。不要移动旧标签；可在合入默认分支后手动验证，随后用新版本标签发布。

```text
music-macos-arm64-X.Y.Z.dmg
music-macos-arm64-X.Y.Z.dmg.sha256
music-macos-x64-X.Y.Z.dmg
music-macos-x64-X.Y.Z.dmg.sha256
```

包名与现有自动更新匹配规则兼容；更新器只打开 DMG，不自动替换 Applications 内正在运行的应用。此流程不宣称 Universal 包，也不生成 App Store 安装包。

## 构建与校验

1. 用 Flutter `--config-only` 准备 Release 配置及 Pods，再由 `xcodebuild` 指定架构构建，禁用证书签名。不通过 Flutter 的普通 CI 构建入口替换成禁用 sandbox 的 entitlement 文件。
2. 复制完整的 `音乐库.app` 到临时目录。保留 Framework symlink，拒绝指向 app 外部的链接。
3. 校验 bundle ID、版本、build number、Flutter 资源和 mpv；对每个 Mach-O 文件执行 `lipo -archs`，要求包含包名对应的架构。用 `otool -L` 拒绝 `/opt/homebrew`、`/usr/local` 或构建机路径等未打包依赖。
4. 在副本内从内到外进行 ad-hoc 签名，外层 app 使用现有 `Runner/Release.entitlements`，保留 sandbox/网络/用户选择文件等权限；不改写源码产物或移除隔离属性。
5. 用系统 `hdiutil` 生成压缩 DMG，内含 app、Applications 拖放链接和测试分发说明；验证镜像、只读挂载，复制到临时安装目录后再次校验架构、完整性和签名，最后卸载镜像，生成 SHA-256。

打包入口（必须在 macOS、Python 3.11+ 上执行）：

```bash
python3 client/tool/build_macos_dmg.py package \
  --app 'client/build/macos/Build/Products/Release/音乐库.app' \
  --arch arm64 --version 0.2.1 --build-number 1001
```

参数必须与 app 中实际版本和架构一致。默认输出仓库根目录已忽略的 `dist/macos/`，不修改应用文档目录或 `/Applications`。打包器不负责 Flutter 编译；本机先按照工作流配置、构建对应架构。

## 签名与安全限制

当前为 **ad-hoc 签名，未做 Developer ID 签名、未公证**。ad-hoc 用于保持代码签名结构完整和支持 Apple Silicon 运行要求，**不证明发布者身份，也不提供 Gatekeeper 信任**。`codesign --verify` 通过不等于 Gatekeeper 放行。

从网络下载后，macOS 仍可能阻止打开，企业策略可能禁止运行。不得把关闭 Gatekeeper、批量删除 quarantine 或绕过系统安全策略作为默认安装步骤。公开正式分发应另接 Developer ID Application 证书、可信时间戳、Hardened Runtime、`notarytool` 公证及 `stapler`，并重新验证 sandbox/原生插件。

## 验收边界

项目配置最低 macOS 12.0，但新 Xcode、Flutter 和原生依赖的实际运行兼容性仍需目标系统验证，不能仅凭主工程配置保证所有 macOS 12 设备可用。

脚本单元测试以模拟系统工具测试编排，不替代真实 macOS 构建。CI 的镜像挂载/复制/签名校验也不启动应用，不保证 UI、网络、FLAC 解码或音频输出正常。正式发布前至少分别在 Intel 和 Apple Silicon 上验证：

- 下载后系统安全提示及安装路径；复制到 Applications 后启动；版本/架构正确。
- 浏览、登录、播放、FLAC、本地导入、下载、诊断导出与托盘行为。
- sandbox 下 Music/用户选择文件的读写权限，旧版更新后的偏好和音乐数据保持。
- macOS 12 与较新版本上的动态库加载和音频播放。
