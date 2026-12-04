# HarmonyOS / OpenHarmony 构建

目标是 **HarmonyOS NEXT 的 ARM64 HAP**，不是在兼容旧版鸿蒙的 Android 环境中安装 APK。
Bundle name 为 `com.morrisware.music`，显示名称为「音乐库」。

## 环境

- Python 3.9+、Git、Git LFS（`git lfs install`）。
- DevEco Studio 及 HarmonyOS SDK，安装 Native/ArkTS 工具链。工程的兼容/目标版本为 **API 17 / 5.0.5(17)**；已在 Intel Mac 上使用 **DevEco Studio 26.0.1、内置 HarmonyOS SDK 26.0.1.130（API 26）** 完成未签名 debug HAP 构建，不需要为这套环境另外安装 API 17 SDK。
- DevEco 配套 Node、Hvigor、OHPM、JDK，并按所用 Flutter 分支的安装说明配置 PATH 和 `DEVECO_SDK_HOME` 等环境变量。先用该 SDK 的 `flutter doctor -v` 排除工具链问题。
- **鸿蒙 Flutter**，官方 Flutter stable 不提供 `flutter build hap`。本工程模板取自以下固定提交（预览版，升级时需一起验证插件）：

```bash
git clone --branch oh-3.50.0-preview https://gitcode.com/openharmony-tpc/flutter_flutter.git flutter-ohos
cd flutter-ohos
git checkout 9b4e3db89ed77afbfe625e074e78b70e4c6d928e
bin/flutter --version
bin/flutter doctor -v
```

当前客户端要求 Dart `^3.13.0`、Flutter `>=3.47.0`，**不能使用常见的鸿蒙 Flutter 3.22/3.27/3.35 教程环境**。不要通过降低 pubspec 的 SDK 约束绕过此限制。

## 构建

在仓库根目录执行（`OHOS_FLUTTER` 指向可执行文件，不是 SDK 目录）：

```bash
export OHOS_FLUTTER=/absolute/path/to/flutter-ohos/bin/flutter
python3 client/tool/build_ohos.py \
  --build-name=0.2.0 --build-number=2
```

默认构建 release、`ohos-arm64`、**不签名**，用于检查编译或后续独立签名；不能直接安装到真机。使用 `--debug` 构建调试版本。
服务地址由用户首次启动时填写，并保存在设备本地，不接受构建时的服务器配置。不要把私人配置放进安装包；真机上的 `127.0.0.1` 不是开发电脑。

脚本将 `lib/`、`assets/`、`ohos/` 和 pubspec 复制到 **`client/build/ohos-project/`**，仅在那里生成 `pubspec_overrides.yaml`，使用固定提交的鸿蒙插件：

- `media_kit`、音频原生库（包含鸿蒙 mpv）；
- `path_provider`、`shared_preferences`、`file_selector`、`url_launcher`；
- `package_info_plus`；
- `material_ui` / `cupertino_ui` 本地桥接包（`ohos/compat/`），统一导出固定鸿蒙 Flutter SDK 内置的 UI 实现。Pub 版本暂未覆盖 `TargetPlatform.ohos`，直接使用会在实际编译时报枚举分支不完整；桥接也覆盖 Riverpod 等依赖的间接导入。该方案依赖当前固定 SDK 仍保留内置 Material/Cupertino，升级 SDK 时需重新验证。

客户端没有 `.env` 配置资源，隔离工程直接保留客户端原有资源声明。重新准备工程时会清除旧版本遗留的服务器配置资源。

这不会修改普通客户端的 `pubspec.yaml`、`pubspec.lock` 或 Android/桌面依赖。不要直接在 `client/` 中使用官方插件执行 `flutter build hap`。构建目录保留自己的 lockfile；删除 `client/build/ohos-project/` 可完全重建。

只生成工程、不调用 Flutter：

```bash
python3 client/tool/build_ohos.py --prepare-only
```

然后可以用 DevEco Studio 打开 `client/build/ohos-project/ohos/`。每次运行脚本都会刷新该目录的原生源码，长期修改应放回 `client/ohos/`；不要将签名密码放回源码。

### Git LFS 原生库

音频库仓库通过 Git LFS 提供 `libmpv.so.2` 等二进制文件，必须能访问 GitCode 及其 LFS 服务。首次下载可能较慢；若出现 LFS `Authorization error`，需要配置 GitCode 访问权限/凭据及网络后重新下载。

**不要用 `GIT_LFS_SKIP_SMUDGE=1` 作为正式构建的解决办法**：它只会留下文本指针。脚本在 Pub 解析之后会检查 ARM64 原生库的 ELF 文件头，指针文件会明确报错。若 Pub 缓存已留下指针，进入错误中所示的缓存仓库，完成鉴权后运行 `git lfs pull`，或清理对应缓存后重新 `pub get`。凭据不应写入 Git URL 或仓库。

### 签名与真机

1. 使用上述 `--prepare-only` 生成工程，并在 DevEco 中配置开发或发布签名。
2. 把配置好的 `build-profile.json5` 另存为安全位置的本地文件，例如 `client/ohos/signing.local.json5`。证书、profile 和 keystore 路径应为**绝对路径**，因为构建目录与源码目录不同。
3. 通过参数传入完整配置：

```bash
python3 client/tool/build_ohos.py \
  --signing-profile=client/ohos/signing.local.json5 \
  --build-name=0.2.0 --build-number=2
```

新版 DevEco 可能把签名保存到 `.sign/sign-config.json5`，而不是 `build-profile.json5`。这种情况可在仓库根目录执行：

```bash
python3 client/tool/build_ohos.py --debug \
  --signing-config=client/ohos/.sign/sign-config.json5
```

若在隔离工程中配置签名，先把 `.sign/sign-config.json5` 保存到源码工程对应的已忽略目录，再运行脚本，避免刷新隔离工程时丢失。配置引用的证书、密钥库和 `.p7b` profile 都必须实际存在；仅创建签名条目或证书不代表签名完成。两个签名参数不能同时使用。默认构建不会复制 `.sign/`、`material/` 或证书申请文件；只有明确指定参数才启用签名。

传入签名配置后不再添加 `--no-codesign`。签名信息只复制到已忽略的构建目录；请勿提交证书、私钥、密码或带签名信息的正式 `build-profile.json5`。分发新版本需沿用原 bundle name 和签名，递增 build number。

Flutter 输出 HAP 到 `client/build/ohos-project/build/ohos/hap/`，原生工程也会保留在 `ohos/entry/build/default/outputs/default/`，以 Flutter 最终输出为准。已验证的未签名调试包文件名为 `entry-default-unsigned.hap`。可用 DevEco 或 `hdc install <signed.hap>` 安装；设备需开启开发者模式，开发签名的设备范围必须包含该设备。

## GitHub Actions

`.github/workflows/ohos-build.yml` 提供手动的 **HarmonyOS Build** 工作流，上传未签名 ARM64 HAP，不自动发布到 Release。

需要预先配置标签为 `self-hosted`、`harmonyos` 的构建机，安装上述工具链并确保 GitCode LFS 可访问。在仓库 Actions Variables 中设置 `OHOS_FLUTTER` 为构建机上的 Flutter 可执行文件绝对路径。官方构建不接受服务器地址变量。构建机应仅供可信仓库/维护者使用；此工作流不监听 PR，也不传入发布签名密钥。

## 当前范围与验收

已完成 **Intel Mac + DevEco 26.0.1 下的 ARM64 未签名 debug HAP 编译**，构建工具 8 项测试通过。**尚未验证 release 编译、开发/发布签名或真机运行**；编译通过不代表插件运行、音频解码或后台能力已通过验收。

- 复用现有浏览、账号、歌单、在线播放及缓存逻辑；需要真机验证 HTTP/HTTPS、mp3/flac 播放、进度跳转、音量与自动切歌。
- 下载使用应用文档目录下的音乐库，不走 Android MediaStore，不承诺出现在系统公共音乐库。卸载会清除应用内下载。
- 游客身份复用本机随机标识回退，保存于偏好设置，不读取鸿蒙硬件 ID。应验证重启后的身份、收藏及设置保持。
- 本地音频导入使用鸿蒙文件选择插件；需验证选择后的文件路径读取和重启后播放。
- 已增加鸿蒙 AVSession 桥接：同步歌曲标题、时长、进度及播放/暂停/缓冲状态，系统的播放/暂停、上一首、下一首、进度跳转回到 Dart 串行引擎处理；清空队列和引擎销毁时释放会话。媒体卡片展示位置和暂停后的保留策略由系统决定，需真机验证控制中心与锁屏交互。
- 已声明 `KEEP_BACKGROUND_RUNNING` 权限及 `audioPlayback` 后台模式，并按引擎的 `keepAlive` 状态申请音频播放长时任务：播放、缓冲及自动切歌期间保留；暂停立即停止任务但保留媒体卡片，清空队列和引擎销毁释放任务及会话。使用 UIAbility context 和返回应用的 WantAgent，AVSession 激活并同步状态后再申请长时任务。申请/停止失败通过平台异常返回，允许后续状态重试，原生日志包含 `MusicSession audio background task started/stopped`。
- 后台长时任务已经实现但**仍需真机验收**：前台开始播放后回桌面、锁屏连续跨多首，测试暂停后从系统媒体卡片恢复、缓冲/切歌不中断、清空/退出无残留任务，以及权限/系统拒绝后的行为。模拟测试不代表系统一定批准任务或不会回收。
- **尚未接入鸿蒙音频焦点通道**；不承诺中断恢复或耳机断开暂停。不要再创建第二个原生 AudioRenderer 争抢 mpv 的焦点；应先核对 mpv 音频输出的系统中断行为。Android 的通知栏与前台服务不适用于鸿蒙。
- 桌面托盘不启用；更新功能无鸿蒙 HAP 应用内安装适配，使用发布页手动获取已签名安装包。

构建工具及原生桥接模拟测试（后者使用 DevEco Node 和内置 TypeScript；非 macOS 可通过 `TYPESCRIPT_PATH` 指定编译器模块路径）：

```bash
python3 -m unittest discover -s client/tool -p 'test_*.py'
node --test client/tool/test_ohos_session.cjs
```

原生桥接模拟测试覆盖长时任务幂等申请、缓冲/切歌连续性、暂停释放、申请/停止失败重试、元数据更新失败时释放、申请过程中销毁的串行清理及系统命令回传；不替代 HarmonyOS 设备测试。

原生工程基于 OpenHarmony Flutter 模板，其 Flutter BSD 许可随附于 `LICENSE.flutter`。
