import Foundation
import Observation

public enum SamplingIntervalOption: Double, CaseIterable, Identifiable, Sendable {
    case oneSecond = 1.0
    case twoSeconds = 2.0
    case fiveSeconds = 5.0

    public var id: Double { rawValue }
    public var label: String {
        switch self {
        case .oneSecond: return "1초 (정밀)"
        case .twoSeconds: return "2초 (권장)"
        case .fiveSeconds: return "5초 (절전)"
        }
    }
}

public enum RetentionDaysOption: Int, CaseIterable, Identifiable, Sendable {
    case sevenDays = 7
    case fourteenDays = 14
    case thirtyDays = 30

    public var id: Int { rawValue }
    public var label: String { "\(rawValue)일" }
}

@MainActor
@Observable
public final class AppSettings {
    private let defaults: UserDefaults

    public var samplingInterval: SamplingIntervalOption {
        didSet { defaults.set(samplingInterval.rawValue, forKey: Keys.samplingInterval) }
    }

    public var retentionDays: RetentionDaysOption {
        didSet { defaults.set(retentionDays.rawValue, forKey: Keys.retentionDays) }
    }

    public var isRecordingEnabled: Bool {
        didSet { defaults.set(isRecordingEnabled, forKey: Keys.isRecordingEnabled) }
    }

    public var showMemoryInMenuBar: Bool {
        didSet { defaults.set(showMemoryInMenuBar, forKey: Keys.showMemoryInMenuBar) }
    }

    public var showDiskIOInMenuBar: Bool {
        didSet { defaults.set(showDiskIOInMenuBar, forKey: Keys.showDiskIOInMenuBar) }
    }

    public var watchedProcessKeys: Set<String> {
        didSet { defaults.set(Array(watchedProcessKeys), forKey: Keys.watchedProcessKeys) }
    }

    private enum Keys {
        static let samplingInterval = "vigil.samplingInterval"
        static let retentionDays = "vigil.retentionDays"
        static let isRecordingEnabled = "vigil.isRecordingEnabled"
        static let showMemoryInMenuBar = "vigil.showMemoryInMenuBar"
        static let showDiskIOInMenuBar = "vigil.showDiskIOInMenuBar"
        static let watchedProcessKeys = "vigil.watchedProcessKeys"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedInterval = defaults.double(forKey: Keys.samplingInterval)
        self.samplingInterval = SamplingIntervalOption(rawValue: savedInterval) ?? .twoSeconds

        let savedRetention = defaults.integer(forKey: Keys.retentionDays)
        self.retentionDays = RetentionDaysOption(rawValue: savedRetention) ?? .thirtyDays

        if defaults.object(forKey: Keys.isRecordingEnabled) == nil {
            self.isRecordingEnabled = true
        } else {
            self.isRecordingEnabled = defaults.bool(forKey: Keys.isRecordingEnabled)
        }

        self.showMemoryInMenuBar = defaults.bool(forKey: Keys.showMemoryInMenuBar)
        self.showDiskIOInMenuBar = defaults.bool(forKey: Keys.showDiskIOInMenuBar)
        self.watchedProcessKeys = Set(defaults.stringArray(forKey: Keys.watchedProcessKeys) ?? [])
    }

    public func toggleWatched(processKey: String) {
        if watchedProcessKeys.contains(processKey) {
            watchedProcessKeys.remove(processKey)
        } else {
            watchedProcessKeys.insert(processKey)
        }
    }
}
