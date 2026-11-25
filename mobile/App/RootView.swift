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
        .preferredColorScheme(.dark)
        .onAppear {
            keyboard.apply()
            withAnimation(.easeIn(duration: 1.2).delay(6.0)) { hintVisible = false }
        }
        .confirmationDialog("忘记这台 Mac？", isPresented: $showForget) {
            Button("忘记这台 Mac", role: .destructive) { manager.forgetMac() }
            Button("取消", role: .cancel) {}
        }
    }

    private var overlay: some View {
        VStack {
            HStack(alignment: .top, spacing: 10) {
                StatusPill(manager: manager)
                Spacer()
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
            .padding(.horizontal, 16)
            .padding(.top, 4)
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
    @State private var keyboardHeight: CGFloat = 0

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var previewText: String {
        keyboard.composing.isEmpty ? keyboard.recent : keyboard.composing
    }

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
                         ? (isPad ? "键盘上方区域可滑动控制鼠标" : "键盘上方区域可滑动控制鼠标")
                         : (isPad ? "整块区域都是触控板 · 右上角键盘按钮可打字"
                                  : "整块区域都是触控板 · 右上角键盘按钮可打字"))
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
        .overlay(alignment: .bottom) {
            if keyboard.visible && !previewText.isEmpty {
                Text(previewText)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 11)
                    .background(Color(red: 0.10, green: 0.13, blue: 0.11).opacity(0.92), in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 0.5))
                    .padding(.horizontal, 40)
                    .padding(.bottom, keyboardHeight + 10)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("input-preview")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let screen = UIScreen.main.bounds
            let overlap = max(0, screen.maxY - frame.minY)
            withAnimation(.easeOut(duration: 0.18)) { keyboardHeight = overlap }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeOut(duration: 0.18)) { keyboardHeight = 0 }
        }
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
