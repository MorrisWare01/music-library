# Windows x64 安装包

## GitHub Actions

`.github/workflows/windows-release.yml` 使用 GitHub 托管的 `windows-2022`（x64），无需自托管 Runner。工具链为 Flutter 3.50.1、Python 3.12、Visual Studio 2022 C++ 工具链、Windows SDK 和 Inno Setup 6。前四项使用 Runner/Actions 提供的环境，Inno Setup 通过 Chocolatey 安装；不固定其补丁版本，必要时结合实际运行结果固定。

官方构建不生成或打包服务器配置，地址由用户首次启动时填写，后续保存在本机。不需要新增签名 Secrets；当前输出未做 Authenticode 签名，Windows/SmartScreen 可能提示未知发布者。

- 推送新的 `vX.Y.Z` 标签：构建、测试安装/卸载，再上传到该标签的 GitHub Release；可与 Android 发布共享同一个 Release，两边都处理并发创建。
- 手动 **Windows Release**：填写 `X.Y.Z`，只上传 Actions Artifact，不创建或修改 Release。
- 新增工作流不会追溯响应已推送的 `v0.2.0`，不要移动或强推旧标签。可以在新工作流合入默认分支后手动验证，或随下一个版本标签发布。

产物：

```text
music-windows-x64-X.Y.Z-setup.exe
music-windows-x64-X.Y.Z-setup.exe.sha256
```

文件名符合客户端 Windows x64 更新匹配规则。构建号为 `1000 + GITHUB_RUN_NUMBER`，四段 Windows 版本每段须在 0–65535 内；脚本在构建前校验。不输出 ARM64 原生包、MSI 或单文件便携 exe。

## 安装行为

- 固定 AppId，默认安装到当前用户的 `%LOCALAPPDATA%\Programs\MusicLibrary`，不要求管理员权限。
- 包含完整 Flutter Release 目录、插件、mpv 和 Visual Studio x64 CRT 目录中的可再分发 DLL；执行 PE 架构校验，拒绝误装 x86/ARM64 库。
- 用户可以选择桌面快捷方式，默认创建开始菜单入口。交互式安装结束可以选择启动；静默安装不自动启动应用。
- 升级时使用 Inno Setup 的应用占用检测，不配置强制杀进程。若播放器在托盘继续运行，请先通过托盘退出，再更新，避免锁定 DLL。
- 卸载只删除安装程序管理的文件，不清除应用偏好、账号状态、文档目录中的缓存或用户主动下载的歌曲。当前不提供「卸载时清除数据」选项。
- 同用户、同安装范围和 AppId 的安装按覆盖升级处理；不承诺迁移此前手动解压的便携目录或跨用户/管理员安装。

## 本机打包

先构建 Flutter Release，再用 Python 3.11+ 和 Inno Setup 6 打包。不要使用只有 `music_client.exe` 的目录，Flutter 数据、mpv 和插件必须齐全。

```powershell
# 版本示例，按实际发布版本填写。无需预设服务器地址。
cd client
flutter pub get
flutter build windows --release --no-pub --build-name=0.2.1 --build-number=1001 `
  --dart-define=UPDATE_GITHUB_REPOSITORY=MorrisWare01/music-library
cd ..
python client/tool/build_windows_installer.py package `
  --version 0.2.1 --build-number 1001 `
  --runtime 'C:\path\to\VC\Redist\MSVC\VERSION\x64\Microsoft.VC143.CRT' `
  --compiler 'C:\Program Files (x86)\Inno Setup 6\ISCC.exe'
```

输出在仓库根目录已忽略的 `dist/windows/`。打包脚本只复制到临时目录，不向原 Release 目录写入运行库。

## 验证边界

CI 包含打包脚本单元测试、更新包识别测试、完整 bundle/运行库校验、静默安装后文件检查及卸载测试。它不等于 UI 能运行、音频输出正常或旧版升级数据无损。

发布前还需在干净 Windows x64 系统上验证：无需预装开发工具即可启动和播放；目录/登录/下载；托盘退出；从旧安装版更新且设置、歌单、下载不丢失；诊断导出；安装路径含空格和中文；卸载后用户音乐与偏好仍保留。未签名包的系统拦截提示不能用禁用系统安全功能作为发布解决方案。
