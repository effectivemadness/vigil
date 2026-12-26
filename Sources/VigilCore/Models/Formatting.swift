import Foundation

public enum VigilFormat {
    public static func bytes(_ value: UInt64) -> String {
        Self.bytes(Double(value))
    }

    public static func bytes(_ bytes: Double) -> String {
        let absVal = abs(bytes)
        let sign = bytes < 0 ? "-" : ""
        if absVal < 1024 {
            return "\(sign)\(Int(absVal)) B"
        } else if absVal < 1024 * 1024 {
            return String(format: "%@%.1f KB", sign, absVal / 1024)
        } else if absVal < 1024 * 1024 * 1024 {
            return String(format: "%@%.1f MB", sign, absVal / (1024 * 1024))
        } else if absVal < 1024 * 1024 * 1024 * 1024 {
            return String(format: "%@%.2f GB", sign, absVal / (1024 * 1024 * 1024))
        } else {
            return String(format: "%@%.2f TB", sign, absVal / (1024 * 1024 * 1024 * 1024))
        }
    }

    public static func rate(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1 {
            return "0 B/s"
        }
        return "\(bytes(bytesPerSec))/s"
    }

    public static func percent(_ value: Double, decimals: Int = 1) -> String {
        if decimals == 0 {
            return String(format: "%.0f%%", value)
        }
        return String(format: "%.\(decimals)f%%", value)
    }

    public static func uptime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 {
            return "\(days)일 \(hours)시간 \(minutes)분"
        } else if hours > 0 {
            return "\(hours)시간 \(minutes)분"
        } else {
            return "\(minutes)분"
        }
    }

    public static func shortTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    public static func mediumDateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "MM/dd HH:mm:ss"
        return formatter.string(from: date)
    }

    public static func axisLabel(_ date: Date, spanSeconds: TimeInterval) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        if spanSeconds <= 3600 {
            formatter.dateFormat = "HH:mm:ss"
        } else if spanSeconds <= 86400 {
            formatter.dateFormat = "HH:mm"
        } else {
            formatter.dateFormat = "MM/dd HH:mm"
        }
        return formatter.string(from: date)
    }
}
