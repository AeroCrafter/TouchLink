import Foundation

/// Installs a user LaunchAgent that keeps TouchLink running in the background
/// from login, so iPhone/iPad can connect without the user opening the Mac app.
enum BackgroundAgent {
    static let label = "io.github.aerocrafter.touchlink.agent"

    static func supportDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TouchLink", isDirectory: true)
    }

    static func install() {
        let support = supportDirectory()
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let appExecutable = Bundle.main.executablePath ?? "\(Bundle.main.bundlePath)/Contents/MacOS/TouchLink"
        let logURL = support.appendingPathComponent("agent.log")
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [appExecutable, "--background"],
            "RunAtLoad": true,
            // Always keep a service instance alive. A duplicate launch exits
            // immediately (single-instance guard); launchd then retries every
            // few seconds, which automatically takes over once the other
            // instance quits.
            "KeepAlive": true,
            "LimitLoadToSessionType": "Aqua",
            "StandardOutPath": logURL.path,
            "StandardErrorPath": logURL.path,
        ]
        let plistURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
        try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        // Remove the previous shell-loop agent so only one mechanism is active.
        let oldScript = support.appendingPathComponent("agent.sh")
        try? FileManager.default.removeItem(at: oldScript)
        let uid = getuid()
        let desired = plist as NSDictionary
        if let existing = NSDictionary(contentsOf: plistURL), existing.isEqual(desired),
           run(["/bin/launchctl", "print", "gui/\(uid)/\(label)"]) == 0 {
            // Already installed by this version: never bootout our own job from
            // inside the very process launchd started.
            return
        }
        desired.write(to: plistURL, atomically: true)
        _ = run(["/bin/launchctl", "bootout", "gui/\(uid)/\(label)"])
        usleep(400_000)
        var loaded = false
        for _ in 0..<3 {
            let status = run(["/bin/launchctl", "bootstrap", "gui/\(uid)", plistURL.path])
            _ = run(["/bin/launchctl", "enable", "gui/\(uid)/\(label)"])
            let check = run(["/bin/launchctl", "print", "gui/\(uid)/\(label)"])
            if status == 0 && check == 0 { loaded = true; break }
            usleep(500_000)
        }
        let installLogURL = support.appendingPathComponent("agent-install.log")
        let message = "\(Date()): agent loaded=\(loaded)\n"
        if let handle = try? FileHandle(forWritingTo: installLogURL) {
            handle.seekToEndOfFile()
            handle.write(message.data(using: .utf8) ?? Data())
            try? handle.close()
        } else {
            try? message.write(to: installLogURL, atomically: true, encoding: .utf8)
        }
    }

    static func uninstall() {
        let uid = getuid()
        let plistURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
        _ = run(["/bin/launchctl", "bootout", "gui/\(uid)/\(label)"])
        try? FileManager.default.removeItem(at: plistURL)
    }

    @discardableResult
    private static func run(_ arguments: [String]) -> Int32 {
        guard let executable = arguments.first else { return -1 }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(arguments.dropFirst())
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }
}
