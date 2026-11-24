import SwiftUI
import UIKit

/// Two black, distraction-free modes:
/// - iPhone: a full-screen trackpad that controls the Mac immediately.
/// - iPad: a full-screen keyboard sink that types into the Mac.
/// Connection state is shown as a tiny status in the corner; pairing appears
/// only the first time a Mac is used.
struct RootView: View {
    @ObservedObject var manager: ConnectionManager
    @State private var showForget = false
    @State private var hintVisible = true

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if manager.needsPairing {
                PairingView(manager: manager)
            } else if isPad {
                KeyboardScreen(manager: manager, hintVisible: $hintVisible)
            } else {
                TrackpadScreen(manager: manager, hintVisible: $hintVisible)
            }
            overlay
        }
        .statusBarHidden(true)
        .preferredColorScheme(.dark)
        .onAppear {
            withAnimation(.easeIn(duration: 1.2).delay(5.5)) { hintVisible = false }
        }
        .confirmationDialog("忘记这台 Mac？", isPresented: $showForget) {
            Button("忘记这台 Mac", role: .destructive) { manager.forgetMac() }
            Button("取消", role: .cancel) {}
        }
    }

    private var overlay: some View {
        VStack {
            HStack(alignment: .top, spacing: 12) {
                StatusPill(manager: manager)
                Spacer()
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
        .allowsHitTesting(true)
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

private struct TrackpadScreen: View {
    @ObservedObject var manager: ConnectionManager
    @Binding var hintVisible: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TouchpadView { manager.sendInput($0) }
                .ignoresSafeArea()
            if hintVisible {
                VStack {
                    Spacer()
                    Text("单指移动 · 双指滚动 · 双指轻点右键 · 长按拖动")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.22))
                        .padding(.bottom, 26)
                        .allowsHitTesting(false)
                }
            }
        }
        .accessibilityIdentifier("trackpad-screen")
    }
}

private struct KeyboardScreen: View {
    @ObservedObject var manager: ConnectionManager
    @Binding var hintVisible: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            KeyboardView { manager.sendInput($0) }
                .ignoresSafeArea()
            if hintVisible {
                VStack {
                    Spacer()
                    Text("连接后直接用 iPad 键盘打字")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.22))
                        .padding(.bottom, 26)
                        .allowsHitTesting(false)
                }
            }
        }
        .accessibilityIdentifier("keyboard-screen")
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
