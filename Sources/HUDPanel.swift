import AppKit
import Foundation

final class HUDPanel {
    static let shared = HUDPanel()

    private var panel: NSPanel?
    private var iconView: NSImageView?
    private var label: NSTextField?
    private var hideWorkItem: DispatchWorkItem?

    private init() {}

    func show(message: String, symbol: String = "rectangle.split.2x1.fill", duration: TimeInterval = 1.25) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.ensurePanel()
            guard let panel = self.panel, let label = self.label, let iconView = self.iconView else { return }

            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
                iconView.image = img.withSymbolConfiguration(cfg)
            }
            label.stringValue = message
            label.sizeToFit()

            let hPad: CGFloat = 18
            let iconW: CGFloat = 22
            let gap: CGFloat = 10
            let totalW = max(220, hPad * 2 + iconW + gap + label.frame.width + 6)
            let totalH: CGFloat = 44

            if let screen = NSScreen.main ?? NSScreen.screens.first {
                let vf = screen.visibleFrame
                let x = vf.midX - totalW / 2.0
                let y = vf.maxY - totalH - 36.0
                panel.setFrame(NSRect(x: x, y: y, width: totalW, height: totalH), display: true)
            }

            if let content = panel.contentView {
                content.frame = NSRect(x: 0, y: 0, width: totalW, height: totalH)
                iconView.frame = NSRect(x: hPad, y: (totalH - 22) / 2.0, width: iconW, height: 22)
                label.frame = NSRect(
                    x: hPad + iconW + gap,
                    y: (totalH - label.frame.height) / 2.0 - 0.5,
                    width: label.frame.width + 4,
                    height: label.frame.height
                )
            }

            self.hideWorkItem?.cancel()
            panel.alphaValue = 0.0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                panel.animator().alphaValue = 1.0
            }

            let work = DispatchWorkItem { [weak self] in
                guard let panel = self?.panel else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    panel.animator().alphaValue = 0.0
                }, completionHandler: {
                    if panel.alphaValue < 0.05 {
                        panel.orderOut(nil)
                    }
                })
            }
            self.hideWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
    }

    private func ensurePanel() {
        if panel != nil { return }

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 44),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]

        let blur = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 280, height: 44))
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 12
        blur.layer?.masksToBounds = true
        blur.layer?.borderWidth = 0.5
        blur.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

        let iv = NSImageView(frame: NSRect(x: 16, y: 11, width: 22, height: 22))
        iv.contentTintColor = .white
        blur.addSubview(iv)

        let tf = NSTextField(labelWithString: "")
        tf.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        tf.textColor = .white
        tf.lineBreakMode = .byTruncatingTail
        blur.addSubview(tf)

        p.contentView = blur
        self.panel = p
        self.iconView = iv
        self.label = tf
    }
}
