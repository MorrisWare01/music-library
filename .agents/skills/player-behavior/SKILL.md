---
name: player-behavior
description: 音乐播放器的音频焦点、中断恢复、耳机断开、后台播放、系统媒体控件及播放状态规范。修改播放引擎、Android 服务、音量、队列切换或系统会话时使用，并按测试清单验证，避免混音、误恢复和后台断播。
---

# 播放器处理规范

## 工作流程

1. 先阅读本文件，再检查当前实现和未提交改动，不覆盖已有工作。
2. 修改前明确用户播放意图、实际播放状态和系统许可的区别。
3. 按下述行为矩阵实现，播放相关变更必须经过引擎的串行命令队列。
4. 执行自动测试；平台行为必须补真机验证。报告中分清已通过、未验证和构建受阻，不以单元测试替代系统验证。
5. 新增平台或变更产品策略时同步更新本 skill，不把设计目标描述成已实现能力。

## 行为矩阵

| 事件 | 必须执行 | 恢复规则 |
| --- | --- | --- |
| 用户点击播放 | 先获得音频焦点，再发声；失败保持不播放 | 不循环抢焦点 |
| 其他 App 永久抢占焦点 | 暂停、取消自动恢复、释放焦点 | 仅用户明确播放后重新申请 |
| 通话等临时抢占焦点 | 记录中断前播放意图并暂停 | 收到 gain 且恢复资格仍有效才恢复 |
| 短暂可 duck 中断 | 临时降低实际输出音量 | gain 后还原最新用户音量 |
| 用户主动暂停/停止 | 暂停，取消自动恢复并释放焦点 | 迟到的 gain 不能恢复 |
| 有线耳机拔出/蓝牙输出断开导致 noisy | 暂停，取消自动恢复并释放焦点 | 不因重新连接自动播放，避免外放 |
| 锁屏/进入后台 | 继续播放 | 不把页面生命周期当作播放中断 |
| 清空队列/正常播放结束 | 停止，释放焦点与后台资源 | 不自动重新抢占 |
| 销毁播放器/Flutter engine | 取消监听、释放焦点和原生资源 | 不因迟到事件重建播放器或服务 |

系统可能不授予通话后的恢复机会，以焦点事件为准；不要为此申请读取电话状态权限。不是“检测到任何声音就暂停”，普通提示音的处理取决于系统焦点策略。

## 状态与并发不变量

- 分开维护：用户音量、临时 duck 系数、播放意图、实际 playing、是否正在 open、是否因系统中断暂停、自动恢复资格。
- 连续 transientLoss 不能覆盖第一次记录的恢复资格。
- 原本暂停时出现 transientLoss → gain 不得开始播放。
- 用户手动暂停、永久失焦、noisy、清空队列、打开失败均应取消恢复资格。
- 不因 gain 无条件执行 play；永久失焦后迟到的 gain 不能让自动切歌复活。
- 队列改变后不能恢复到错误歌曲；若中断期间更换上下文，应取消旧恢复资格或显式绑定恢复目标。
- open、play、pause、skip、自动完成和焦点事件必须串行，避免旧回调覆盖新意图。
- 自动下一首、单曲循环、手动下一首等所有发声路径均须经过焦点检查，不能只保护主播放按钮。
- duck 只影响实际输出，不能改持久化音量；duck 期间调节音量，恢复到新值，不是旧值。
- 异常与销毁须清理恢复意图、焦点和 loading，不能永久卡在准备播放。

## Android 平台要求

- 原生只保留一个 AudioManager 焦点所有者；确认播放依赖未重复申请焦点。
- 使用 USAGE_MEDIA、CONTENT_TYPE_MUSIC、AUDIOFOCUS_GAIN；API 26+ 使用 AudioFocusRequest。
- 主线程接收焦点回调，通过平台通道通知 Dart，由引擎统一改变播放和音量。
- 自行 duck 时须保证系统不同时自动 duck，避免双重衰减；核对 setWillPauseWhenDucked 对回调的影响。
- 使用 ACTION_AUDIO_BECOMING_NOISY 处理输出路由中断，按系统版本动态注册并及时注销；不要假定所有蓝牙连接广播等价于音频输出断开。
- API 35+ 请求音频焦点前应用必须在前台或拥有符合要求的前台服务。锁屏点击播放也要满足这一前置条件。
- MediaSession/播放通知不等于音频焦点管理；通知授权也不等于焦点许可。
- mediaPlayback 前台服务、通知、WakeLock 分开维护：暂停立即释放 WakeLock，但不要立即销毁媒体会话或清空通知。现有前台服务暂停后保留最多 5 分钟的宽限期，便于其他 App 停止后手动继续；到期退出前台并保留普通媒体通知，其可见性仍由系统管理。不为原本空闲的服务仅凭暂停状态重新启动前台。
- 永久失焦后其他 App 停止通常不会再收到 gain；不能依赖 gain 来重建通知，更不能用自动播放来恢复通知。Android/OEM 可能折叠或重排暂停媒体卡片，不能保证本应用始终排在首位。
- 切歌时 mpv 可能先发 playing=false，再发 completed=true；open 返回也可能早于 playing=true。不能把这些短暂间隙当作用户暂停，反复退出前台、释放 WakeLock 或清空媒体会话。
- 焦点申请失败时不能遗留永久前台“准备播放”通知。

## 其他平台

- 桌面端通常允许多个应用混音，不默认套用 Android 的互斥行为，不轮询其他进程是否发声。
- 当前仓库没有 iOS 目标。未来新增时应另接 AVAudioSession、interruption、route change；先明确 playback category 和恢复条件，不能宣称 Android 实现已覆盖 iOS。
- macOS 媒体控件与后台能力独立维护，不未经验证声称覆盖所有通话/路由中断。
- 鸿蒙通过 `client/ohos/entry/src/main/ets/session/MusicSessionPlugin.ets` 接入 AVSession，同步引擎快照，并将系统控制回传 Dart 串行队列；不能直接在原生回调里控制 mpv。空队列及销毁释放会话，暂停保留会话。已接入 `audioPlayback` 后台长时任务（权限 `KEEP_BACKGROUND_RUNNING`）：由引擎 intent-aware `keepAlive` 驱动，播放/缓冲/跨曲保持，暂停释放任务但保留 AVSession，清空及销毁释放所有资源。使用 UIAbility context，先激活/同步 AVSession 再申请；异步申请/释放与销毁串行，系统确认后才改变任务标记，失败返回平台异常便于重试。尚未接入鸿蒙音频焦点通道，不另建 AudioRenderer 重复争抢 mpv 的焦点。后台任务代码及模拟测试不能替代真机验收或保证中断恢复。真机需验证控制中心/锁屏的标题、进度、播放暂停、上下首、跳转、后台跨曲、暂停后系统恢复及清空/退出后的任务和卡片释放。

## 项目定位

- `client/lib/engine/media_kit_engine.dart`：串行播放命令、焦点事件、临时音量和队列推进。
- `client/lib/engine/audio_focus.dart`：Android 平台通道适配；非 Android 默认不互斥。
- `client/android/app/src/main/kotlin/com/morrisware/music/MusicAudioFocus.kt`：原生焦点、noisy receiver。
- 同目录 `MusicPlaybackPlugin.kt`、`MusicPlaybackService.kt`：通道、前台服务、MediaSession、通知和 WakeLock。
- `client/lib/session/system_playback_session.dart`：将引擎快照同步到系统媒体控件；不是音频焦点所有者。
- `client/test/media_kit_engine_session_test.dart`：焦点策略和切歌会话连续性回归。

## 验证清单

自动测试（仓库根目录）：

```bash
cd client
flutter test test/media_kit_engine_session_test.dart test/playback_session_test.dart
flutter analyze lib/engine/audio_focus.dart lib/engine/media_kit_engine.dart
flutter build apk --debug
```

至少覆盖：焦点拒绝不发声；所有自动播放入口受保护；临时中断只恢复原本播放的音乐；重复临时中断；手动暂停取消恢复；永久失焦/noisy 后 gain 不恢复；duck 中调整音量；切歌期间不清会话；打开失败退出 loading；清空队列释放资源。

真机（至少覆盖 API 26+ 与 API 35+，有条件再测旧系统）：

- 本应用 ↔ 其他音乐/视频 App 互相切换，检查不混音、不自动抢回；其他 App 停止后，本应用暂停控件在宽限期内仍可手动继续。另测超过 5 分钟、手动划掉卡片及厂商后台回收策略。
- 来电/接听/挂断，以及通话期间主动暂停，检查恢复资格。
- 导航播报，检查降音量与最新用户音量还原。
- 拔出有线耳机、断开当前蓝牙音频输出，不突然外放、不因重连恢复。
- 锁屏播放/暂停/切歌，后台连续跨多首歌曲，检查通知和系统播放状态。
- 焦点拒绝、后台启动限制、打开失败、划掉任务及销毁后无残留焦点/监听/常驻通知。

当前验证基线：Dart 回归覆盖焦点策略；Android 通话、厂商蓝牙路由、锁屏焦点和服务限制仍须真机验收。构建成功也不能替代这些检查。
