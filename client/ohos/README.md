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
- 新下载使用 DOWNLOAD 模式保存到公共 `Download/com.morrisware.music/音乐库/`，下载页显示保存位置；旧应用内下载继续发现和离线读取，不自动迁移。此改动尚未完成 HAP 编译或真机验收，详见下方「公共下载与旧文件」。
- 游客身份复用本机随机标识回退，保存于偏好设置，不读取鸿蒙硬件 ID。应验证重启后的身份、收藏及设置保持。
- 本地音频导入使用鸿蒙文件选择插件；需验证选择后的文件路径读取和重启后播放。
- 已增加鸿蒙 AVSession 桥接：同步歌曲标题、时长、进度及播放/暂停/缓冲状态，系统的播放/暂停、上一首、下一首、进度跳转回到 Dart 串行引擎处理；清空队列和引擎销毁时释放会话。媒体卡片展示位置和暂停后的保留策略由系统决定，需真机验证控制中心与锁屏交互。
- 已声明 `KEEP_BACKGROUND_RUNNING` 权限及 `audioPlayback` 后台模式，并按引擎的 `keepAlive` 状态申请音频播放长时任务：播放、缓冲及自动切歌期间保留；暂停立即停止任务但保留媒体卡片，清空队列和引擎销毁释放任务及会话。使用 UIAbility context 和返回应用的 WantAgent，AVSession 激活并同步状态后再申请长时任务。申请/停止失败通过平台异常返回，允许后续状态重试，原生日志包含 `MusicSession audio background task started/stopped`。
- 后台长时任务已经实现但**仍需真机验收**：前台开始播放后回桌面、锁屏连续跨多首，测试暂停后从系统媒体卡片恢复、缓冲/切歌不中断、清空/退出无残留任务，以及权限/系统拒绝后的行为。模拟测试不代表系统一定批准任务或不会回收。
- **尚未接入鸿蒙音频焦点通道**；不承诺中断恢复或耳机断开暂停。不要再创建第二个原生 AudioRenderer 争抢 mpv 的焦点；应先核对 mpv 音频输出的系统中断行为。Android 的通知栏与前台服务不适用于鸿蒙。
- 桌面托盘不启用；更新功能无鸿蒙 HAP 应用内安装适配，使用发布页手动获取已签名安装包。

## 公共下载与旧文件

原生 HAP 使用 `DocumentViewPicker.save` 的 `DocumentPickerMode.DOWNLOAD` 获取公共下载目录：跳过选择界面，返回 `Download/包名/` 的持久授权目录 URI。新增的 `MusicDownloadPlugin` 只使用 API 17 以前已公开的能力：DOWNLOAD/pickerMode 和带 context 的构造器从 API 12 提供，`FileUri.path`、文件复制、同步及不覆盖移动均在 API 17 可用；没有使用 master 文档中新增加的 API 23 选项，也不申请广泛存储权限。

核对依据为官方 [保存用户文件](https://github.com/openharmony/docs/blob/master/zh-cn/application-dev/file-management/save-user-file.md#download模式保存文件)、[picker API](https://github.com/openharmony/docs/blob/master/zh-cn/application-dev/reference/apis-core-file-kit/js-apis-file-picker.md#documentpickermode12) 和版本化 [picker 声明](https://github.com/openharmony/interface_sdk-js/blob/OpenHarmony-5.1.0-Release/api/@ohos.file.picker.d.ts)、[文件系统声明](https://github.com/openharmony/interface_sdk-js/blob/OpenHarmony-5.1.0-Release/api/@ohos.file.fs.d.ts)、[文件 URI 声明](https://github.com/openharmony/interface_sdk-js/blob/OpenHarmony-5.1.0-Release/api/@ohos.file.fileuri.d.ts)。本次使用官方 OpenHarmony SDK **5.1.0.107 / API 18 声明**及固定鸿蒙 Flutter 引擎的真实 embedding 运行 ArkTS 1.1 限制检查和桥接类型检查，均无诊断，并由原生 `es2abc --target-api-version=17` 生成独立 ABC。**这是单个下载桥接的 SDK 检查和 API 17 字节码编译，不是安装了 HarmonyOS API 17 SDK，也不是完整 HAP 构建或真机验证**。SDK 检查实际发现并修复了通用 TypeScript 转译未发现的两处 catch 值直接 throw 限制。

- 保存结构为 `Download/com.morrisware.music/音乐库/<服务器原相对路径>`；其他服务器使用 `音乐库/servers/<服务器命名空间>/<原相对路径>`，保留原文件名和扩展名。同名文件不覆盖，发布会失败并显示可重试提示；不自动改名，以保持重启扫描与服务器歌曲的对应关系。
- 网络下载先写私有临时目录，暂停/继续沿用控制器的 Range 校验。发布阶段不可暂停；复制到公共目录的 `.music-download-pending` 临时文件，校验长度后，用 `moveFileSync(..., 1)` 拒绝重名并提交；发布接口再核验 URI/路径可读性。只有公共发布和 Dart 读取校验成功才显示完成；失败不会静默改存私有目录并宣称公开保存。
- 公共发布失败后，本次运行内保留完整私有临时文件，重试直接再次发布，避免重复联网下载。关闭进程后不承诺恢复未完成任务或退出应用后继续下载；重启只扫描正式公共文件与旧下载，忽略公共发布临时文件和旧 `.part`，未完成歌曲可重新下载。
- 原生桥接按 URI 编码各路径段，使用官方 `FileUri.path` 转换并分别打开公共 URI 和文件路径校验；Dart 再校验文件长度，现有离线播放继续使用文件路径。重启重新取得持久授权目录、扫描并验证可读性，不把原始文档 URI直接塞进播放引擎。不改变引擎、队列或系统会话。
- 旧应用文档目录的下载仍可在「已下载」及下载任务中发现，并显示「应用内保存（旧下载）」；不会批量删除或强制迁移，卸载仍会清除这些旧私有文件。公共扫描失败时保留可用旧下载并显示警告；新下载依然要求公共发布成功。明确点击删除下载才删除相应文件；失败任务的删除只清理其私有临时文件，不删除导致重名的既有公共文件。
- `Download` 是公共文件目录，**不等同于系统 Music 媒体库，也不保证其他播放器自动收录**。文件管理器的分类视图与目录浏览可能不同，应在「下载」目录中验收。公共目录不保存账号、服务器地址、令牌等敏感信息；命名空间沿用服务器散列值。

最短真机验收（仍待执行）：

1. 按上方构建及签名步骤生成新的签名 HAP，保持原 bundle/签名并递增 build number，用 DevEco 或 `hdc install <signed.hap>` 覆盖安装，保留一个旧版已下载文件；不要卸载或清数据。HAP 从 `client/build/ohos-project/build/ohos/hap/` 获取，本次没有生成可安装产物。
2. 下载含中文、空格、`#`、`%` 的一首歌曲。确认下载页显示「保存位置：文件管理 → 下载 / com.morrisware.music/音乐库/...」，在文件管理器「下载」目录定位同名文件，比较长度；不要以 Music 分类或其他播放器是否收录作为成功条件。
3. 下载中暂停/继续，确认最终文件字节/大小正确；另测空间不足或文件访问失败，确认任务显示失败、没有公开保存成功提示，恢复条件后重试。在目标位置预置同名文件，确认不会覆盖；删除失败任务也不应删除该既有文件。
4. 强制关闭后重新打开，检查公共文件和旧私有文件均回到「已下载」及下载任务，位置标识正确；断网后分别播放两种文件并拖动进度；新文件选择此前未在线播放、未加入播放队列的歌曲。此步需要确认实际播放源来自下载文件，排除在线播放缓存；不要删除原有用户数据来验证。
5. 切换两个服务器下载相同相对路径，确认公共路径、重启扫描及离线文件相互隔离；另在公共发布复制期间终止应用，确认残留 `.music-download-pending` 不会被标为已下载。

存储回归检查：

```bash
# Flutter >=3.47 / Dart >=3.13，先在相应工程完成 pub get
cd client
flutter test --no-pub test/harmony_download_store_test.dart test/download_controller_test.dart test/download_test.dart test/library_path_test.dart
flutter analyze --no-pub
```

`harmony_download_store_test.dart` 进入真实 `UserDownloadStore → HarmonyDownloadStore → MethodChannel` 边界，使用临时文件和本机 HTTP 服务，只模拟原生通道；覆盖成功发布、失败不报成功、完整文件重试、删除失败任务保留重名文件、重启发现、旧文件兼容、扫描失败提示、服务器隔离及 Range 续传。测试明确关闭 Flutter widget binding 默认的 HTTP-400 覆盖，实际使用 loopback 服务；没有用自写 Flutter stub。`test_ohos_downloads.cjs` 转译实际 ArkTS 源码并模拟 Harmony 系统 API，在主机文件系统上验证公共复制、失败清理、重名及复制中重名、URI读取、持久目录重取、未完成文件过滤和删除。两者都不能替代真实系统授权、文件管理器或 mpv 离线读取验收。

本次 Linux 验证使用仓库 CI 固定的官方 Flutter **3.50.1 / Dart 3.14.0**，工具与缓存均在 `/tmp`。上述 4 个测试文件共 **23 项通过（含新增 8 项）**；定向分析存储、控制器及新增测试无问题，全量 `flutter analyze --no-pub` 返回 9 项既有 info，已在 HEAD 的独立基线副本确认完全一致。严格 `pub get --enforce-lockfile` 因该 SDK 要求 `test_api 0.7.14`、仓库锁文件固定 `0.7.12` 而失败；实际测试在 `/tmp` 原源码副本中仅重新解析这一传递依赖，未修改仓库依赖声明或锁文件。因此不能称为原锁文件的完整通过记录。

单个桥接的真实 SDK 检查可复现为：

```bash
node client/tool/check_ohos_download_bridge.cjs \
  /absolute/path/to/sdk/ets \
  /absolute/path/to/extracted/flutter_embedding/package \
  /tmp/music-library-arkts-out
```

三个参数依次是包含 `oh-uni-package.json` 和 `build-tools/ets-loader` 的真实 SDK ets 目录、真实 Flutter embedding HAR 解压后的 package 目录、可写临时产物目录。脚本使用 SDK 自带 ArkTS-aware 编译器/限制检查器，并调用原生 es2abc 生成 target API 17 ABC；输出会明确显示 SDK 实际声明版本。它只检查本下载桥接，不检查完整 embedding/UI 转换和 HAP 链接。不要用编造的 Flutter 声明替代真实 embedding。本次 embedding 来自固定鸿蒙 Flutter 提交 `9b4e3db89ed77afbfe625e074e78b70e4c6d928e` 指定的引擎 `d55dc4bdf08dd31de6cb88fd8e56c8bccea7656b`。

本次另在 `/tmp` 安装官方 registry 的 Hvigor/ohos-plugin `6.26.22`，加载固定 Flutter fork 的真实 `flutter-hvigor-plugin`，对原生工程副本执行 `assembleHap`。结果为错误 **00303312：指定 SDK 路径中找不到对应版本**；下载的公开 OpenHarmony API 18 包不是工程所需的 HarmonyOS `5.0.5(17)` 产品 SDK。未改工程的 target/runtimeOS 来绕过此错误，也没有产生 HAP。下一步需要配置能识别该工程目标的真实 HarmonyOS SDK/DevEco 构建环境，再走上方原始构建及签名流程；独立 ABC 不能安装到手机。

构建工具及原生桥接模拟测试（后者使用 DevEco Node 和内置 TypeScript；非 macOS 可通过 `TYPESCRIPT_PATH` 指定编译器模块路径）：

```bash
python3 -m unittest discover -s client/tool -p 'test_*.py'
node --test client/tool/test_ohos_session.cjs client/tool/test_ohos_downloads.cjs
```

原生桥接模拟测试覆盖长时任务幂等申请、缓冲/切歌连续性、暂停释放、申请/停止失败重试、元数据更新失败时释放、申请过程中销毁的串行清理及系统命令回传；不替代 HarmonyOS 设备测试。

原生工程基于 OpenHarmony Flutter 模板，其 Flutter BSD 许可随附于 `LICENSE.flutter`。
