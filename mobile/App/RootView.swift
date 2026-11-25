import SwiftUI
import UIKit

/// Black, distraction-free remote control surface.
/// Both iPhone and iPad get a full-screen trackpad plus an optional keyboard:
/// the area above the software keyboard is always the trackpad, and the keyboard
/// button in the corner shows/hides typing.
struct RootView: View {
    @ObservedObject var manager: ConnectionManager
    @StateObject private var keyboard: KeyboardController
    @State private var showForget = false
    @State private var hintVisible = true
    @State private var locked = false

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    init(manager: ConnectionManager) {
        self.manager = manager
        let stored = UserDefaults.standard.object(forKey: "touchlink.keyboardVisible") as? Bool
        _keyboard = StateObject(wrappedValue: KeyboardController(
            visible: stored ?? (UIDevice.current.userInterfaceIdiom == .pad)))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if manager.needsPairing {
                PairingView(manager: manager)
            } else {
                ControlScreen(manager: manager, keyboard: keyboard, hintVisible: $hintVisible)
            }
            overlay
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: locked ? .all : [])
        .preferredColorScheme(.dark)
        .onAppear {
            keyboard.apply()
            withAnimation(.easeIn(duration: 1.2).delay(6.0)) { hintVisible = false }
        }
        .onChange(of: locked) { value in
            UIApplication.shared.isIdleTimerDisabled = value
            if value {
                keyboard.visible = false
                keyboard.apply()
            }
        }
        .confirmationDialog("忘记这台 Mac？", isPresented: $showForget) {
            Button("忘记这台 Mac", role: .destructive) { manager.forgetMac() }
            Button("取消", role: .cancel) {}
        }
    }

    private var overlay: some View {
        VStack {
            HStack(alignment: .top, spacing: 10) {
                if !locked { StatusPill(manager: manager) }
                Spacer()
                if !locked {
                    Button { keyboard.toggle() } label: {
                        Image(systemName: keyboard.visible ? "keyboard.chevron.compact.down" : "keyboard")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("keyboard-toggle")
                    .accessibilityLabel(keyboard.visible ? "收起键盘" : "显示键盘")
                    Button { showForget = true } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white.opacity(0.28))
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("menu")
                    .accessibilityLabel("配对选项")
                }
                Button {
                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                    withAnimation(.easeOut(duration: 0.15)) { locked.toggle() }
                } label: {
                    Image(systemName: locked ? "lock.fill" : "lock.open")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(locked ? Color(red: 0.59, green: 0.77, blue: 0.34) : .white.opacity(0.4))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("lock-button")
                .accessibilityLabel(locked ? "解锁" : "锁定触控板")
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            if locked {
                Text("已锁定 · 点右上角锁解锁")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.25))
                    .padding(.top, 2)
            }
            Spacer()
        }
    }
}

private struct StatusPill: View {
    @ObservedObject var manager: ConnectionManager

    private var connected: Bool { manager.connection != .none }
    private var detail: String {
        guard connected else { return manager.message }
        let transport = manager.connection == .usb ? "USB" : "Wi-Fi"
        if let latency = manager.latency { return "\(transport) · \(latency) ms" }
        return transport
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(connected ? Color(red: 0.59, green: 0.77, blue: 0.34) : Color.white.opacity(0.25))
                .frame(width: 6, height: 6)
            Text(detail)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(connected ? 0.55 : 0.35))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.06), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("connection-status")
        .accessibilityLabel(detail)
    }
}

private struct ControlScreen: View {
    @ObservedObject var manager: ConnectionManager
    @ObservedObject var keyboard: KeyboardController
    @Binding var hintVisible: Bool
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            // Invisible typing sink first: the trackpad above it receives every
            // touch, while the keyboard still has keyboard focus.
            KeyboardView(controller: keyboard) { manager.sendInput($0) }
                .ignoresSafeArea()
            TouchpadView { manager.sendInput($0) }
                .ignoresSafeArea()
            if hintVisible {
                VStack {
                    Spacer().frame(height: 62)
                    Text(keyboard.visible
                         ? "键盘上方可滑动鼠标 · 三指拖动 / 四指切换桌面"
                         : "整块区域都是触控板 · 三指拖动 · 四指切换桌面")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.22))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
        .onAppear { keyboard.apply() }
    }
}

private struct PairingView: View {
    @ObservedObject var manager: ConnectionManager
    @State private var code = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            VStack(spacing: 8) {
                Text("连接 Mac")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                Text("输入 Mac 上显示的 8 位配对码")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.45))
            }
            HStack(spacing: 10) {
                TextField("", text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .focused($focused)
                    .accessibilityIdentifier("pairing-code")
                    .font(.system(size: 26, weight: .semibold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .tint(Color(red: 0.59, green: 0.77, blue: 0.34))
                    .frame(width: 200)
                    .padding(.vertical, 14)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    .onChange(of: code) { value in
                        let filtered = String(value.filter(\.isNumber).prefix(8))
                        if filtered != value { code = filtered }
                    }
                Button(action: { manager.pair(code: code) }) {
                    Text("配对")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                        .background(Color(red: 0.59, green: 0.77, blue: 0.34), in: RoundedRectangle(cornerRadius: 14))
                }
                .accessibilityIdentifier("pair-button")
                .disabled(code.count != 8)
                .opacity(code.count == 8 ? 1 : 0.4)
            }
            if !manager.message.isEmpty {
                Text(manager.message)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.4))
            }
            Spacer()
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { focused = true }
        }
    }
}
