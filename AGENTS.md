# 仓库协作约定

这是面向 Windows 的全中文 scrcpy 图形助手。功能和界面文案集中在 `scrcpy-helper.ps1`，用户从 `投屏助手-双击运行.bat` 启动。开发、回归和打包步骤见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 项目边界

- 保持单文件 PowerShell + WinForms，兼容启动器使用的 Windows PowerShell 5.1。维持解压即用和普通用户权限，不引入安装器、编译产物或额外运行库。
- 手机通过 USB 或局域网直连。保持无需 root、无需安装手机端 App、无遥测、无联网上报、无开机自启。注册表写入限于 HKCU 下用于任务栏和通知显示的 AUMID。
- 界面和 README 使用中文。仓库只跟踪助手源码和配套文件，scrcpy 二进制随 Release 分发。版本基线和许可证约定见 [打包发行版](CONTRIBUTING.md#打包发行版)。

## 实现约束

- **布局与 DPI**。用 96 DPI 的固定坐标和磅值字号，进程保持 System-Aware。窗体在 Load 时用 `Set-DpiScale` 读取 `GetDpiForWindow`，再用 `Control.Scale` 缩放。PowerShell 宿主没有应用自己的 app.config，保持手动缩放，不启用 `AutoScaleMode=Dpi`、Per-Monitor 感知或自动布局。
- **参数与数组**。在调用处用 `@(...)` 接收可能只有一项的参数列表，避免 PowerShell 展开成标量后把参数拼成一个字符串，参见 `Get-MirrorArgs`。启动进程时使用正确加引号的命令行字符串，`Start-Process` 的参数数组无法保护值中的空格。
- **共享状态**。事件闭包通过捕获的哈希表共享可变状态，参见 `$script:mainFlow`、`$script:reconnectState`。闭包内直接写 `$script:` 变量会落在闭包模块作用域。
- **主流程与后台任务**。主功能经 `Invoke-MainFlow` 处理防重入、忙态和收尾。短命令走有超时的 `Invoke-ShortCommand` / `Invoke-Hidden`。耗时探测、连接和扫描走后台 runspace 队列，参见 `Start-UiTask`、`Wait-UiTask`、`Start-DeviceScan`。保留取消路径，只在 UI 线程操作控件。
- **设备状态**。`Get-DeviceList` 只返回 `state=device` 的设备。区分 `offline` / `unauthorized` 时用 `Get-AdbDeviceState`。
- **原生调用**。Win32 API 优先沿用 Reflection.Emit，例如 `Native.ShellEmit`。使用 `Add-Type` / `csc` 编译时须捕获权限或策略导致的失败，并提供原生回退，参见 `Get-FmSaveRoot`。
- **注释**。说明实现的原因，用函数名或控件名定位相关代码。

## 界面与文档

界面改动时同轮检查脚本内的按钮、提示和弹窗，以及 [README.md](README.md)、[使用说明.txt](使用说明.txt) 与受影响的截图。各处引用的界面名称和同一行为的描述须一致。数字框用「0=不限制」或「0=用默认」等实际含义，文本框可用「不填=…」。说明书用中文数字分节，脚本引用写「第一节」等。现有帮助弹窗引用第一节的 USB 调试步骤。

## 验证与提交

- 动手前先看 `git status`、`git diff` 和 `git diff --cached`。保留他人的修改与暂存，仅提交本次改动。设置、损坏备份、错误日志和本地预览或计划文件不入库。
- 交付前做语法自检和与改动相关的回归、实机检查，核对文案和最终 diff。命令见 [本地验证](CONTRIBUTING.md#本地验证)。脚本改动进入远端后，检查 `ci.yml` 通过。若发布版本，核对 Release 资产及预期的 `releases/latest`。
- 文件有改动时做一个本地提交，标题用单行英文 Conventional Commit，无 AI 署名。只在用户明确要求时推送、打标签或发布。报告实际验证范围及推送状态。
