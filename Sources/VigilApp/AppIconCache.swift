import AppKit
import Foundation

@MainActor
final class AppIconCache {
    static let shared = AppIconCache()

    private var cache: [String: NSImage] = [:]
    private let defaultIcon: NSImage

    private init() {
        let icon = NSWorkspace.shared.icon(for: .unixExecutable)
        icon.size = NSSize(width: 18, height: 18)
        self.defaultIcon = icon
    }

    func icon(executablePath: String, pid: Int32 = 0) -> NSImage {
        let lookupPath = resolveAppBundlePath(from: executablePath) ?? executablePath
        if !lookupPath.isEmpty, let cached = cache[lookupPath] {
            return cached
        }

        if pid > 0, let runningApp = NSRunningApplication(processIdentifier: pid), let appIcon = runningApp.icon {
            let resized = copyIcon(appIcon)
            if !lookupPath.isEmpty {
                cache[lookupPath] = resized
            }
            return resized
        }

        if !lookupPath.isEmpty && FileManager.default.fileExists(atPath: lookupPath) {
            let icon = copyIcon(NSWorkspace.shared.icon(forFile: lookupPath))
            cache[lookupPath] = icon
            return icon
        }

        return defaultIcon
    }

    private func resolveAppBundlePath(from executablePath: String) -> String? {
        guard let range = executablePath.range(of: ".app/") else { return nil }
        return String(executablePath[..<range.upperBound].dropLast())
    }

    private func copyIcon(_ source: NSImage) -> NSImage {
        let img = (source.copy() as? NSImage) ?? source
        img.size = NSSize(width: 18, height: 18)
        return img
    }
}
