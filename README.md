# TouchLink

把 iPhone 当成 Mac 的触控板，把 iPad 当成 Mac 的键盘。

打开 App 就自动连接：插着线走 USB，拔掉线自动切 Wi-Fi。Mac 端是一个常驻后台的小 App，装一次、开机自启，平时不占窗口也不占 Dock。

| iPhone | iPad |
| --- | --- |
| ![iPhone 触控板](docs/iphone-trackpad.png) | ![iPad 键盘](docs/ipad-keyboard.png) |

设备打开 App 后直接连上后台服务（不需要先打开 Mac 上的窗口）：

![自动连接](docs/auto-connect.png)

## 它能做什么

- 整块屏幕就是触控板，纯黑背景，没有多余 UI
- 单指移动/轻点/双击、单指长按拖动、双指轻点右键、双指滚动（带惯性）
- 三指拖移、四指上/下滑呼出调度中心、四指左右切换桌面、双指捏合缩放
- 指针有速度曲线，慢移精细、快滑更远，手感接近 MacBook 触控板
- 键盘按钮一键弹出/收起；弹出后键盘上方的黑色区域仍然可以滑动鼠标
- 用 iPad 原装键盘（Magic Keyboard）时，按键会以原始键码转发给 Mac，由 Mac 自己的输入法处理中文，候选窗显示在 Mac 屏幕上
- 左上角显示当前链路和实时延迟（USB 通常 1–2 ms，Wi-Fi 几毫秒）
- 触觉反馈：iPhone 点击有震动，两台设备都有跟随手指的圆点和点击波纹
- 锁定模式：右上角锁图标一键锁住，避免误触退出

## 它是怎么连的

```
iPhone / iPad                          Mac
┌──────────────────┐              ┌─────────────────────────┐
│ TouchLink.app    │  USB 优先    │ TouchLink.app (后台)     │
│  · 触控板 / 键盘  │ ◄──────────► │  · Python 桥接 + Bonjour │
│  · 配对与加密     │  Wi-Fi 回退  │  · CGEvent 注入输入       │
└──────────────────┘              └─────────────────────────┘
```

- **USB**：iOS 端在 `127.0.0.1:28766` 上监听，Mac 端通过 usbmuxd 把设备端口映射到本机，再走 TLS 连接。数据线即信任，首次连接自动配对。
- **Wi-Fi**：Mac 端用 Bonjour 广播 `_touchlink._tcp`，设备发现后建立 TLS 连接并固定证书；配对码只在首次连接时输入一次。
- 两条链路都关了 Nagle（`TCP_NODELAY`），事件逐条发送不缓冲。
- 输入注入在 Mac App 自己的进程里完成，所以「辅助功能」只需要授权给 TouchLink 一个 App。

项目里还保留了一个浏览器版（手机浏览器打开 `http://<Mac IP>:8765`，输入配对码即可）。它需要外置的 `native/` 输入助手，只作为备用方案。

## 目录结构

```
mobile/
  App/            iOS 界面、连接管理、触控板与键盘
  Shared/         手势与输入编码（可被测试直接编译）
  Mac/            macOS 菜单栏 App、输入注入、LaunchAgent
  UITests/        真机 UI 测试
  project.yml     XcodeGen 工程描述
server.py         HTTP / 网页版桥接
native_bridge.py  USB(usbmuxd) 与 Bonjour 服务
native/           外置输入助手（仅网页版使用）
web/              网页版触控板
tests/            Python + JavaScript 测试
```

## 环境要求

- macOS 13 或更高，Xcode 15+
- 工程用 XcodeGen 生成，仓库里也带了一份生成好的 `TouchLink.xcodeproj`，可以直接打开
- `brew install xcodegen`
- Python 3.9+（macOS 自带的 `/usr/bin/python3` 需要装过 Command Line Tools；也可以用 Homebrew 的 python3）
- iOS 16+ 的 iPhone / iPad

## 构建

```sh
# 生成 Xcode 工程
cd mobile && xcodegen generate

# Mac 端（产物在 build/Build/Products/Release/TouchLink.app）
make mac TEAM=<你的 Team ID>

# iPhone / iPad 端（签名后直接装到设备）
make ios DEVICE=<设备 UDID> TEAM=<你的 Team ID>

# 单元测试
make test
```

`TEAM` 就是 Xcode 账号里的 Team ID（Signing & Capabilities 里能看到）。免费 Apple ID 也能用，只是签名 7 天会过期，到期后重新运行一次 `make ios` 即可。

第一次运行 Mac 端时，系统会要求授予「辅助功能」权限：**系统设置 → 隐私与安全性 → 辅助功能 → TouchLink**。没有这个权限 App 能连上设备，但无法注入鼠标键盘。

## 使用

1. Mac 上双击 `TouchLink.app`，窗口里会显示一个 8 位配对码。之后再打开就只出现在菜单栏。
2. iPhone / iPad 打开 TouchLink，同一 Wi-Fi 下会列出这台 Mac；插线的话直接自动配对。
3. 首次纯 Wi-Fi 连接输入一次配对码。之后设备会记住这台 Mac。
4. 手机上滑动是移动指针，轻点是左键；iPad 上点右上角的键盘图标开始打字。

想彻底停掉后台服务：菜单栏图标 → 「退出并停止后台服务」。想重新显示窗口：再点一次 App 图标即可。

## 已知限制

- **Mac 端必须运行**。macOS 不开放从网络直接注入输入事件的接口，任何「手机控制 Mac」的方案都需要一个本机进程加上辅助功能授权，TouchLink 只是把它做得尽量无感。
- Mac 端目前调用系统的 Python 3 来跑桥接服务，所以**没装 Python 的 Mac 需要先装一个**（`brew install python@3.13` 或安装 Command Line Tools）。以后会把运行时打进 App。
- 免费 Apple ID 签名的 iOS App 有效期 7 天；付费开发者账号有效期一年。
- 系统级快捷键（切换 App、强制退出等）会被 iOS/macOS 自己拦掉，无法转发。
- 目前是自用状态，没有上架 App Store。

## 测试

```sh
python3 -m unittest discover -s tests -v   # 27 个用例
node --test tests/*.test.js                # 9 个用例
```

- Python 测试覆盖 HTTP 桥接、配对鉴权、TLS、事件校验和输入助手协议
- `test_mobile_core.py` / `test_mobile_network.py` 会编译 Swift 输入核心和真实网络客户端，验证手势编码、USB 优先级和自动配对
- `mobile_fixture.py` 是联调用的 Mac 替身，`TOUCHLINK_TEST_USB=real|late` 可以在真机上模拟 USB 切换
- UITests 需要真机解锁并连上 Mac，主要验证「自动连接 → 出现触控板 → 弹出键盘 → 输入文字」

## 安全与隐私

- 首次配对必须输入 Mac 上显示的配对码；配对后设备用 HMAC 证明身份，Wi-Fi 链路使用 TLS 并固定证书
- 服务只监听局域网和本机地址，会校验请求来源
- 没有账号、没有云端、没有统计上报，所有流量都在你的局域网内
- USB 链路只对物理连接且已信任的 Mac 生效

## License

[MIT](LICENSE)
