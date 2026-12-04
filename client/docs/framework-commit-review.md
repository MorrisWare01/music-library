# 框架与状态迁移提交边界审查

## 已确认的处理决策

用户已明确：继续使用 `com.morrisware.music`，不重建分层提交，直接合并提交当前应用改动。接受该 applicationId 与旧 `com.musicagent.music_client` 属于不同 Android 应用的边界；不宣称存在跨包覆盖升级或自动数据迁移。

下文保留为决策前的依赖审查记录，不再将分层补丁作为本次提交前置条件。合并提交仍需排除密钥、本机配置、构建报告和无关工具配置；OpenHarmony 工程及工作流若纳入，仍不代表已完成对应工具链或真机验收。创建本地提交不等于推送或发布。

## 结论

**当前工作区不能通过“按目录暂存”直接生成独立的框架迁移提交。** 全工作区验证通过，不代表其中任意子集能独立编译。此次仅做 diff 与依赖审查，未创建候选提交，未对候选提交做隔离编译，未暂存或提交任何文件。

现有分组应作为职责划分，而不是机械的提交顺序。需要先选择“重建分层提交”或“合并有依赖的运行基线”。

## 必须先明确的发布问题

### Android 应用标识变化

`android/app/build.gradle.kts` 同时变更了：

```text
namespace:     com.musicagent.music_client → com.morrisware.music
applicationId: com.musicagent.music_client → com.morrisware.music
```

`namespace` 主要关联代码/资源命名；**applicationId 变化会被 Android 视为另一款应用**。即使证书相同，也不能通过新 APK 覆盖旧 applicationId 的安装，偏好设置、游客标识、账号会话与应用私有文件不会自动跨包迁移。

先前实机覆盖安装验证的范围仅为：设备上已安装的 `com.morrisware.music` 与新 Debug APK 签名一致、可覆盖安装。它不证明旧 `com.musicagent.music_client` 的升级或数据迁移成功。

发布前需要明确：

- 若要保留旧应用的覆盖升级路径：应评估保留原 applicationId，不能只凭源码目录迁移决定应用标识。
- 若确定发布为新应用：应明确并行安装和数据不自动迁移的限制；如需迁移，应另行设计导出/导入或服务端同步路径。
- 不自动改回 applicationId，也不卸载或清除设备上的任一应用。

此决策不属于 Riverpod/Dio 接入，不应藏在“框架重构”提交说明中。

## 当前不能按现有文件直接拆开的依赖

### 1. 网络 API 与首页调用必须成对调整

- HEAD 的 `lib/app.dart` 仍调用顶层 `fetchEntries`、`fetchCatalog`、`saveCatalog`、`openSession`、`registerAccount`、`closeSession`。
- 工作区的 `lib/api/library_client.dart` 已删除这些兼容函数，改为 `LibraryClient` + Provider。
- 只提交新的网络客户端、不提交首页或兼容适配，会导致 HEAD 的调用无法解析。

可选处理：先保留兼容函数、分步迁移后再删；或将所有调用方迁移作为同一原子提交审查。当前尚未重建这类过渡补丁。

### 2. 首页依赖的不只是框架状态

工作区 `lib/app.dart` 已直接引用新增的：

- 状态模块：catalog、library、search、settings、download、playback_state/coordinator。
- 界面：mobile_player、library_page、account_entry/dialog、settings_page、playback_progress_region、name_dialog、sleep_timer_controls。
- 歌单搜索：`domain/playlist_search.dart`。

不能仅暂存 Provider 目录和 `app.dart`，遗漏这些尚未跟踪的文件。新增组件的相应测试也应一起审核。

### 3. 设置页硬依赖更新功能

`widgets/settings_page.dart` 直接导入 `update/update_tile.dart` 并创建 `UpdateTile`，后者依赖更新服务/安装器及新增第三方依赖。

如果更新功能要单独后置提交，应先将更新区域改为组合注入，并由后续提交接入；否则需要把更新运行依赖纳入同一基线，不能只保留设置页的 import。

### 4. Dart 音频焦点有原生运行依赖

`engine/media_kit_engine.dart` 已接入 `engine/audio_focus.dart`，后者在 Android 上请求 `app.music/audio-focus`。该调用在缺少插件时返回失败，不应仅以 Dart 可编译就认定音频仍能播放。

对应实现位于新的 Android 播放插件和服务中，入口注册、Service 声明、前台服务权限、通知资源应成套审查。

新的 `com/morrisware/music/MainActivity.kt` 同时引用：

- `MusicDownloadPlugin`
- `AppUpdatePlugin`
- `MusicPlaybackPlugin`

不能只迁移入口或删除旧包目录，却遗漏这些实现及 AndroidManifest 资源依赖。若要先拆原生播放、后拆更新，应先重建入口/Manifest 的过渡版本。

### 5. 依赖与插件注册是共享文件

`pubspec.yaml` 不仅增加 Dio/Riverpod，还包含更新依赖和 media_kit 的固定 Git revision。lockfile 与各平台插件注册文件也相应变化。

不能把整份 pubspec 归到“框架提交”，却把对应原生依赖和插件注册丢在后续提交。media_kit 的 Git revision 还应与热重启、焦点和恢复相关测试一起审查。

## 推荐执行方式

### 优先：重建少量分层提交

在独立临时 worktree 或候选索引中构造提交，不覆盖当前工作区：

1. **基础客户端与状态模块**：Dio/Riverpod、Provider 生命周期、Repository 与独立 Controller；暂保留旧网络调用兼容接口，让旧首页继续工作。
2. **原生播放基线**：经确认的应用标识、原生媒体会话/焦点、入口和 Manifest，按需隔离更新注册；验证 Android 实际播放，而不仅是构建。
3. **首页与界面迁移**：接入已存在的状态模块和组件，删除旧网络兼容入口；更新区域通过明确组合边界后置。
4. **更新功能与自动发布**：更新 UI/服务、安装通道和权限、插件依赖、工作流。
5. **其他独立界面/资源/平台工具与验收文档**：按依赖合并或单独提交，不伪造未验收平台支持结论。

这是需要重建补丁的计划，不是已经可执行的 `git add` 文件清单。每步都须在只包含候选内容的环境中执行 pub get、analyze、test；涉及插件或原生入口的步骤还需目标平台构建。

### 替代：合并有依赖的运行基线

若不要求保留细粒度重构历史，可将现有耦合的 Dart/原生运行依赖合为一个明确的综合提交，将 CI、无关平台工具、图标和文档能安全分离的部分后置。提交名必须体现包含的实际功能，不能仅写“接入 Riverpod”。

该方式也仍需先明确 applicationId 变化，并对候选提交隔离验证；不能将整个工作区一键加入。

## 当前不会纳入框架提交的内容

- 签名密钥、`android/key.properties`、`.env`、token、日志及设备导出。
- `android/build/reports/` 等构建输出；是否停止跟踪应单独决定。
- `.agents/`、OpenHarmony 工程及其构建脚本，除非另行审查确认。
- 与框架迁移无关的应用图标与发布工作流，除非原子依赖要求合并。

## 放行条件

- [ ] 明确 Android 应用标识与旧版升级路径。
- [ ] 选择分层补丁或综合运行基线，不混用模糊的文件分组。
- [ ] 共享文件和新增文件依赖闭合，原生通道有对应实现。
- [ ] 在无其他未提交文件补齐的候选环境中验证编译、静态检查、测试。
- [ ] 复核候选 diff 不含配置凭据、生成报告及无关改动。
- [ ] 用户确认后再创建提交；推送和发布另行确认。
