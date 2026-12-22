# 参与开发

欢迎通过 [Issues](https://github.com/rockbenben/scrcpy-helper/issues) 提交问题或需求，也欢迎 PR。报告使用问题时，请附 Windows 和 Android 版本、连接方式、复现步骤及「查看原因」或投屏日志里的相关报错。

## 本地运行

1. 获取仓库，在 [scrcpy 官方 Releases](https://github.com/Genymobile/scrcpy/releases) 下载与 [release.yml](.github/workflows/release.yml) 中 `SCRCPY_VERSION` 一致的官方 win64 ZIP，在 Windows 上解压到独立目录。
2. 将仓库里的 `scrcpy-helper.ps1`、`投屏助手-双击运行.bat` 和 `使用说明.txt` 复制到该目录，与 `scrcpy.exe` 和 `adb.exe` 放在一起。
3. 普通双击 `投屏助手-双击运行.bat`。按 [使用说明第一节](使用说明.txt) 连接手机。修改脚本后，关闭测试实例并重新复制脚本再启动。

脚本、界面文案和 Git 的工作约定见 [AGENTS.md](AGENTS.md)。修改布局或文案时，用启动器检查受影响的窗体和操作路径。布局变更同时检查 Windows 的 100% 和较高 DPI 缩放，确认控件、字号和提示显示完整。

## 本地验证

在仓库根目录执行脚本语法检查。没有输出表示解析通过。

```powershell
$tokens = $null
$errors = $null
[System.Management.Automation.Language.Parser]::ParseFile(
    (Resolve-Path .\scrcpy-helper.ps1), [ref]$tokens, [ref]$errors
) | Out-Null
$errors | ForEach-Object { $_.Message }
```

[CI](.github/workflows/ci.yml) 在 Windows PowerShell 5.1 与 PowerShell 7 中解析脚本并运行回归。它还检查主脚本的 UTF-8 BOM、发行文件清单，以及受检文件在 Git 中的 LF 行尾。本地回归无需连接真实手机，也无需安装外部测试框架。实际界面、手机和驱动的行为按改动范围通过实机验证。

文件管理回归用模拟 ADB、临时文件和本地 PowerShell 子进程验证合并、逐项覆盖、链接路径、传输和关窗取消。负向用例检查取消是否被误判为命令超时，故障注入用例检查回归能否发现取消或清理失效及残留进程。运行统一入口即可执行整组检查。

```powershell
powershell -NoProfile -File tests/run-file-manager-regression.ps1
pwsh -NoProfile -File tests/run-file-manager-regression.ps1
```

各独立功能回归也可用这两个宿主分别运行。例如 `powershell -NoProfile -File tests/usb-wireless-mirror.ps1`。完整执行清单以 CI 为准。

| 范围 | 测试脚本 |
| --- | --- |
| 设备监听、启动回退、会话状态 | [device-feed](tests/device-feed.ps1)、[prepared-cast](tests/prepared-cast.ps1) |
| 有线切无线、设备状态、自动重连排除 | [usb-wireless-mirror](tests/usb-wireless-mirror.ps1)、[device-query-status](tests/device-query-status.ps1)、[auto-connect-exclusion](tests/auto-connect-exclusion.ps1) |
| 独立窗口、参数解析、摄像头重连与变焦 | [independent-window](tests/independent-window.ps1)、[scrcpy-arguments](tests/scrcpy-arguments.ps1)、[camera-reconnect-zoom](tests/camera-reconnect-zoom.ps1) |
| 对话框、主窗口还原、设置与退出断连 | [ui-dialogs](tests/ui-dialogs.ps1)、[main-window-restore](tests/main-window-restore.ps1)、[settings-persistence](tests/settings-persistence.ps1)、[exit-disconnect](tests/exit-disconnect.ps1) |

## 打包发行版

### 上游版本与包内容

当前打包使用的上游版本以 [release.yml](.github/workflows/release.yml) 中的 `SCRCPY_VERSION` 为准。助手目前要求 scrcpy **5.1+**（依赖 `--vd-name`、附带 DPI/类型/名称的新版 `--list-displays` 输出，以及 `--flex-display`、`--keep-active`、VP8 / VP9、`--ignore-video-encoder-constraints`、`--hwdec` 等参数），「原生桌面」另需 scrcpy **5.2+**（`--vd-desktop-mode`）和 Android 17 及以上。打包请使用 5.2 或更高版本。

常规升级上游版本时，只需修改 [release.yml](.github/workflows/release.yml) 的 `SCRCPY_VERSION`，确认本地运行与回归通过，并在对应发版说明中记录所含 scrcpy 版本及主要变化；仅当助手的最低版本要求或上游组件与目录结构变化时，再同步更新本节或 [第三方组件声明](THIRD-PARTY-NOTICES.md)。

项目发布一个 Windows x64 ZIP。上游也提供 Windows ARM64 ZIP，项目当前的发版流程使用 win64 包。包根目录放助手的三个文件和官方 win64 包的全部文件。上游文件逐字节原样保留，包括 Apache-2.0 的 `LICENSE.txt`。助手文件适用仓库根目录的 MIT 许可证，发行 ZIP 中的助手文件以这三个为限。 [第三方组件与许可证](THIRD-PARTY-NOTICES.md)

### 发布与补发

1. 在目标提交准备发版说明 `.github/release-notes/<标签>.md`。没有手写说明时，工作流会根据提交记录生成正文。
2. 发版标签必须使用 `v主版本.次版本.修订号` 格式，例如 `v1.6.3`。推送标签会触发 [Release 工作流](.github/workflows/release.yml)。工作流解析标签提交，在同一提交上预检，打包时将标签版本号注入 `scrcpy-helper.ps1` 副本（源码保持 `'dev'`，发版无需改脚本），按上游 SHA-256 校验官方包，再核对转发文件与条目数量。
3. 确认 Release 包含 `scrcpy-helper-<版本>-windows.zip` 和 `SHA256SUMS.txt`，ZIP 有 GitHub 构建来源证明。推送版本标签会将该版本设为最新版，工作流会校验 `releases/latest` 的指向。
4. 补发已有标签时，在 Actions 手动运行 `Release` 并填写符合上述格式的标签。只有需要将它设为最新版时才勾选 `promote_latest`。

如需在本地组包，按「本地运行」准备目录，保留所有上游文件，将目录内文件压到 ZIP 根目录。工作流使用 .NET 的 ZIP API 保留中文文件名。
