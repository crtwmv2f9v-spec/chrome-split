import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

private func chromeAXCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon = refcon else { return }
    let engine = Unmanaged<SplitEngine>.fromOpaque(refcon).takeUnretainedValue()
    let notifName = notification as String
    DispatchQueue.main.async {
        engine.handleChromeAXEvent(notification: notifName, element: element)
    }
}

private func activeAppAXCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon = refcon else { return }
    let engine = Unmanaged<SplitEngine>.fromOpaque(refcon).takeUnretainedValue()
    let notifName = notification as String
    DispatchQueue.main.async {
        engine.handleActiveAppAXEvent(notification: notifName, element: element)
    }
}

final class SplitEngine {
    static let shared = SplitEngine()

    private(set) var isActive: Bool = false {
        didSet {
            writeStatusFile()
            onStateChanged?()
        }
    }

    var onStateChanged: (() -> Void)?

    private let settings = SplitSettings.shared
    private var snapshots: [String: WindowSnapshot] = [:]
    private var lastRightBundleID: String?
    private var activeScreen: NSScreen?

    private var chromeObserver: AXObserver?
    private var chromeObservedPID: pid_t = 0
    private var activeAppObserver: AXObserver?
    private var activeAppObservedPID: pid_t = 0

    private var suppressChromeObserverUntil: Date = .distantPast
    private var suppressActivationSnapUntil: Date = .distantPast
    private var chromeResizeDebounceWork: DispatchWorkItem?

    private var workspaceObserversInstalled = false
    private var pendingCommandAfterTrust: String?
    private var trustPollTimer: Timer?
    private var trustPollDeadline: Date = .distantPast

    private init() {
        installWorkspaceObservers()
        writeStatusFile()
    }

    // MARK: - Public Commands

    func handleCommand(_ raw: String) {
        let cmd = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch cmd {
        case "", "toggle":
            toggleSplitMode()
        case "on", "enable", "snap", "resnap":
            applyAndEnable(ratioOverride: nil, showHUD: true)
        case "off", "pause", "disable":
            disableAutoSnap(showHUD: true)
        case "restore", "undo":
            restoreAll(showHUD: true)
        case "status":
            writeStatusFile()
        case "auth":
            _ = ensureTrustedOrPrompt(pendingCommand: "on", openSettingsDirectly: true)
        default:
            if cmd.hasPrefix("ratio:") {
                let numStr = String(cmd.dropFirst("ratio:".count))
                if let val = Double(numStr) {
                    let ratio = val > 1.0 ? (val / 100.0) : val
                    setRatioAndApply(ratio)
                }
            } else if let pct = Double(cmd), pct >= 25, pct <= 75 {
                setRatioAndApply(pct / 100.0)
            } else {
                toggleSplitMode()
            }
        }
    }

    func toggleSplitMode() {
        if isActive {
            disableAutoSnap(showHUD: true)
        } else {
            applyAndEnable(ratioOverride: nil, showHUD: true)
        }
    }

    func setRatioAndApply(_ ratio: Double) {
        settings.splitRatio = ratio
        applyAndEnable(ratioOverride: ratio, showHUD: true)
    }

    func applyAndEnable(ratioOverride: Double? = nil, showHUD: Bool = true) {
        if let r = ratioOverride {
            settings.splitRatio = r
        }

        guard ensureTrustedOrPrompt(pendingCommand: "on") else {
            return
        }

        let previouslyFrontApp = NSWorkspace.shared.frontmostApplication
        let chromeApp = runningChrome()
        let chromeFrontWin = chromeApp.flatMap { WindowController.frontEligibleWindow(for: $0) }
        let screen = WindowController.targetScreen(chromeWindow: chromeFrontWin)
        activeScreen = screen

        let screenRect = WindowController.axVisibleFrame(for: screen)
        let leftWidth = (screenRect.width * CGFloat(settings.splitRatio)).rounded()
        let chromeTarget = CGRect(
            x: screenRect.minX,
            y: screenRect.minY,
            width: leftWidth,
            height: screenRect.height
        )

        suppressChromeObserverUntil = Date().addingTimeInterval(0.6)
        suppressActivationSnapUntil = Date().addingTimeInterval(0.6)

        var actualRightX = chromeTarget.maxX
        var chromeNeedsLaunch = false

        if let chromeApp = chromeApp {
            let chromeWins = WindowController.eligibleWindows(for: chromeApp, on: screen)
            if chromeWins.isEmpty {
                chromeNeedsLaunch = true
            } else {
                for (idx, win) in chromeWins.enumerated() {
                    recordSnapshotIfNeeded(app: chromeApp, window: win, index: idx)
                    WindowController.setFrame(win, to: chromeTarget)
                }
                if let settled = WindowController.getFrame(chromeWins[0]) {
                    actualRightX = max(chromeTarget.maxX, settled.maxX)
                }
            }
        } else {
            chromeNeedsLaunch = true
        }

        let rightRect = CGRect(
            x: actualRightX,
            y: screenRect.minY,
            width: max(320, screenRect.maxX - actualRightX),
            height: screenRect.height
        )

        // Snap all other open eligible regular apps on this screen to the right zone.
        var snappedApps: [NSRunningApplication] = []
        for app in NSWorkspace.shared.runningApplications {
            guard isSnapTargetApp(app) else { continue }
            if app.isHidden { continue }
            let wins = WindowController.eligibleWindows(for: app, on: screen)
            guard !wins.isEmpty else { continue }
            for (idx, win) in wins.enumerated() {
                recordSnapshotIfNeeded(app: app, window: win, index: idx)
                WindowController.setFrame(win, to: rightRect)
            }
            snappedApps.append(app)
        }

        // Choose which right-side app to surface beside Chrome.
        let rightFocusApp = chooseRightFocusApp(
            previouslyFront: previouslyFrontApp,
            snappedApps: snappedApps
        )
        if let bid = rightFocusApp?.bundleIdentifier {
            lastRightBundleID = bid
        }

        // Bring Chrome (left) and the working app (right) side-by-side to the front.
        if chromeNeedsLaunch {
            launchOrOpenChromeAndSnap(target: chromeTarget, rightFocusApp: rightFocusApp)
        } else if let chromeApp = chromeApp {
            let chromeWasFront = (previouslyFrontApp?.bundleIdentifier == ChromeSplitConstants.chromeBundleID)
            if chromeWasFront {
                if let rightApp = rightFocusApp {
                    rightApp.activate(options: [.activateIgnoringOtherApps])
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    chromeApp.activate(options: [.activateIgnoringOtherApps])
                }
            } else {
                chromeApp.activate(options: [.activateIgnoringOtherApps])
                if let rightApp = rightFocusApp {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                        rightApp.activate(options: [.activateIgnoringOtherApps])
                    }
                }
            }
        }

        isActive = true
        attachChromeObserverIfPossible()
        if let rightApp = rightFocusApp {
            attachActiveAppObserver(for: rightApp)
        }
        writeStatusFile()

        if showHUD {
            let pctLeft = Int((settings.splitRatio * 100.0).rounded())
            let pctRight = 100 - pctLeft
            HUDPanel.shared.show(
                message: "左 Chrome \(pctLeft)% ｜ 右自动贴靠 \(pctRight)% 已开启",
                symbol: "rectangle.split.2x1.fill"
            )
        }
    }

    func disableAutoSnap(showHUD: Bool = true) {
        isActive = false
        detachChromeObserver()
        detachActiveAppObserver()
        writeStatusFile()
        if showHUD {
            HUDPanel.shared.show(
                message: "自动贴靠已暂停（按 ⌃⌥R 还原原窗口）",
                symbol: "pause.circle.fill"
            )
        }
    }

    func restoreAll(showHUD: Bool = true) {
        guard ensureTrustedOrPrompt(pendingCommand: "restore") else {
            return
        }

        isActive = false
        detachChromeObserver()
        detachActiveAppObserver()

        suppressChromeObserverUntil = Date().addingTimeInterval(0.6)
        suppressActivationSnapUntil = Date().addingTimeInterval(0.6)

        var restoredCount = 0
        let allRunning = Dictionary(
            uniqueKeysWithValues: NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) }
        )

        for (_, snap) in snapshots {
            guard let app = allRunning[snap.pid], !app.isTerminated else { continue }
            let wins = WindowController.eligibleWindows(for: app)
            guard !wins.isEmpty else { continue }

            let targetWin: AXUIElement?
            if !snap.title.isEmpty,
               let matched = wins.first(where: { WindowController.getTitle($0) == snap.title }) {
                targetWin = matched
            } else if snap.windowIndex < wins.count {
                targetWin = wins[snap.windowIndex]
            } else {
                targetWin = wins.first
            }

            if let win = targetWin {
                WindowController.setFrame(win, to: snap.frame)
                restoredCount += 1
            }
        }

        snapshots.removeAll()
        writeStatusFile()

        if showHUD {
            if restoredCount > 0 {
                HUDPanel.shared.show(
                    message: "已还原分屏前窗口（\(restoredCount) 个）",
                    symbol: "arrow.uturn.backward.circle.fill"
                )
            } else {
                HUDPanel.shared.show(
                    message: "暂无可还原的窗口快照",
                    symbol: "arrow.uturn.backward.circle"
                )
            }
        }
    }

    // MARK: - Accessibility Trust Handling

    @discardableResult
    func ensureTrustedOrPrompt(pendingCommand: String? = nil, openSettingsDirectly: Bool = false) -> Bool {
        if WindowController.isTrusted(prompt: false) {
            return true
        }
        if let cmd = pendingCommand {
            pendingCommandAfterTrust = cmd
        }
        _ = WindowController.isTrusted(prompt: true)
        if openSettingsDirectly,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        HUDPanel.shared.show(
            message: "请先在「系统设置 → 辅助功能」勾选 ChromeSplit",
            symbol: "lock.shield.fill",
            duration: 2.5
        )
        startTrustPolling()
        return false
    }

    func startTrustPolling() {
        trustPollDeadline = Date().addingTimeInterval(300)
        if trustPollTimer != nil { return }
        trustPollTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if WindowController.isTrusted(prompt: false) {
                self.stopTrustPolling()
                self.writeStatusFile()
                self.onStateChanged?()
                if let pending = self.pendingCommandAfterTrust {
                    self.pendingCommandAfterTrust = nil
                    self.handleCommand(pending)
                } else {
                    HUDPanel.shared.show(
                        message: "辅助功能已授权 · 按 ⌃⌥L 开始分屏",
                        symbol: "checkmark.circle.fill"
                    )
                }
            } else if Date() > self.trustPollDeadline {
                self.stopTrustPolling()
            }
        }
    }

    private func stopTrustPolling() {
        trustPollTimer?.invalidate()
        trustPollTimer = nil
    }

    // MARK: - Workspace Observers (Event-Driven Auto-Snap)

    private func installWorkspaceObservers() {
        guard !workspaceObserversInstalled else { return }
        workspaceObserversInstalled = true
        let nc = NSWorkspace.shared.notificationCenter

        nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notif in
            guard let self = self,
                  let app = notif.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            self.handleAppActivated(app)
        }

        nc.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notif in
            guard let self = self,
                  let app = notif.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            self.handleAppLaunched(app)
        }

        nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notif in
            guard let self = self,
                  let app = notif.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            self.handleAppTerminated(app)
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, self.isActive, WindowController.isTrusted(prompt: false) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                guard self.isActive else { return }
                self.snapChromeToLeftZone()
                self.syncRightAppsToChromeEdge()
            }
        }
    }

    private func handleAppActivated(_ app: NSRunningApplication) {
        guard isActive else { return }
        guard Date() >= suppressActivationSnapUntil else { return }
        guard WindowController.isTrusted(prompt: false) else { return }

        if app.bundleIdentifier == ChromeSplitConstants.chromeBundleID {
            attachChromeObserverIfPossible()
            return
        }

        guard isSnapTargetApp(app) else { return }
        lastRightBundleID = app.bundleIdentifier
        attachActiveAppObserver(for: app)

        let snapped = snapAppToRightZone(app)
        if !snapped {
            // Handle Dock unminimize / lazy window creation animations (~300-450ms)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.40) { [weak self] in
                guard let self = self, self.isActive, !app.isTerminated else { return }
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                    _ = self.snapAppToRightZone(app)
                }
            }
        }
    }

    private func handleAppLaunched(_ app: NSRunningApplication) {
        guard isActive else { return }
        guard WindowController.isTrusted(prompt: false) else { return }

        if app.bundleIdentifier == ChromeSplitConstants.chromeBundleID {
            for delay in [0.6, 1.4] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self = self, self.isActive else { return }
                    self.attachChromeObserverIfPossible()
                    self.snapChromeToLeftZone()
                }
            }
            return
        }

        guard isSnapTargetApp(app) else { return }
        for delay in [0.45, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self, self.isActive, !app.isTerminated else { return }
                self.snapAppToRightZone(app)
            }
        }
    }

    private func handleAppTerminated(_ app: NSRunningApplication) {
        if app.processIdentifier == chromeObservedPID {
            detachChromeObserver()
        }
        if app.processIdentifier == activeAppObservedPID {
            detachActiveAppObserver()
        }
    }

    // MARK: - Live AXObserver Events

    fileprivate func handleChromeAXEvent(notification: String, element: AXUIElement) {
        guard isActive else { return }
        guard Date() >= suppressChromeObserverUntil else { return }

        if notification == (kAXWindowCreatedNotification as String) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self = self, self.isActive else { return }
                self.snapChromeToLeftZone()
            }
            return
        }

        guard settings.followChromeResize else { return }
        chromeResizeDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.syncRightAppsToChromeEdge()
        }
        chromeResizeDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    fileprivate func handleActiveAppAXEvent(notification: String, element: AXUIElement) {
        guard isActive else { return }
        guard notification == (kAXWindowCreatedNotification as String) else { return }
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier == activeAppObservedPID,
              isSnapTargetApp(front) else {
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self = self, self.isActive else { return }
            self.snapAppToRightZone(front)
        }
    }

    // MARK: - Snapping Primitives

    private func currentTargetScreen() -> NSScreen {
        if let chromeApp = runningChrome(),
           let cw = WindowController.frontEligibleWindow(for: chromeApp) {
            let s = WindowController.targetScreen(chromeWindow: cw)
            activeScreen = s
            return s
        }
        return activeScreen ?? NSScreen.main ?? NSScreen.screens.first!
    }

    private func currentRightZone(on screen: NSScreen) -> CGRect {
        let screenRect = WindowController.axVisibleFrame(for: screen)
        var rightX = screenRect.minX + (screenRect.width * CGFloat(settings.splitRatio)).rounded()

        if let chromeApp = runningChrome(),
           let chromeWin = WindowController.frontEligibleWindow(for: chromeApp, on: screen),
           let chromeFrame = WindowController.getFrame(chromeWin),
           WindowController.isChromeDockedLeft(chromeFrame, on: screenRect) {
            rightX = chromeFrame.maxX
        }

        let clampedRightX = min(max(rightX, screenRect.minX + 320), screenRect.maxX - 360)
        return CGRect(
            x: clampedRightX,
            y: screenRect.minY,
            width: screenRect.maxX - clampedRightX,
            height: screenRect.height
        )
    }

    private func snapChromeToLeftZone() {
        guard let chromeApp = runningChrome() else { return }
        let screen = currentTargetScreen()
        let screenRect = WindowController.axVisibleFrame(for: screen)
        let leftWidth = (screenRect.width * CGFloat(settings.splitRatio)).rounded()
        let chromeTarget = CGRect(
            x: screenRect.minX,
            y: screenRect.minY,
            width: leftWidth,
            height: screenRect.height
        )
        let wins = WindowController.eligibleWindows(for: chromeApp, on: screen)
        guard !wins.isEmpty else { return }
        suppressChromeObserverUntil = Date().addingTimeInterval(0.35)
        for (idx, win) in wins.enumerated() {
            recordSnapshotIfNeeded(app: chromeApp, window: win, index: idx)
            WindowController.setFrame(win, to: chromeTarget)
        }
        writeStatusFile()
    }

    @discardableResult
    private func snapAppToRightZone(_ app: NSRunningApplication) -> Bool {
        let screen = currentTargetScreen()
        let rightRect = currentRightZone(on: screen)
        let wins = WindowController.eligibleWindows(for: app, on: screen)
        guard !wins.isEmpty else { return false }

        if let frontWin = WindowController.frontEligibleWindow(for: app, on: screen) {
            let idx = wins.firstIndex(where: { CFEqual($0, frontWin) }) ?? 0
            recordSnapshotIfNeeded(app: app, window: frontWin, index: idx)
            WindowController.setFrame(frontWin, to: rightRect)
        }

        // Also keep any sibling standard windows of the same app on this screen flush right
        // if they currently intrude into Chrome's left zone.
        for (idx, win) in wins.enumerated() {
            if let f = WindowController.getFrame(win), f.minX < rightRect.minX - 6 {
                recordSnapshotIfNeeded(app: app, window: win, index: idx)
                WindowController.setFrame(win, to: rightRect)
            }
        }
        return true
    }

    private func syncRightAppsToChromeEdge() {
        guard isActive else { return }
        let screen = currentTargetScreen()
        let screenRect = WindowController.axVisibleFrame(for: screen)
        guard let chromeApp = runningChrome(),
              let chromeWin = WindowController.frontEligibleWindow(for: chromeApp, on: screen),
              let chromeFrame = WindowController.getFrame(chromeWin),
              WindowController.isChromeDockedLeft(chromeFrame, on: screenRect) else {
            return
        }

        let rightRect = CGRect(
            x: chromeFrame.maxX,
            y: screenRect.minY,
            width: max(320, screenRect.maxX - chromeFrame.maxX),
            height: screenRect.height
        )

        // Snap the last active right-side app plus any visible standard right apps cleanly to Chrome's new edge.
        for app in NSWorkspace.shared.runningApplications {
            guard isSnapTargetApp(app), !app.isHidden else { continue }
            let wins = WindowController.eligibleWindows(for: app, on: screen)
            guard !wins.isEmpty else { continue }
            for (idx, win) in wins.enumerated() {
                recordSnapshotIfNeeded(app: app, window: win, index: idx)
                WindowController.setFrame(win, to: rightRect)
            }
        }
        writeStatusFile()
    }

    private func launchOrOpenChromeAndSnap(target: CGRect, rightFocusApp: NSRunningApplication?) {
        let chromeURL = URL(fileURLWithPath: "/Applications/Google Chrome.app")
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: chromeURL, configuration: cfg) { [weak self] _, _ in
            guard let self = self else { return }
            for delay in [0.5, 1.1, 2.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard self.isActive else { return }
                    self.attachChromeObserverIfPossible()
                    self.snapChromeToLeftZone()
                    if delay >= 1.0, let rightApp = rightFocusApp, !rightApp.isTerminated {
                        self.suppressActivationSnapUntil = Date().addingTimeInterval(0.35)
                        rightApp.activate(options: [.activateIgnoringOtherApps])
                    }
                }
            }
        }
    }

    // MARK: - Observer Lifecycle

    private func attachChromeObserverIfPossible() {
        guard let chromeApp = runningChrome() else { return }
        let pid = chromeApp.processIdentifier
        if chromeObserver != nil && chromeObservedPID == pid { return }
        detachChromeObserver()

        var observer: AXObserver?
        guard AXObserverCreate(pid, chromeAXCallback, &observer) == .success,
              let obs = observer else {
            return
        }

        let axApp = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        _ = AXObserverAddNotification(obs, axApp, kAXWindowResizedNotification as CFString, refcon)
        _ = AXObserverAddNotification(obs, axApp, kAXWindowMovedNotification as CFString, refcon)
        _ = AXObserverAddNotification(obs, axApp, kAXWindowCreatedNotification as CFString, refcon)

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        chromeObserver = obs
        chromeObservedPID = pid
    }

    private func detachChromeObserver() {
        if let obs = chromeObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        chromeObserver = nil
        chromeObservedPID = 0
    }

    private func attachActiveAppObserver(for app: NSRunningApplication) {
        let pid = app.processIdentifier
        if activeAppObserver != nil && activeAppObservedPID == pid { return }
        detachActiveAppObserver()

        var observer: AXObserver?
        guard AXObserverCreate(pid, activeAppAXCallback, &observer) == .success,
              let obs = observer else {
            return
        }

        let axApp = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        _ = AXObserverAddNotification(obs, axApp, kAXWindowCreatedNotification as CFString, refcon)

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        activeAppObserver = obs
        activeAppObservedPID = pid
    }

    private func detachActiveAppObserver() {
        if let obs = activeAppObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        activeAppObserver = nil
        activeAppObservedPID = 0
    }

    // MARK: - Helpers

    private func runningChrome() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: ChromeSplitConstants.chromeBundleID).first
    }

    private func isSnapTargetApp(_ app: NSRunningApplication) -> Bool {
        guard app.activationPolicy == .regular, !app.isTerminated else { return false }
        guard let bid = app.bundleIdentifier else { return false }
        if bid == ChromeSplitConstants.chromeBundleID { return false }
        if settings.isIgnored(bid) { return false }
        return true
    }

    private func chooseRightFocusApp(
        previouslyFront: NSRunningApplication?,
        snappedApps: [NSRunningApplication]
    ) -> NSRunningApplication? {
        if let prev = previouslyFront, isSnapTargetApp(prev),
           snappedApps.contains(where: { $0.processIdentifier == prev.processIdentifier }) {
            return prev
        }
        if let lastID = lastRightBundleID,
           let matched = snappedApps.first(where: { $0.bundleIdentifier == lastID }) {
            return matched
        }
        for preferred in ChromeSplitConstants.preferredRightBundleIDs {
            if let matched = snappedApps.first(where: { $0.bundleIdentifier == preferred }) {
                return matched
            }
        }
        return snappedApps.first
    }

    private func recordSnapshotIfNeeded(app: NSRunningApplication, window: AXUIElement, index: Int) {
        let key = "\(app.processIdentifier)::\(index)"
        if snapshots[key] != nil { return }
        guard let frame = WindowController.getFrame(window) else { return }
        snapshots[key] = WindowSnapshot(
            pid: app.processIdentifier,
            bundleID: app.bundleIdentifier ?? "",
            windowIndex: index,
            title: WindowController.getTitle(window),
            frame: frame
        )
    }

    func writeStatusFile() {
        var liveWidth: Int? = nil
        if WindowController.isTrusted(prompt: false),
           let chromeApp = runningChrome(),
           let cw = WindowController.frontEligibleWindow(for: chromeApp),
           let cf = WindowController.getFrame(cw) {
            liveWidth = Int(cf.width.rounded())
        }
        let payload = StatusPayload(
            active: isActive,
            ratio: settings.splitRatio,
            followChromeResize: settings.followChromeResize,
            trusted: WindowController.isTrusted(prompt: false),
            snapshotCount: snapshots.count,
            chromeLiveWidth: liveWidth,
            updatedAt: Date().timeIntervalSince1970
        )
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: URL(fileURLWithPath: ChromeSplitConstants.statusFilePath), options: .atomic)
        }
    }
}
