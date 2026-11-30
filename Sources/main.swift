import AppKit
import Foundation

// CLI dispatch mode: `ChromeSplit --cmd <toggle|on|snap|off|restore|ratio:0.40|status>`
let args = CommandLine.arguments
if let idx = args.firstIndex(of: "--cmd") {
    let cmd = (idx + 1 < args.count) ? args[idx + 1] : "toggle"

    let selfPID = ProcessInfo.processInfo.processIdentifier
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: ChromeSplitConstants.bundleID)
        .filter { $0.processIdentifier != selfPID }
    if running.isEmpty {
        let appURL = URL(fileURLWithPath: NSHomeDirectory() + "/Applications/ChromeSplit.app")
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        let sem = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: appURL, configuration: cfg) { _, _ in
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 2.0)
        Thread.sleep(forTimeInterval: 0.45)
    }

    if cmd == "status" {
        DistributedNotificationCenter.default().postNotificationName(
            ChromeSplitConstants.commandNotification,
            object: "status",
            userInfo: nil,
            deliverImmediately: true
        )
        Thread.sleep(forTimeInterval: 0.12)
        if let text = try? String(contentsOfFile: ChromeSplitConstants.statusFilePath, encoding: .utf8) {
            print(text)
        } else {
            print("{\"error\":\"status_unavailable\"}")
        }
        exit(0)
    }

    DistributedNotificationCenter.default().postNotificationName(
        ChromeSplitConstants.commandNotification,
        object: cmd,
        userInfo: nil,
        deliverImmediately: true
    )
    Thread.sleep(forTimeInterval: 0.08)
    exit(0)
}

// Single-instance guard for GUI daemon launch
let existing = NSRunningApplication.runningApplications(withBundleIdentifier: ChromeSplitConstants.bundleID)
    .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
if !existing.isEmpty {
    DistributedNotificationCenter.default().postNotificationName(
        ChromeSplitConstants.commandNotification,
        object: "toggle",
        userInfo: nil,
        deliverImmediately: true
    )
    Thread.sleep(forTimeInterval: 0.08)
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
