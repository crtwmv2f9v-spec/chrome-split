import CoreGraphics
import Foundation

enum ChromeSplitConstants {
    static let bundleID = "com.local.chromesplit"
    static let chromeBundleID = "com.google.Chrome"
    static let commandNotification = Notification.Name("com.local.chromesplit.command")
    static let statusFilePath = "/tmp/chromesplit.status.json"

    static let preferredRightBundleIDs: [String] = [
        "com.google.antigravity",
        "com.google.antigravity.ide",
        "com.microsoft.Word",
        "com.kingsoft.wpsoffice.mac",
        "org.zotero.zotero",
        "md.obsidian",
    ]

    static let defaultIgnoredBundleIDs: Set<String> = [
        "com.local.chromesplit",
        "com.apple.Spotlight",
        "com.runningwithcrayons.Alfred",
        "com.apple.screencaptureui",
        "com.apple.loginwindow",
        "com.apple.NotificationCenter",
        "com.seafile.seafile-client",
        "io.github.clash-verge-rev.clash-verge-rev",
    ]

    static let presetRatios: [Double] = [0.35, 0.40, 0.45, 0.50, 0.60]
}

final class SplitSettings {
    static let shared = SplitSettings()

    private let defaults = UserDefaults.standard
    private let keyRatio = "splitRatio"
    private let keyFollowChrome = "followChromeResize"
    private let keyIgnored = "ignoredBundleIDs"

    var splitRatio: Double {
        get {
            let v = defaults.double(forKey: keyRatio)
            if v >= 0.25 && v <= 0.75 { return v }
            return 0.40
        }
        set {
            let clamped = min(max(newValue, 0.25), 0.75)
            defaults.set(clamped, forKey: keyRatio)
        }
    }

    var followChromeResize: Bool {
        get {
            if defaults.object(forKey: keyFollowChrome) == nil { return true }
            return defaults.bool(forKey: keyFollowChrome)
        }
        set {
            defaults.set(newValue, forKey: keyFollowChrome)
        }
    }

    var ignoredBundleIDs: Set<String> {
        get {
            if let arr = defaults.stringArray(forKey: keyIgnored) {
                return Set(arr).union([ChromeSplitConstants.bundleID])
            }
            return ChromeSplitConstants.defaultIgnoredBundleIDs
        }
        set {
            var cleaned = newValue
            cleaned.insert(ChromeSplitConstants.bundleID)
            cleaned.remove(ChromeSplitConstants.chromeBundleID)
            defaults.set(Array(cleaned).sorted(), forKey: keyIgnored)
        }
    }

    func isIgnored(_ bundleID: String) -> Bool {
        ignoredBundleIDs.contains(bundleID)
    }

    func toggleIgnored(_ bundleID: String) {
        guard bundleID != ChromeSplitConstants.chromeBundleID,
              bundleID != ChromeSplitConstants.bundleID else { return }
        var current = ignoredBundleIDs
        if current.contains(bundleID) {
            current.remove(bundleID)
        } else {
            current.insert(bundleID)
        }
        ignoredBundleIDs = current
    }

    var ratioPercentText: String {
        let left = Int((splitRatio * 100.0).rounded())
        return "\(left)% / \(100 - left)%"
    }
}

struct WindowSnapshot {
    let pid: pid_t
    let bundleID: String
    let windowIndex: Int
    let title: String
    let frame: CGRect
}

struct StatusPayload: Codable {
    let active: Bool
    let ratio: Double
    let followChromeResize: Bool
    let trusted: Bool
    let snapshotCount: Int
    let chromeLiveWidth: Int?
    let updatedAt: Double
}
