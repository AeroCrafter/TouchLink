import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI

final class MacBridge: ObservableObject {
    static let shared = MacBridge()
    @Published var code = "--------"
    @Published var status = "正在启动…"
    @Published var log = ""
    @Published var permissionNeeded = false
    private var process: Process?
    private var buffer = ""
    private let queue = DispatchQueue(label: "io.github.aerocrafter.touchlink.mac.output")
    private let relay = InputRelay(port: 0)
    private var permissionTimer: Timer?
    private var activity: NSObjectProtocol?

    static let showWindowNotification = Notification.Name("io.github.aerocrafter.touchlink.showWindow")

    init() {
        let bundleID = Bundle.main.bundleIdentifier ?? "io.github.aerocrafter.touchlink.mac"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if !others.isEmpty {
            // Only one background service (and one input relay) may run. A second
            // launch just asks the existing instance to show its window.
            if !CommandLine.arguments.contains("--background") {
                DistributedNotificationCenter.default().post(name: Self.showWindowNotification, object: nil)
                usleep(300_000)
            }
            exit(0)
        }
        _ = relay.start()
        // Keep the Mac reachable for iPhone/iPad input even when idle; the user
        // can stop the service to allow normal sleep again.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "TouchLink remote input service")
        // Older builds registered the app as a login item through SMAppService;
        // the LaunchAgent below replaces it with restartable background service.
        try? SMAppService.mainApp.unregister()
        BackgroundAgent.install()
        cleanLegacyHelper()
        start()
        // Ask once for Accessibility for the app itself. Without it the app can
        // still connect to devices, but cannot inject mouse/keyboard events.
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

    /// The in-app relay replaced the old standalone helper. Remove its bundle so
    /// Spotlight/Launchpad does not show a second TouchLink.
    private func cleanLegacyHelper() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TouchLink", isDirectory: true)
        try? FileManager.default.removeItem(at: support.appendingPathComponent("HelperBuild", isDirectory: true))
    }

    /// Remove leftover servers or Bonjour advertisers from a crashed/killed
    /// previous instance so only one service is visible to devices.
    private func cleanStaleProcesses() {
        let serverPath = (Bundle.main.resourceURL?.path ?? "") + "/server.py"
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid=,ppid=,command="]
        let pipe = Pipe()
        task.standardOutput = pipe
        guard (try? task.run()) != nil else { return }
        // Read the full output before waiting; ps output is larger than a pipe
        // buffer and waiting first would deadlock the launch path.
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        let myPID = ProcessInfo.processInfo.processIdentifier
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = pid_t(fields[0]), let parent = Int(fields[1]),
                  pid != myPID, parent == 1 else { continue }
            let command = String(fields[2])
            let stale = command.hasPrefix("/usr/bin/dns-sd -R TouchLink-")
                || command.contains(serverPath)
            if stale { kill(pid, SIGKILL) }
        }
    }

    func start() {
        guard process == nil, let root = Bundle.main.resourceURL else { return }
        cleanStaleProcesses()
        let executable = root.appendingPathComponent("server.py")
        let process = Process()
        let output = Pipe()
        let python = Self.pythonExecutable()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-u", executable.path]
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

    private static func pythonExecutable() -> String {
        let candidates = ["/usr/local/bin/python3", "/opt/homebrew/bin/python3",
                          "/Library/Frameworks/Python.framework/Versions/3.13/bin/python3",
                          "/usr/bin/python3"]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return "/usr/bin/python3"
    }

    func restart() {
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.start()
        }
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
        if let activity = activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }
    deinit { stop() }
}

/// Shared window-opening hook so the app delegate (Dock reopen) can restore the
/// SwiftUI window without going through the view hierarchy.
final class AppState: ObservableObject {
    static let shared = AppState()
    var openWindow: ((String) -> Void)?
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var signalSources: [DispatchSourceSignal] = []

    private func setupSignalHandling() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupSignalHandling()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(showMainWindow), name: MacBridge.showWindowNotification, object: nil)
        if CommandLine.arguments.contains("--background") {
            NSApp.setActivationPolicy(.accessory)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                for window in NSApp.windows {
                    window.orderOut(nil)
                }
            }
        }
    }

    @objc func showMainWindow() {
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { $0.canBecomeKey || $0.canBecomeMain }) {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MacBridge.shared.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                AppState.shared.openWindow?("main")
            }
        }
        return true
    }
}

@main
struct TouchLinkMac: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var bridge = MacBridge.shared
    var body: some Scene {
        WindowGroup(id: "main") {
            MacContent(bridge: bridge)
                .frame(minWidth: 520, minHeight: 440)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    bridge.stop()
                }
        }
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MenuBarContent(bridge: bridge)
        } label: {
            Image(systemName: bridge.permissionNeeded ? "exclamationmark.triangle.fill" : "cursorarrow.rays")
        }
    }
}

struct MenuBarContent: View {
    @ObservedObject var bridge: MacBridge
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(bridge.status)
        if bridge.code != "--------" {
            Text("配对码：\(bridge.code)")
        }
        if bridge.permissionNeeded {
            Text("需要辅助功能权限")
            Button("打开辅助功能设置…") { bridge.openPrivacy() }
        }
        Divider()
        Button("打开窗口") {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main")
        }
        Button("重新启动服务") { bridge.restart() }
        Divider()
        Button("退出并停止后台服务") {
            bridge.stop()
            BackgroundAgent.uninstall()
            NSApp.terminate(nil)
        }
    }
}

struct MacContent: View {
    @ObservedObject var bridge: MacBridge
    @Environment(\.openWindow) private var openWindow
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
            Text("App 会自动在后台运行：iPhone / iPad 打开 App 即连接，无需手动打开这个窗口。")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 9) {
                Text("配对新设备时使用的配对码").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(bridge.code).font(.system(size: 34, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                Text("已配对过的设备无需输入，打开手机 App 即自动连接。").font(.caption).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 15))
            if bridge.permissionNeeded {
                HStack {
                    Text("请在 系统设置 → 隐私与安全性 → 辅助功能 中允许 TouchLink。").font(.caption)
                    Button("打开系统设置") { bridge.openPrivacy() }
                }
            }
            Spacer()
            HStack {
                Text("关闭此窗口后服务仍在后台运行；菜单栏图标可重新打开。")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if bridge.status == "服务已停止" { Button("重新启动") { bridge.restart() } }
            }
        }.padding(30)
        .onAppear {
            AppState.shared.openWindow = { identifier in openWindow(id: identifier) }
        }
    }
}
