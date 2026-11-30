import AppKit
import Carbon
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let engine = SplitEngine.shared
    private let settings = SplitSettings.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        registerHotKeys()
        installIPCReceiver()

        engine.onStateChanged = { [weak self] in
            self?.updateStatusIcon()
        }
        updateStatusIcon()

        if !WindowController.isTrusted(prompt: false) {
            engine.startTrustPolling()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotKeyManager.shared.unregisterAll()
    }

    // MARK: - Status Bar Menu

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let symbolName = engine.isActive ? "rectangle.split.2x1.fill" : "rectangle.split.2x1"
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "ChromeSplit") {
            img.isTemplate = true
            button.image = img
        } else {
            button.title = engine.isActive ? "◧" : "▯"
        }
        button.toolTip = engine.isActive
            ? "ChromeSplit：左 Chrome + 右自动贴靠（已开启 \(settings.ratioPercentText)）"
            : "ChromeSplit：分屏自动贴靠（未开启，按 ⌃⌥L 启用）"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let trusted = WindowController.isTrusted(prompt: false)
        if !trusted {
            let warn = NSMenuItem(
                title: "⚠️ 点击授权「辅助功能」权限…",
                action: #selector(requestAccessibility),
                keyEquivalent: ""
            )
            warn.target = self
            menu.addItem(warn)
            menu.addItem(.separator())
        }

        let statusText = engine.isActive
            ? "● 自动贴靠：已开启（Chrome \(settings.ratioPercentText)）"
            : "○ 自动贴靠：未开启（默认 \(settings.ratioPercentText)）"
        let header = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let toggleTitle = engine.isActive ? "暂停自动贴靠" : "一键分屏并开启自动贴靠"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(onToggleSplit), keyEquivalent: "l")
        toggleItem.keyEquivalentModifierMask = [.control, .option]
        toggleItem.target = self
        menu.addItem(toggleItem)

        let resnapItem = NSMenuItem(title: "立即重新贴齐全部窗口", action: #selector(onResnapAll), keyEquivalent: "")
        resnapItem.target = self
        menu.addItem(resnapItem)

        let restoreItem = NSMenuItem(title: "还原分屏前窗口", action: #selector(onRestoreAll), keyEquivalent: "r")
        restoreItem.keyEquivalentModifierMask = [.control, .option]
        restoreItem.target = self
        menu.addItem(restoreItem)

        menu.addItem(.separator())

        // Ratio submenu
        let ratioRoot = NSMenuItem(title: "Chrome 左侧宽度（\(settings.ratioPercentText)）", action: nil, keyEquivalent: "")
        let ratioMenu = NSMenu()
        for r in ChromeSplitConstants.presetRatios {
            let left = Int((r * 100.0).rounded())
            let item = NSMenuItem(
                title: "\(left)% / \(100 - left)%",
                action: #selector(onSelectRatio(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = r
            if abs(settings.splitRatio - r) < 0.01 {
                item.state = .on
            }
            ratioMenu.addItem(item)
        }
        ratioRoot.submenu = ratioMenu
        menu.addItem(ratioRoot)

        // Follow Chrome resize toggle
        let followItem = NSMenuItem(
            title: "手动拖宽 Chrome 时右侧自动跟随",
            action: #selector(onToggleFollowChrome),
            keyEquivalent: ""
        )
        followItem.target = self
        followItem.state = settings.followChromeResize ? .on : .off
        menu.addItem(followItem)

        // Ignored apps submenu
        let ignoreRoot = NSMenuItem(title: "忽略不贴靠的 App", action: nil, keyEquivalent: "")
        let ignoreMenu = NSMenu()
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
            .filter { $0.bundleIdentifier != ChromeSplitConstants.chromeBundleID && $0.bundleIdentifier != ChromeSplitConstants.bundleID }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }

        var seen = Set<String>()
        for app in running {
            guard let bid = app.bundleIdentifier, !seen.contains(bid) else { continue }
            seen.insert(bid)
            let item = NSMenuItem(
                title: app.localizedName ?? bid,
                action: #selector(onToggleIgnoreApp(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = bid
            item.state = settings.isIgnored(bid) ? .on : .off
            ignoreMenu.addItem(item)
        }
        if ignoreMenu.items.isEmpty {
            let empty = NSMenuItem(title: "无其他运行中窗口 App", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            ignoreMenu.addItem(empty)
        }
        ignoreRoot.submenu = ignoreMenu
        menu.addItem(ignoreRoot)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 ChromeSplit", action: #selector(onQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Hotkeys & Distributed IPC

    private func registerHotKeys() {
        let mods = UInt32(controlKey | optionKey)
        HotKeyManager.shared.register(id: 1, keyCode: UInt32(kVK_ANSI_L), modifiers: mods) { [weak self] in
            self?.engine.toggleSplitMode()
        }
        HotKeyManager.shared.register(id: 2, keyCode: UInt32(kVK_ANSI_R), modifiers: mods) { [weak self] in
            self?.engine.restoreAll(showHUD: true)
        }
    }

    private func installIPCReceiver() {
        DistributedNotificationCenter.default().addObserver(
            forName: ChromeSplitConstants.commandNotification,
            object: nil,
            queue: .main
        ) { [weak self] notif in
            let cmd = (notif.object as? String) ?? "toggle"
            self?.engine.handleCommand(cmd)
        }
    }

    // MARK: - Menu Actions

    @objc private func requestAccessibility() {
        engine.ensureTrustedOrPrompt(pendingCommand: nil, openSettingsDirectly: true)
    }

    @objc private func onToggleSplit() {
        engine.toggleSplitMode()
    }

    @objc private func onResnapAll() {
        engine.applyAndEnable(ratioOverride: nil, showHUD: true)
    }

    @objc private func onRestoreAll() {
        engine.restoreAll(showHUD: true)
    }

    @objc private func onSelectRatio(_ sender: NSMenuItem) {
        guard let r = sender.representedObject as? Double else { return }
        engine.setRatioAndApply(r)
    }

    @objc private func onToggleFollowChrome() {
        settings.followChromeResize.toggle()
        engine.writeStatusFile()
        let msg = settings.followChromeResize ? "已开启：跟随 Chrome 宽度变化" : "已关闭：跟随 Chrome 宽度变化"
        HUDPanel.shared.show(message: msg, symbol: "arrow.left.and.right")
    }

    @objc private func onToggleIgnoreApp(_ sender: NSMenuItem) {
        guard let bid = sender.representedObject as? String else { return }
        settings.toggleIgnored(bid)
    }

    @objc private func onQuit() {
        NSApp.terminate(nil)
    }
}
