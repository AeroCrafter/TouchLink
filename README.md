# TouchLink

用 iPhone / iPad 当 Mac 的触控板和键盘。设备打开 App 后自动连接，优先走 USB 线，没有线时走 Wi-Fi，输入链路保持最低延迟。Mac 端是一个后台 App（装一次、开机自动运行）；iPhone / iPad 端是同一个 App，两边都是「全屏纯黑触控板 + 可开关的键盘」：

- **整块黑屏都是触控板**：单指滑动移动鼠标，键盘弹出时，键盘上方的黑色区域依然是触控板，可以边打字边滑鼠标。
- **右上角键盘按钮**：一键收起/弹出键盘。收起后整块屏幕都是触控板；用 iPad 原装键盘（Magic Keyboard）时收起屏幕键盘后仍然可以继续打字。

| iPhone：全黑触控板（USB · 2 ms） | iPad：全黑键盘（USB · 1 ms） |
| --- | --- |
| ![iPhone trackpad](docs/iphone-trackpad.png) | ![iPad keyboard](docs/ipad-keyboard.png) |

打开手机 App 即自动连接（Mac 端在后台运行，无需打开任何窗口）：

![Auto connect](docs/auto-connect.png)

## 安装

> **Mac 端只需安装一次，以后不需要手动打开。** App 会注册为登录项并在后台常驻（菜单栏出现一个光标小图标）；iPhone/iPad 打开 App 即自动连接。只有想改配对码/查看状态/主动退出时才需要打开窗口。运行期间会阻止 Mac 空转睡眠，保证随时可连。

### Mac 端

1. 将本仓库 `mobile/project.yml` 生成的 **TouchLink.app** 放入“应用程序”文件夹（开发时可用 Xcode 打开 `mobile/TouchLink.xcodeproj`，选择 `TouchLinkMac` scheme 运行）。
2. 首次打开时，在 **系统设置 → 隐私与安全性 → 辅助功能** 中允许 **TouchLink**（只需这一项，App 内置输入服务，不再有单独的 Helper）。没有这个权限，App 能连接但无法控制鼠标键盘。授权后窗口或菜单栏会显示"已就绪"。
3. 窗口中会显示 8 位配对码。配对一次即可，之后 App 在后台自动运行，iPhone / iPad 打开就自动连接。菜单栏图标里可以「打开窗口」「重新启动服务」「退出并停止后台服务」。

> 也可以继续用浏览器方案：双击 `启动 TouchLink.command`，手机浏览器打开终端显示的地址并输入配对码（浏览器方案仍使用外置的 TouchLink Helper，仅用于兼容旧模式）。

### iPhone / iPad 端

用 Xcode 打开 `mobile/TouchLink.xcodeproj`，选择 `TouchLink` scheme 和你的真机，签名团队选自己的 Apple ID 后运行；或者用命令行：

```sh
cd mobile && xcodegen generate
xcodebuild -project TouchLink.xcodeproj -scheme TouchLink \
  -destination 'id=<设备 UDID>' -derivedDataPath /tmp/TouchLink-build \
  DEVELOPMENT_TEAM=<团队 ID> CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates build
xcrun devicectl device install app --device <设备 UDID> \
  /tmp/TouchLink-build/Build/Products/Debug-iphoneos/TouchLink.app
```

1. 先让 Mac 端处于运行状态。
2. **用数据线连接时首次免配对码**：App 检测到 USB 通道后会自动完成首次配对（物理连接即信任）。纯 Wi-Fi 首次连接才需要输入 Mac 窗口上的 8 位配对码。
3. 配对信息保存在钥匙串和 Mac 的配对文件里，以后同一台设备自动重连。Mac 端 App 已注册为登录项，开机后会自动就绪。
4. 用 USB 线连接时会自动优先走有线（实测往返 1–2 ms）；拔线或没有线时自动回退 Wi-Fi。iOS 设备需要解锁并信任这台 Mac。

免费 Apple ID 签名的 App 有效期为 7 天，到期后用 Xcode 重新运行一次即可；付费开发者账号签名的有效期更长。

## 操作

**iPhone / iPad 通用**

- 单指滑动：移动鼠标；单指点按：左键；连续轻点两次：双击
- 双指轻点：右键；双指滑动：滚动（带惯性滑行）
- 单指长按后滑动：拖动；松手结束
- **三指拖动**：三根手指按住滑动 = 等同于 Mac 的「三指拖移」（无需在 Mac 改设置）
- **四指滑动**：四指上/下滑 = 调度中心 / 显示所有窗口；四指左/右滑 = 切换桌面
- **双指捏合**：缩放（向大多数 App 发送 ⌘+ / ⌘-）
- **触控反馈**：手指按在触控板上会出现跟随圆点并淡出，轻点有扩散波纹；iPhone 还有点击震动（iPad 无马达，用视觉反馈）
- **手感**：指针带速度加速（慢移精细、快滑更远），双指滚动带惯性
- **锁定模式**：右上角锁图标一键锁定，只保留解锁按钮，避免误触退出；解锁后正常使用 iPad 手势
- 右上角键盘按钮：显示/收起键盘（键盘弹出时上方黑色区域仍可当触控板）
- **中文输入走 Mac 输入法**：用 iPad 硬件键盘（Magic Keyboard）时，App 会把真实按键码发送到 Mac，由 **Mac 自己的输入法**在 Mac 屏幕上显示候选并上屏；屏幕键盘请切到英文(ABC)，也能让 Mac 输入法处理。用 iPad 拼音键盘直接打字时则会把上屏文字发送到 Mac（无 Mac 候选窗）
- 键盘输入支持方向键、删除键、回车，以及常见 ⌘ / Control 快捷键
- 指针会被限制在真实显示器范围内，因此 **Mac 的触发角（Hot Corners）可以正常触发**；实测右上角「显示桌面」已能通过手机滑动触发
- 左上角小胶囊显示连接状态、USB / Wi-Fi 和实时延迟；“···”可忘记这台 Mac
- 系统保留的部分快捷键（如切换 App）无法转交；开始打字前请先在 Mac 上选中目标窗口

## 为什么电脑上必须有一份后台程序？

macOS 没有对第三方开放"从网络接收输入并控制鼠标键盘"的接口；系统自带的屏幕共享/通用控制也不满足"手机当触控板、iPad 当键盘"的用法。所以必须在 Mac 上运行一个很小的接收端来注入鼠标键盘事件。这个接收端就是本 App，它已经做成：装一次、开机自动启动、平时完全在后台（无窗口），你只需要打开手机/iPad 的 App。完全零安装的纯手机方案在 macOS 上无法实现。

## 删除多余 App

早期版本和自动化测试可能留下重复图标：

- Mac 上的 **TouchLink Helper**（旧版输入服务）已被移除，现在只保留 **TouchLink.app**；输入服务运行在 App 自身进程内。
- iPhone/iPad 上的 **TouchLinkUITests-Runner**（自动化测试工具）已被卸载，现在每台设备只有一个 **TouchLink**。

## 连接与延迟

- **USB**：iPhone / iPad 用数据线连接 Mac，并已在 Mac 上启用开发者信任。App 通过系统 USB 通道与 Mac 建立 TCP 连接（无需开启个人热点），实测往返 1–2 ms；首次 USB 连接自动配对。
- **Wi-Fi**：Mac 与设备接入同一网络，iOS App 用 Bonjour 自动发现 Mac，TLS 证书固定后建立持久加密连接。
- 服务端关闭 Nagle（`TCP_NODELAY`），事件逐条立即发送、不批量缓冲，因此触控和按键即时响应。
- 连接状态会显示在 iPhone 左上角；传输优先级为 USB > Wi-Fi，断线自动重连。
- Mac 端后台服务会阻止空闲系统睡眠；合盖或关机后需要先唤醒/开机。
- 服务崩溃或被结束后，LaunchAgent 会在数秒内自动重启它；重启后设备无需重新配对。

## 开发验证

```sh
python3 -m unittest discover -s tests -v
node --test tests/*.test.js
```

- Python 测试覆盖网络桥接、配对认证、加密、事件校验、输入助手协议。
- `tests/test_mobile_core.py` 和 `tests/test_mobile_network.py` 会编译 iPhone / iPad 的 Swift 输入核心与真实网络客户端，验证手势、传输优先级和自动配对。
- `tests/mobile_fixture.py` 是联调用的 Mac 端替身；设置 `TOUCHLINK_TEST_USB=real` 或 `late` 可在真机上模拟 USB 优先切换。
- 真机 UI 测试（iPhone / iPad）需要在 Mac 旁解锁设备后运行。

## 安全

- 首次配对必须输入 Mac 窗口上的配对码；配对后设备用 HMAC 证明重连，Wi-Fi 链路使用 TLS 并固定证书。
- Mac 端只接受局域网 / 本机连接，HTTP 网页接口与原生桥接均校验来源。
- App 需要 iOS 前台运行（系统限制后台常驻网络连接）。
- USB 链路只在物理连接已信任的设备之间建立。
