# music_client

Flutter 客户端，连接仓库里 `music/` 对应的 HTTP 音乐库服务。

## 架构与验收

当前采用 **Riverpod + Dio + shared_preferences**，音频引擎为 `media_kit`。Retrofit、GoRouter、MMKV 暂缓引入，不作为待补齐的必选依赖。

- Riverpod 管理设置、身份/歌单、目录浏览、搜索、下载任务以及队列/进度状态。
- Dio 承载曲库与账号 JSON API；`LibraryClient` 由应用 Provider 作用域统一创建、注入和关闭。音频流与下载保留独立实现。
- `shared_preferences` 保留原有配置和歌单存储格式；登录 token 目前仍在普通偏好设置中，平台安全存储迁移尚未完成。
- 播放进度仅由播放器区域订阅；`app.dart` 仍负责部分播放源解析、恢复和副作用编排，不代表全部业务已迁出 Widget。
- 下载服务独立于页面显示状态，但不保证应用进程退出后继续下载。

模块边界、验证记录、提交分组建议及发布前检查见 [架构与发布验收](docs/architecture-and-release.md)。Debug 构建和自动测试通过，不等于 Release 签名、升级安装及各平台实机验收通过。

## 运行

在 `client/` 目录：

```bash
flutter pub get
```

客户端不预设服务器，也不需要配置文件。首次启动填写自己的 HTTP(S) 地址，或稍后进入「设置 → 服务器地址」配置；未配置时不请求音乐服务端。地址仅保存在设备本地，正常更新不会覆盖。修改已连接服务器的地址后，点击「确认并重新连接」立即生效，无需退出应用。切换会停止播放和下载、清空旧队列并清除旧登录状态，新服务器不会收到旧服务器的登录令牌。本地音乐和已下载文件保留，下载和播放缓存按服务器隔离。旧版升级到此配置方式后需手动填写并重新登录。

### Windows / Linux

```bash
flutter run -d windows
# 或
flutter run -d linux
```

### Android

首次需要 Android SDK 与一台设备或模拟器：

```bash
flutter run -d android
```

打包调试 APK：

```bash
flutter build apk --debug
```

### 鸿蒙（HarmonyOS NEXT / OpenHarmony）

已添加 ARM64 HAP 工程与隔离构建脚本，需要鸿蒙专用 Flutter SDK 和 DevEco 工具链：

```bash
# 在仓库根目录执行；不能使用官方 Flutter stable
export OHOS_FLUTTER=/absolute/path/to/flutter-ohos/bin/flutter
python3 client/tool/build_ohos.py
```

默认输出未签名 HAP，不改动现有 Android/桌面依赖。SDK 固定版本、Git LFS 原生库、签名、手动 CI 和已知限制见 [`ohos/README.md`](ohos/README.md)。已在 Intel Mac + DevEco 26.0.1 完成 debug 及已签名 release HAP 编译。鸿蒙已增加 AVSession 系统媒体控制桥接及音频播放后台长时任务，控制中心、锁屏及后台跨曲播放仍需真机验收；尚未接入鸿蒙音频焦点通道，中断恢复及耳机断开行为未验证。

### Android 通知栏与锁屏播放

播放曲目后，通知栏和锁屏会显示系统媒体播放器，支持播放/暂停、上一首、下一首；系统支持时可拖动进度条跳转。点击通知可返回应用。

- 播放或缓冲时通过 `mediaPlayback` 前台服务与唤醒锁维持后台播放；暂停时释放唤醒锁，保留媒体控制。
- 使用 Android MediaSession 媒体通知，不需要额外申请 Android 13 的普通通知权限。
- 从最近任务划掉应用会暂停播放并移除通知；不支持应用退出后独立播放。
- Android 系统媒体控制已实现；鸿蒙已增加 AVSession 桥接，待真机验收；尚未接入 iOS。

真机验收：播放后回到桌面并锁屏，检查播放是否持续、曲名/进度是否同步，以及播放/暂停、切歌、进度拖动和点击通知返回应用；最后划掉最近任务，确认播放与通知停止。不同厂商的省电策略仍需真机验证。

### Release 签名

未配置时，`flutter build apk --release` 会使用 debug 签名（仅自用）。上架或正式分发请：

1. 生成密钥（示例路径 `client/keystore/`，勿提交仓库）：

```bash
keytool -genkey -v -keystore client/keystore/upload-keystore.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload
```

2. 复制 `client/android/key.properties.example` 为 `client/android/key.properties`，填入密码与 `storeFile=../keystore/upload-keystore.jks`。

3. 构建：

```bash
flutter build apk --release
# 或
flutter build appbundle --release
```

### 国内构建加速

`android/gradle/wrapper/gradle-wrapper.properties` 已指向腾讯云 Gradle 镜像；`settings.gradle.kts` 与根 `build.gradle.kts` 对 Google Maven 等使用阿里云镜像作优先解析。海外网络若异常，可把 `distributionUrl` 改回 `https://services.gradle.org/distributions/gradle-9.3.1-all.zip`。

首次 Android 构建还会从 GitHub 拉取 `media_kit` 的 mpv 预编译包（`libmpv-android-audio-build` v1.1.8，四个 ABI 的 jar）。Gradle 阶段若在此超时，与镜像无关，需要能访问 GitHub 的代理/VPN，或手动下载后放入 Pub 缓存插件目录：

`%LOCALAPPDATA%\Pub\Cache\hosted\pub.dev\media_kit_libs_android_audio-<版本>\android\build\v1.1.8\`

文件名：`default-arm64-v8a.jar`、`default-armeabi-v7a.jar`、`default-x86_64.jar`、`default-x86.jar`（[Release 页](https://github.com/media-kit/libmpv-android-audio-build/releases/tag/v1.1.8)）。

**连本机服务时注意地址：**

| 场景 | 在客户端填写的服务器地址 |
|------|-------------------|
| Android 模拟器访问电脑上跑的服务 | `http://10.0.2.2:18473` |
| 真机 USB 调试，仍用 `127.0.0.1` | 先执行 `adb reverse tcp:18473 tcp:18473`，再保持 `http://127.0.0.1:18473` |
| 真机与电脑在同一局域网 | `http://<电脑局域网 IP>:18473` |

服务器地址在客户端设置中修改，不需要重新打包。修改已有连接后确认即可自动重新连接；当前播放和下载会停止，不会把旧请求或旧登录令牌转发给新服务器。连接失败后可在设置中重新确认地址重试。

Android 上游客身份没有 macOS/Linux 的硬件 ID，会在首次启动时生成并保存在本机偏好里（与桌面端「无硬件 ID 时 mint」一致）。

桌面端托盘与「关闭到托盘」仅在 Windows / Linux / macOS 生效；Android 不显示相关设置。

### 播放缓冲与缓存

用户下载的曲目在 macOS 上保存在 `~/Music/音乐库/`（应用名称为「音乐库」），其他平台保存在系统「音乐」目录下的 `音乐库/`，均保持与服务器相同的相对路径。如曾使用 `~/Music/music_client/`，其中的文件不会自动迁移，请手动移入新目录。**Android** 通过 MediaStore 写入公共音乐库（`Music/音乐库/…`，系统音乐 App 可见），需要 Android 10+。桌面端仍直接写入用户 Music 文件夹。在线播放时客户端使用 mpv 缓冲，并默认把**可预测的下一首**缓存到应用文档目录的 `music/.playback-cache/`（不占用「下载」列表）。后台缓存一次只下载一首。网络播放的缓冲余量达到 30 秒后才允许预取，降至 10 秒或实际进入缓冲/准备切歌时立即取消缓存连接；恢复安全余量并稳定 2 秒后再继续，避免反复启停。整首已缓冲完的短歌曲无需等待 30 秒余量。本地播放和暂停时不受远程缓冲水位限制；远程缓冲信息未知时保守暂停预取。随机播放暂不预取，单曲循环不通过「下一首」重复下载当前歌曲。公开构建统一使用 `PlaybackTuning.defaults`：128 MiB 播放缓冲、2 GiB 自动磁盘缓存、启用下一首预取、不额外下载当前播放歌曲，避免与在线播放争抢带宽。客户端不再读取 `.env` 播放参数；源码集成仍可向 `MusicApp` 或播放引擎传入自定义 `PlaybackTuning`。

缓存下载有连接、响应头和数据空闲超时；临时网络/服务错误最多尝试 3 次，仍失败则冷却 30 秒再尝试。半成品通过 URI、ETag 或 Last-Modified 校验后使用 Range/If-Range 续传；无校验信息的旧半成品从头下载，服务器忽略 Range 时覆盖而非拼接。未完成文件及其元数据不会进入播放缓存索引。预取完成会通过引擎串行队列更新非当前曲目的播放源，使自动下一首也能使用本地文件；与切歌同时完成时不会重开正在播放的歌曲。

每次新缓存写入前，会按文件的完整大小申请空间；不足时按最近使用时间淘汰未被引用的自动缓存，连同旧半成品及其校验侧文件清理。实际播放过的缓存会更新使用时间，每首最多每分钟写一次，不在每个进度回调中扫描目录。容量预算统计音频文件和半成品数据，小型校验侧文件不计入。

安全优先：本次应用运行期间交给播放队列的缓存都会保留至应用重启，防止旧引擎队列或在途切歌命令引用已删除文件。它们占满预算、文件大于预算或响应没有完整大小时，跳过预取并继续正常在线播放；不会删除用户主动下载或导入的歌曲。调低额度后，旧缓存只在后续空间申请时按需清理，不强制删除受保护文件。

磁盘缓存不能弥补首次播放时持续下载速度低于音频码率的问题。仅部分歌曲卡顿时，可先比较完整下载后的本地播放，并检查 VPN/TUN/代理链路；加大缓冲上限不代表已经下载了对应容量的数据。

### 导出播放诊断

「设置 → 导出播放诊断」可保存 JSON（Windows/Linux/macOS）；移动端暂复制 JSON 到剪贴板，便于粘贴反馈，不保证原生文件保存对话框。

诊断只在本机保存，不自动上传。记录匿名曲目序号、网络/本地来源、播放状态及位置、缓冲余量与起止时长、预取暂停/恢复、缓存请求耗时/字节数/平均速度/重试/HTTP 状态，以及播放器错误和输出设备变化事件。测速仅覆盖客户端后台缓存请求，不代表 mpv 在线播放连接的实时吞吐。原生错误只记录发生次数，不保存可能含敏感信息的原始错误文本或设备名称。

不记录歌曲名、完整 URL、账号 token、请求头或本地文件路径；上一轮记录导出时也重新按字段白名单过滤。应用文档目录的 `diagnostics/` 最多保留本轮和上一轮各 256 条、各 128 KiB 的记录，写入期间另有最多一份同大小临时文件。常规播放采样最多每 10 秒一次，状态变化及时记录，约 2 秒合并落盘；磁盘失败不会阻止播放。异常退出可能丢失最后尚未落盘的记录。

发生卡顿后尽快导出；若已恢复，仍可从有限历史记录判断是否发生过缓冲、错误或输出设备变化。导出包含时间戳和播放进度，请自行决定是否分享。

## GitHub Actions 自动发布 Android

工作流：`.github/workflows/android-release.yml`。推送 `v*` 标签后自动构建正式签名的 ABI 分包 APK（每台设备只需下载对应架构，避免通用包携带多份原生库），并上传至 GitHub Release；也支持手动构建，仅生成 Actions Artifact、不发布。Android 工作流不构建桌面安装包；Windows x64 由独立的 `windows-release.yml` 生成 Inno Setup `.exe` 和 SHA-256，同样支持版本标签发布或手动构建 Artifact。环境、安装行为、未签名限制及验收说明见 [Windows 安装包](windows/installer/README.md)。macOS 由 `macos-release.yml` 分别构建 Apple Silicon ARM64、Intel x64 的 DMG 和 SHA-256，支持相同的标签/手动触发方式；当前仅 ad-hoc 签名，无 Developer ID 和公证，详见 [macOS 打包说明](macos/RELEASE.md)。

### 1. 配置签名 Secrets

仓库 **Settings → Secrets and variables → Actions → Secrets → New repository secret**，添加：

| Secret | 内容 |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | JKS 密钥文件完整内容的单行 Base64 |
| `ANDROID_KEYSTORE_PASSWORD` | 密钥库密码（storePassword） |
| `ANDROID_KEY_ALIAS` | 密钥别名（keyAlias） |
| `ANDROID_KEY_PASSWORD` | 对应密钥密码（keyPassword） |

**已有正式签名必须沿用原密钥**；不要每次发布生成新密钥。如果尚无正式密钥，在 `client/` 下创建并离线备份（不要提交 Git）：

```bash
mkdir -p keystore
keytool -genkeypair -v -keystore keystore/release.jks -alias release \
  -keyalg RSA -keysize 2048 -validity 10000
```

在 `client/` 下把密钥转为单行 Base64，复制输出到 `ANDROID_KEYSTORE_BASE64`（不要把输出放进 Issue、日志或仓库）：

```bash
python3 -c "import base64; from pathlib import Path; print(base64.b64encode(Path('keystore/release.jks').read_bytes()).decode())"
```

缺少任何签名 Secret，构建会失败，不会退回 debug 签名。若现有安装包使用 debug 签名，而 CI 改用正式密钥，不能直接覆盖安装；需先备份本机数据，再卸载旧版并安装正式版，后续保持相同签名即可更新。

### 2. 配置公开构建变量（可选）

在同一页面 **Variables** 下添加：

- 官方 Android、Windows、macOS 和鸿蒙工作流均不生成或打包服务器配置。用户在设备上填写自己的服务器地址，不能在公开安装包中放置私人服务配置。
- `ANDROID_VERSION_CODE_BASE`：默认 `1000`，最终 versionCode 为此基数加工作流 `github.run_number`。首次配置须确保结果大于已分发版本；后续不要调低基数。每次重新运行同一次工作流的 versionCode 不变。

工作流将更新仓库设为当前 `github.repository`，Fork 构建不会误查原仓库。Flutter 固定为 `3.50.1`（当前开发版本），升级 Flutter 时同步修改工作流。

### 3. 提交代码并推送版本标签

先将待发布代码和工作流提交、推送，再打标签：

```bash
git tag v0.2.0
git push origin v0.2.0
```

标签必须为 `v主版本.次版本.修订版本`，例如 `v0.2.0`，不支持此流程发布预发布标签。构建直接采用标签对应版本，覆盖 pubspec 中的 build-name。不要重复使用已发布标签或在同一版本下反复替换安装包。

在仓库 **Actions → Android Release** 查看进度。成功后，Release 中会包含：

- `app-arm64-v8a-release.apk`：现代 ARM64 手机，通常应选此包。
- `app-armeabi-v7a-release.apk`：旧款 32 位 ARM 设备。
- `app-x86_64-release.apk`：x64 Android 模拟器或设备。
- 每个 APK 对应的 `.sha256`：供人工验证；客户端使用 GitHub API 返回的 digest（如提供）。

客户端更新会优先选择设备对应的 ABI。Actions Artifact ZIP 包含全部三份 APK，总大小不是单台设备的下载大小；构建 Summary 会列出每个 APK 的体积。分包保持原有 applicationId 和签名，Android 仍要求兼容架构及递增的 versionCode。

自动发布使用内置 `GITHUB_TOKEN`，只在发布 job 授予 `contents: write`，无需创建 PAT。仓库必须允许 Actions 运行；组织策略若禁止工作流写入，需要管理员放行。自动创建的 Release 为正式公开发布；如果同名 Release 已存在，工作流只上传附件，不会自动取消 Draft/Prerelease 状态。

### 手动试构建

先将工作流推送到默认分支，然后打开 **Actions → Android Release → Run workflow**，输入 `0.2.0` 等版本号。完成后在该次运行的 **Artifacts** 下载构建结果；外层 ZIP 仅用于下载归档，实际安装文件是内部 APK。手动运行不会自动发布 Release，客户端也不会从 Artifacts 检查更新。

## 客户端检查更新

在「设置 → 检查更新」手动查询 GitHub Releases，显示当前安装版本。发现更高的正式版本后，在应用内展示更新说明、匹配系统和 CPU 架构的安装包，点击「下载更新」显示进度，可取消和失败重试；下载完成后点击「安装更新」调用系统安装程序。下载会验证文件大小，以及 GitHub 返回的 SHA-256（如提供）。不会静默安装，也不会在启动时请求更新服务。

- **Android**：支持 APK 应用内下载和覆盖安装。首次可能进入「允许安装未知应用」设置，授权后返回再次点击「安装更新」。APK 的 applicationId 和签名必须与当前应用一致，versionCode 应递增；由系统最终验证签名和版本。用于自行分发，发布应用商店前需核查 `REQUEST_INSTALL_PACKAGES` 权限政策。
- **Windows**：下载 `.exe` / `.msi` 后打开系统安装器，必要时接受 UAC 提示并退出旧应用。
- **macOS**：下载 `.dmg` / `.pkg` 后由系统打开，仍需按安装器或磁盘映像提示完成替换；不直接修改沙盒外的应用。
- **Linux**：下载 `.deb` / `.rpm` 后通过 `xdg-open` 打开系统包安装器，需要桌面已配置对应关联。若同时上传同架构的 deb/rpm，因无法唯一选择将回退到发布页。
- 无合适或唯一安装包时，才提供发布页手动选择入口。暂不支持 ZIP/AppImage 解包自替换、跨重启断点续传或后台下载。

默认查询 `MorrisWare01/music-library`。Fork 或独立部署可在构建时指定：

```bash
flutter build apk --release --dart-define=UPDATE_GITHUB_REPOSITORY=owner/repository
```

发布要求：

- 在对应仓库创建非 Draft、非 Prerelease 的 GitHub Release，标签采用 `v0.2.0` / `0.2.0` 等语义化版本。
- 构建的应用版本需与标签一致，例如 `flutter build apk --release --build-name=0.2.0 --build-number=2`；上传各系统对应的安装包作为 Release 附件。
- Android 可上传 Flutter 默认的通用 `app-release.apk`，或 ABI 分包 `app-arm64-v8a-release.apk`、`app-armeabi-v7a-release.apk`、`app-x86_64-release.apk`，优先选择精确 ABI。
- 桌面安装包名称需包含系统和架构，例如 `music-windows-x64.exe`、`music-windows-arm64.msi`、`music-macos-arm64.dmg`、`music-macos-universal.dmg`、`music-linux-x64.deb`。同一系统/架构不要上传多个同优先级安装器；桌面未标明架构的包不会被自动选中。
- 比较使用版本号，不使用 build number；同版本重新打包不触发更新。预发布版本不会推送给用户。
- 需要能访问 GitHub API 和发布页面；无正式发布、网络异常或 API 限流时会提示，可稍后重试。

## 歌单搜索

歌单 Tab 一级页可搜索歌单名称和歌单内歌曲名，结果分为“歌单”和“歌曲”。范围包括普通歌单、“我喜欢的”、“已下载”及本地歌单，不查询整个媒体库。搜索不区分大小写，并忽略首尾空格。

歌曲结果显示所属歌单，点击歌曲会从该歌单对应位置开始播放，后续仍按原歌单顺序播放；同一首歌属于多个歌单时会分别展示，以便选择播放来源。点击右侧箭头可打开所属歌单。

列表页与各歌单详情分别保留搜索词；进入详情不会把列表搜索词带入歌曲筛选，返回后保留列表搜索结果。详情搜索框提示为“搜索当前歌单”，清除只作用于当前页面。

## 测试

在 `client/` 目录执行：

```bash
flutter analyze --no-pub
flutter test
flutter build apk --debug --no-pub
flutter build macos --debug --no-pub  # 仅 macOS 开发机
```

首次运行或依赖变更后先执行 `flutter pub get`。发布版本还需完成 [Release 验收清单](docs/architecture-and-release.md#release-验收清单)，不要将调试安装包当作已验收的发布包。