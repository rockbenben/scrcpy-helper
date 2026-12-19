# scrcpy 投屏助手

> 在 Windows 上本地投屏并操控安卓手机，还能录屏和传文件。

[![License: MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE) [![365 开源计划 #019](https://img.shields.io/badge/365%20%E5%BC%80%E6%BA%90%E8%AE%A1%E5%88%92-%23019-1f6feb)](https://github.com/rockbenben/365opensource)

**[⬇ 下载 Windows 版](https://github.com/rockbenben/scrcpy-helper/releases/latest)** · x64 · 已内置 scrcpy

<img src="assets/scrcpy-helper-hero.png" alt="scrcpy 投屏助手的主界面和手机当摄像头面板，主界面显示无边框和寻找手机入口" width="620">

用中文界面切换设备、调整清晰度和声音。解压后双击即可运行，无需管理员权限，手机无需 root 或安装 App。

## 支持范围

| 项目 | 要求 |
| --- | --- |
| 电脑 | Windows 10 / 11（x64），或 Windows 11 on Arm（x64 模拟） |
| 投屏与录屏 | Android 5.0+ |
| 传声音、无线配对、独立窗口 | Android 11+ |
| 手机当摄像头 | Android 12+ |
| 连接 | USB 数据线，或同一局域网内直连 |

## 能做什么

- **一台或多台手机投屏**。用电脑键鼠操作，在「设备管理」切换设备或点「全部投屏」。投屏和录屏会复用已核对的在线设备列表，监听不可用时自动重新查询。
- **调整投屏性能**。在「设置 > 性能」选低延迟、高清、流畅或低功耗预设，也能查询并指定手机视频编码器。开启「性能监控」后，主界面显示投屏的实际帧率、分辨率和电脑解码方式。
- **录制屏幕**。边投边录，或在后台保存视频。
- **单独打开一个 App**。用「独立窗口」在电脑上单独显示一个手机 App，手机主屏可继续使用。
- **手机当摄像头**。在电脑预览前置或后置画面，可调整方向和变焦。
- **文件管理**。浏览、上传或下载手机文件。
- **寻找手机**。让选中的在线设备响铃。

## 快速开始

1. 下载并完整解压 `scrcpy-helper-<版本>-windows.zip`，双击 `投屏助手-双击运行.bat`。
2. 手机上进入「设置 > 关于手机」，连续点 7 次「版本号」，再到「开发者选项」打开「USB 调试」。
3. 用支持数据传输的 USB 线连接手机，解锁并点「允许 USB 调试」，再在助手里点「开始投屏」。

换成无线时，先让手机和电脑接入同一个 Wi-Fi，再点「切到无线」，等无线画面出现再拔线。Android 11+ 也可以在手机的「无线调试」里打开「使用配对码配对设备」。在助手里点「用配对码连接」，填手机配对弹窗里的 IP 地址、端口和 6 位配对码。

在可控制手机的投屏窗口中，先点手机输入框，再按 **Ctrl+Shift+F8** 打开「快捷输入」，用 Windows 输入法打字并按回车发送。

想缩短首次出画面的等待时间，可在「设置 > 通用 > 快速启动」选择「预备投屏」或「预备录屏」（默认关闭）。回到主界面后，助手提前启动原版 scrcpy，按钮显示「已预备」后保留 20 秒。点击前不采集画面和声音。预备录屏需先指定保存目录。不满足条件时仍可正常点击启动。

## 已知限制

- Android 11 要先解锁手机，再开始投屏传声音。
- 应用分身在「独立窗口」里可能黑屏，可在手机主屏打开分身，再用「开始投屏」查看。

录屏、传文件和故障排查见 [随包使用说明](使用说明.txt)。使用问题和功能建议可提交到 [Issues](https://github.com/rockbenben/scrcpy-helper/issues)。

## 许可证

助手随包发布的三个文件采用 [MIT](LICENSE) 许可。官方 scrcpy win64 文件原样随包分发，附上游 Apache-2.0 许可。打包及发版步骤见 [贡献指南](CONTRIBUTING.md)，第三方组件与许可说明见 [第三方组件声明](THIRD-PARTY-NOTICES.md)。

## 关于 365 开源计划

[365 开源计划](https://github.com/rockbenben/365opensource) 的第 **#019** 个项目——一个人 + AI，一年 300+ 个开源项目。

[提交你的需求 →](https://365.aishort.top/) · [Discord](https://discord.gg/PZTQfJ4GjX) · [Telegram](https://t.me/aishort_top)
