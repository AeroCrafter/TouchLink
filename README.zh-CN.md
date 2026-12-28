# TouchLink

在沙发上用 iPhone 控制 Mac 的光标，或用 iPad 和妙控键盘输入文字。插线用 USB，拔线后可切到同一网络上的 Wi-Fi。

[在线体验手势](https://aerocrafter.github.io/TouchLink/) · [English](README.md) · [反馈问题](https://github.com/AeroCrafter/TouchLink/issues)

网页体验只控制演示区的圆点，不需要配对，也不会向 Mac 发送输入。完整功能需要在自己的设备上构建并安装。当前发布页提供源码，没有可直接安装的 iOS 包。

## 安装环境自查

在仓库根目录运行 `python3 skills/touchlink-setup/scripts/check.py`，或让支持技能的助手使用 [touchlink-setup](skills/touchlink-setup/SKILL.md)。检查不读取配对码或设备列表。

## 第一次使用

1. 在 Mac 上安装 Xcode 和 Python 3，打开仓库里的 `mobile/TouchLink.xcodeproj`。所需系统为 macOS 13 及以上、iOS 或 iPadOS 16 及以上。
2. 在 Xcode 里为两个应用目标设置自己的签名团队。选 TouchLinkMac 和 My Mac，点运行。按提示给 TouchLink 辅助功能权限。
3. 连接并信任 iPhone 或 iPad，选择 TouchLink 和对应真机，点运行。按需允许本地网络访问。
4. USB 连接可自动配对。同一 Wi-Fi 下首次配对需输入 Mac 上显示的八位配对码。

| 操作 | 手势 |
| --- | --- |
| 移动和点按 | 单指滑动、轻点 |
| 右键和滚动 | 双指轻点、双指滑动 |
| 拖动 | 按住后滑动，或三指拖动 |
| 切换桌面 | 四指左右滑动 |
| 打字 | 点右上角键盘按钮 |

如果连上但光标不动，检查 Mac 的系统设置 → 隐私与安全性 → 辅助功能。要彻底停用，请在 Mac 菜单栏退出应用并停止后台服务。

报告问题时请写明系统版本、USB 或 Wi-Fi、使用的手势和预期结果。请隐去配对码和设备标识。构建方式、测试及限制见[英文说明](README.md#build)。
