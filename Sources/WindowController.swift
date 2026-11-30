import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

enum WindowController {
    // MARK: - Accessibility Trust

    static func isTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            let options = [key: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    // MARK: - Screen Coordinate Conversion (Cocoa bottom-left -> AX top-left)

    static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 1440.0
    }

    static func axVisibleFrame(for screen: NSScreen) -> CGRect {
        let primaryH = primaryScreenHeight
        let vf = screen.visibleFrame
        let axX = vf.origin.x
        let axY = primaryH - (vf.origin.y + vf.size.height)
        return CGRect(x: axX, y: axY, width: vf.size.width, height: vf.size.height)
    }

    static func axFullFrame(for screen: NSScreen) -> CGRect {
        let primaryH = primaryScreenHeight
        let f = screen.frame
        let axX = f.origin.x
        let axY = primaryH - (f.origin.y + f.size.height)
        return CGRect(x: axX, y: axY, width: f.size.width, height: f.size.height)
    }

    static func screenContaining(axRect: CGRect) -> NSScreen {
        let center = CGPoint(x: axRect.midX, y: axRect.midY)
        for screen in NSScreen.screens {
            if axFullFrame(for: screen).contains(center) {
                return screen
            }
        }
        var bestScreen = NSScreen.main ?? NSScreen.screens.first!
        var bestArea: CGFloat = -1
        for screen in NSScreen.screens {
            let inter = axFullFrame(for: screen).intersection(axRect)
            let area = inter.isNull ? 0 : (inter.width * inter.height)
            if area > bestArea {
                bestArea = area
                bestScreen = screen
            }
        }
        return bestScreen
    }

    static func targetScreen(chromeWindow: AXUIElement?) -> NSScreen {
        if let cw = chromeWindow, let frame = getFrame(cw) {
            return screenContaining(axRect: frame)
        }
        return NSScreen.main ?? NSScreen.screens.first!
    }

    // MARK: - AX Attribute Helpers

    static func getAttribute(_ element: AXUIElement, _ attr: String) -> AnyObject? {
        var value: AnyObject?
        let err = AXUIElementCopyAttributeValue(element, attr as CFString, &value)
        return err == .success ? value : nil
    }

    static func isAttributeSettable(_ element: AXUIElement, _ attr: String) -> Bool {
        var settable: DarwinBoolean = false
        let err = AXUIElementIsAttributeSettable(element, attr as CFString, &settable)
        return err == .success && settable.boolValue
    }

    static func getFrame(_ window: AXUIElement) -> CGRect? {
        guard let posVal = getAttribute(window, kAXPositionAttribute),
              let szVal = getAttribute(window, kAXSizeAttribute) else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &point),
              AXValueGetValue(szVal as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    static func getTitle(_ window: AXUIElement) -> String {
        (getAttribute(window, kAXTitleAttribute) as? String) ?? ""
    }

    static func isMinimized(_ window: AXUIElement) -> Bool {
        (getAttribute(window, kAXMinimizedAttribute) as? Bool) ?? false
    }

    static func isFullScreen(_ window: AXUIElement) -> Bool {
        (getAttribute(window, "AXFullScreen") as? Bool) ?? false
    }

    static func isEligibleStandardWindow(_ window: AXUIElement) -> Bool {
        guard let role = getAttribute(window, kAXRoleAttribute) as? String,
              role == (kAXWindowRole as String) else {
            return false
        }
        if isMinimized(window) || isFullScreen(window) {
            return false
        }
        guard isAttributeSettable(window, kAXPositionAttribute),
              isAttributeSettable(window, kAXSizeAttribute) else {
            return false
        }
        guard let frame = getFrame(window) else { return false }
        let subrole = (getAttribute(window, kAXSubroleAttribute) as? String) ?? ""
        if subrole == (kAXStandardWindowSubrole as String) {
            return frame.width >= 300 && frame.height >= 220
        }
        if subrole == (kAXUnknownSubrole as String) {
            return frame.width >= 480 && frame.height >= 360
        }
        return false
    }

    static func eligibleWindows(for app: NSRunningApplication, on screen: NSScreen? = nil) -> [AXUIElement] {
        guard app.activationPolicy == .regular, !app.isTerminated else { return [] }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        guard let rawWindows = getAttribute(axApp, kAXWindowsAttribute) as? [AXUIElement] else {
            return []
        }
        var result: [AXUIElement] = []
        for w in rawWindows {
            guard isEligibleStandardWindow(w) else { continue }
            if let screen = screen, let frame = getFrame(w) {
                let winScreen = screenContaining(axRect: frame)
                if winScreen != screen { continue }
            }
            result.append(w)
        }
        return result
    }

    static func frontEligibleWindow(for app: NSRunningApplication, on screen: NSScreen? = nil) -> AXUIElement? {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        if let focused = getAttribute(axApp, kAXFocusedWindowAttribute) {
            let win = focused as! AXUIElement
            if isEligibleStandardWindow(win) {
                if let screen = screen, let frame = getFrame(win) {
                    if screenContaining(axRect: frame) == screen { return win }
                } else {
                    return win
                }
            }
        }
        if let main = getAttribute(axApp, kAXMainWindowAttribute) {
            let win = main as! AXUIElement
            if isEligibleStandardWindow(win) {
                if let screen = screen, let frame = getFrame(win) {
                    if screenContaining(axRect: frame) == screen { return win }
                } else {
                    return win
                }
            }
        }
        return eligibleWindows(for: app, on: screen).first
    }

    @discardableResult
    static func setFrame(_ window: AXUIElement, to target: CGRect, tolerance: CGFloat = 2.5) -> Bool {
        guard target.width >= 200, target.height >= 200 else { return false }

        let targetOrigin = CGPoint(x: target.origin.x.rounded(), y: target.origin.y.rounded())
        let targetSize = CGSize(width: target.size.width.rounded(), height: target.size.height.rounded())

        if let current = getFrame(window) {
            if abs(current.origin.x - targetOrigin.x) <= tolerance,
               abs(current.origin.y - targetOrigin.y) <= tolerance,
               abs(current.size.width - targetSize.width) <= tolerance,
               abs(current.size.height - targetSize.height) <= tolerance {
                return true
            }
        }

        var origin = targetOrigin
        var size = targetSize
        guard let posVal = AXValueCreate(.cgPoint, &origin),
              let szVal = AXValueCreate(.cgSize, &size) else {
            return false
        }

        // Size -> Position -> Size prevents macOS edge-clamping when shifting right
        // from a previously full-width window (e.g., 2560px -> x=1024, w=1536).
        let currentWidth = getFrame(window)?.size.width ?? 0
        if targetSize.width < currentWidth {
            _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, szVal)
            _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
            let errFinal = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, szVal)
            return errFinal == .success
        } else {
            _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
            _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, szVal)
            let errFinal = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
            return errFinal == .success
        }
    }

    static func raiseWindow(_ window: AXUIElement) {
        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    static func isChromeDockedLeft(_ frame: CGRect, on screenRect: CGRect) -> Bool {
        let nearLeftEdge = abs(frame.minX - screenRect.minX) <= 40.0
        let sensibleWidth = frame.width >= 320.0 && frame.width <= (screenRect.width - 360.0)
        return nearLeftEdge && sensibleWidth
    }
}
