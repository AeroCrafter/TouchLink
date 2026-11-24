import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI

final class MacBridge: ObservableObject {
    @Published var code = "--------"
    @Published var status = "正在启动…"
    @Published var log = ""
    @Published var permissionNeeded = false
    private var process: Process?
    private var buffer = ""
    private let queue = DispatchQueue(label: "io.github.aerocrafter.touchlink.mac.output")
    private let relay = InputRelay(port: 0)
    private var permissionTimer: Timer?

    init() {
        _ = relay.start()
        start()
        if #available(macOS 13.0, *) {
            try? SMAppService.mainApp.register()
        }
        // Ask once for Accessibility for the app itself. The helper inherits the
        // permission from the app that launched it on recent macOS versions.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TouchLink", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let trusted = AXIsProcessTrusted()
        try? "{\"trusted\": \(trusted)}".write(to: support.appendingPathComponent("app-status.json"),
                                              atomically: true, encoding: .utf8)
    }
    func start() {
        guard process == nil, let root = Bundle.main.resourceURL else { return }
        let executable = root.appendingPathComponent("server.py")
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-u", executable.path]
        var environment = ProcessInfo.processInfo.environment
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TouchLink", isDirectory: true)
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        environment["TOUCHLINK_DATA_DIR"] = support.path
        environment["TOUCHLINK_BUILD_DIR"] = support.appendingPathComponent("HelperBuild", isDirectory: true).path
        if let port = relayPort { environment["TOUCHLINK_INPUT_PORT"] = String(port) }
        process.environment = environment
        process.currentDirectoryURL = root
        process.standardOutput = output
        process.standardError = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            self?.queue.async {
                guard let self = self else { return }
                self.buffer += String(decoding: data, as: UTF8.self)
                while let newline = self.buffer.firstIndex(of: "\n") {
                    let line = String(self.buffer[..<newline])
                    self.buffer.removeSubrange(...newline)
                    self.consume(line)
                }
            }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                self?.process = nil
                self?.status = "服务已停止"
            }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            status = "启动失败：\(error.localizedDescription)"
        }
        DispatchQueue.main.async { [weak self] in self?.startPermissionPolling() }
    }

    private func startPermissionPolling() {
        guard permissionTimer == nil else { return }
        updatePermission()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.updatePermission()
        }
    }

    private func updatePermission() {
        let trusted = AXIsProcessTrusted()
        if permissionNeeded == trusted { permissionNeeded = !trusted }
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory,
                                                         in: .userDomainMask,
                                                         appropriateFor: nil, create: true) else { return }
        let directory = support.appendingPathComponent("TouchLink", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? "{\"trusted\": \(trusted)}".write(to: directory.appendingPathComponent("app-status.json"),
                                                atomically: true, encoding: .utf8)
    }
    private var relayPort: UInt16? {
        // InputRelay binds a random loopback port; read it back through a small
        // helper property because start() returns it synchronously.
        relay.boundPort
    }

    private func consume(_ line: String) {
        DispatchQueue.main.async {
            if let range = line.range(of: "配对码：") {
                self.code = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                self.status = "等待 iPhone 或 iPad 自动连接"
            }
            if line.contains("辅助功能已就绪") { self.permissionNeeded = false }
            if line.contains("需要辅助功能") || line.contains("请在系统设置 → 隐私与安全性 → 辅助功能") {
                self.permissionNeeded = true
            }
            if !line.isEmpty {
                self.log = (self.log + line + "\n").suffix(5000).description
            }
        }
    }
    func openPrivacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    func stop() {
        if let process = process, process.isRunning { process.terminate() }
    }
    deinit { stop() }
}

@main
struct TouchLinkMac: App {
    @StateObject private var bridge = MacBridge()
    var body: some Scene {
        WindowGroup {
            MacContent(bridge: bridge).frame(minWidth: 530, minHeight: 460)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in bridge.stop() }
        }
        .windowResizability(.contentMinSize)
    }
}

struct MacContent: View {
    @ObservedObject var bridge: MacBridge
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Image(systemName: "cursorarrow.rays").font(.title2).foregroundStyle(.green)
                Text("scroll.").font(.system(size: 27, weight: .bold, design: .rounded))
                Spacer()
                Label(bridge.status, systemImage: "circle.fill").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Text("你的 Mac，随手掌控。")
                .font(.system(size: 27, weight: .bold))
            Text("在 iPhone 或 iPad 上打开 TouchLink。Wi-Fi 与 USB 都会自动发现并连接。")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 9) {
                Text("首次配对码").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(bridge.code).font(.system(size: 34, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                Text("每台设备只需首次输入，之后自动重连。").font(.caption).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 15))
            if bridge.permissionNeeded {
                HStack {
                    Text("请允许 TouchLink Helper 使用辅助功能。 ").font(.caption)
                    Button("打开系统设置") { bridge.openPrivacy() }
                }
            }
            Spacer()
            HStack {
                Text("保持此窗口打开。USB 可用时会优先使用有线连接。")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if bridge.status == "服务已停止" { Button("重新启动") { bridge.start() } }
            }
        }.padding(30)
    }
}
