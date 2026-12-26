import Foundation
import Observation

@MainActor
@Observable
public final class MonitoringEngine {
    public let hardwareInfo: HostHardwareInfo
    public let historyStore: HistoryStore
    public let settings: AppSettings

    public private(set) var latestSystem: SystemMetricsSnapshot = .empty
    public private(set) var latestProcesses: [ProcessSnapshot] = []
    public private(set) var liveSystemHistory: [SystemMetricsSnapshot] = []
    public private(set) var liveProcessHistory: [Int32: [LiveProcessSamplePoint]] = [:]
    public private(set) var lastSampleDate: Date?
    public private(set) var isRunning: Bool = false
    public private(set) var lastErrorMessage: String?

    /// Pauses live UI updates for processes/performance tables without stopping background SQLite history recording.
    public var isUIPaused: Bool = false

    private let processCollector = ProcessCollector()
    private let systemCollector = SystemCollector()
    private let collectorQueue = DispatchQueue(label: "com.vigilmac.collector", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var sampleCounter: Int = 0
    private let maxLivePoints = 60

    public init(historyStore: HistoryStore? = nil, settings: AppSettings? = nil) throws {
        self.historyStore = try historyStore ?? HistoryStore()
        self.settings = settings ?? AppSettings()
        self.hardwareInfo = systemCollector.hardwareInfo
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        scheduleTimer()
    }

    public func stop() {
        timer?.cancel()
        timer = nil
        isRunning = false
        historyStore.flushSync()
    }

    public func updateSamplingInterval(_ option: SamplingIntervalOption) {
        settings.samplingInterval = option
        if isRunning {
            scheduleTimer()
        }
    }

    /// Perform one synchronous-from-caller collection cycle immediately (useful for startup and unit tests).
    public func collectOnce() async {
        let interval = settings.samplingInterval.rawValue
        let shouldRecord = settings.isRecordingEnabled
        let watched = settings.watchedProcessKeys

        let (sys, procs) = await withCheckedContinuation { (cont: CheckedContinuation<(SystemMetricsSnapshot, [ProcessSnapshot]), Never>) in
            collectorQueue.async { [processCollector, systemCollector] in
                let procs = processCollector.collect(includeOpenFileCounts: false)
                let totalThreads = procs.reduce(0) { $0 + max(0, Int($1.threadCount)) }
                let sys = systemCollector.collect(processCount: procs.count, threadCount: totalThreads)
                cont.resume(returning: (sys, procs))
            }
        }

        applySample(system: sys, processes: procs)

        if shouldRecord {
            do {
                try await historyStore.recordSample(
                    system: sys,
                    processes: procs,
                    sampleIntervalSeconds: interval,
                    watchedKeys: watched
                )
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }

        sampleCounter += 1
        // Run periodic retention & downsampling maintenance every ~600 samples (~10 minutes at 1s).
        if sampleCounter % 600 == 0 {
            let retention = settings.retentionDays.rawValue
            Task.detached(priority: .utility) { [historyStore] in
                try? await historyStore.performMaintenance(retentionDays: retention)
            }
        }
    }

    public func inspectProcessOpenFiles(pid: Int32) async -> (count: Int32, paths: [String]) {
        await withCheckedContinuation { cont in
            collectorQueue.async { [processCollector] in
                let count = processCollector.countOpenFiles(pid: pid)
                let paths = processCollector.listOpenFilePaths(pid: pid, limit: 48)
                cont.resume(returning: (count, paths))
            }
        }
    }

    public func terminateProcess(pid: Int32, force: Bool) throws {
        try ProcessControl.terminate(pid: pid, force: force)
    }

    public func terminateProcessTree(rootPID: Int32, force: Bool) throws -> Int {
        try ProcessControl.terminateTree(rootPID: rootPID, allProcesses: latestProcesses, force: force)
    }

    public func liveSeries(for pid: Int32) -> [LiveProcessSamplePoint] {
        liveProcessHistory[pid] ?? []
    }

    // MARK: - Private

    private func scheduleTimer() {
        timer?.cancel()
        let interval = settings.samplingInterval.rawValue
        let source = DispatchSource.makeTimerSource(queue: collectorQueue)
        source.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(50))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let procs = self.processCollector.collect(includeOpenFileCounts: false)
            let totalThreads = procs.reduce(0) { $0 + max(0, Int($1.threadCount)) }
            let sys = self.systemCollector.collect(processCount: procs.count, threadCount: totalThreads)

            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.applySample(system: sys, processes: procs)

                if self.settings.isRecordingEnabled {
                    let watched = self.settings.watchedProcessKeys
                    let currentInterval = self.settings.samplingInterval.rawValue
                    let store = self.historyStore
                    Task.detached(priority: .utility) {
                        try? await store.enqueueSample(
                            system: sys,
                            processes: procs,
                            sampleIntervalSeconds: currentInterval,
                            watchedKeys: watched
                        )
                    }
                }

                self.sampleCounter += 1
                if self.sampleCounter % 600 == 0 {
                    let retention = self.settings.retentionDays.rawValue
                    let store = self.historyStore
                    Task.detached(priority: .utility) {
                        try? await store.performMaintenance(retentionDays: retention)
                    }
                }
            }
        }
        timer = source
        source.resume()
    }

    private func applySample(system: SystemMetricsSnapshot, processes: [ProcessSnapshot]) {
        lastSampleDate = system.timestamp

        // Always keep liveSystemHistory updated for menu bar & seamless resume,
        // unless UI is explicitly paused (in which case freeze latestProcesses & live views).
        if !isUIPaused {
            latestSystem = system
            latestProcesses = processes

            liveSystemHistory.append(system)
            if liveSystemHistory.count > maxLivePoints {
                liveSystemHistory.removeFirst(liveSystemHistory.count - maxLivePoints)
            }

            let activePIDs = Set(processes.map(\.pid))
            // Keep per-process 60s sparklines for active processes.
            for proc in processes {
                let point = LiveProcessSamplePoint(
                    timestamp: system.timestamp,
                    cpuPercent: proc.cpuPercent,
                    memoryBytes: proc.memoryBytes,
                    diskReadBytesPerSec: proc.diskReadBytesPerSec,
                    diskWriteBytesPerSec: proc.diskWriteBytesPerSec
                )
                var series = liveProcessHistory[proc.pid] ?? []
                series.append(point)
                if series.count > maxLivePoints {
                    series.removeFirst(series.count - maxLivePoints)
                }
                liveProcessHistory[proc.pid] = series
            }
            if liveProcessHistory.count > activePIDs.count + 40 {
                liveProcessHistory = liveProcessHistory.filter { activePIDs.contains($0.key) }
            }
        }
    }
}
