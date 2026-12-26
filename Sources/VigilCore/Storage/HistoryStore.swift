import Foundation
import SQLite3

public enum HistoryStoreError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case executeFailed(String)
    case prepareFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite 열기 실패: \(msg)"
        case .executeFailed(let msg): return "SQLite 실행 실패: \(msg)"
        case .prepareFailed(let msg): return "SQLite 쿼리 준비 실패: \(msg)"
        }
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class HistoryStore: @unchecked Sendable {
    private struct PendingSample {
        let system: SystemMetricsSnapshot
        let processes: [ProcessSnapshot]
        let sampleIntervalSeconds: Double
        let enqueuedAt: TimeInterval
    }

    public let databasePath: String
    private let queue = DispatchQueue(label: "com.vigilmac.historystore", qos: .utility)
    private var db: OpaquePointer?

    /// In-memory lookup table for normalized `process_meta` rows (`process_key -> id`).
    private var metaIDCache: [String: Int64] = [:]
    /// Buffered samples flushed in a single SQLite transaction to reduce disk I/O & fsync churn.
    private var pendingSamples: [PendingSample] = []
    private let batchFlushCount: Int
    private let batchMaxAgeSeconds: TimeInterval

    public static func defaultDatabaseURL() -> URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("Vigil", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.sqlite")
    }

    public init(
        path: String? = nil,
        batchFlushCount: Int = 5,
        batchMaxAgeSeconds: TimeInterval = 10.0
    ) throws {
        let resolvedPath = path ?? Self.defaultDatabaseURL().path
        self.databasePath = resolvedPath
        self.batchFlushCount = max(1, batchFlushCount)
        self.batchMaxAgeSeconds = max(1.0, batchMaxAgeSeconds)

        if resolvedPath != ":memory:" {
            let parent = (resolvedPath as NSString).deletingLastPathComponent
            if !parent.isEmpty {
                try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            }
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(resolvedPath, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "rc=\(rc)"
            if let handle { sqlite3_close(handle) }
            throw HistoryStoreError.openFailed(msg)
        }
        self.db = opened
        try configureAndMigrateSync()
        try preloadMetaCacheSync()
    }

    deinit {
        if let db {
            try? flushPendingSync()
            sqlite3_close_v2(db)
        }
    }

    // MARK: - Write API

    /// Enqueues a sample into memory and commits to SQLite once the batch size or age threshold is reached.
    public func enqueueSample(
        system: SystemMetricsSnapshot,
        processes: [ProcessSnapshot],
        sampleIntervalSeconds: Double,
        watchedKeys: Set<String> = []
    ) async throws {
        let selected = Self.selectProcessesForRecording(processes, watchedKeys: watchedKeys)
        let pending = PendingSample(
            system: system,
            processes: selected,
            sampleIntervalSeconds: sampleIntervalSeconds,
            enqueuedAt: Date().timeIntervalSince1970
        )

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    self.pendingSamples.append(pending)
                    let oldestAge = self.pendingSamples.first.map { pending.enqueuedAt - $0.enqueuedAt } ?? 0
                    if self.pendingSamples.count >= self.batchFlushCount || oldestAge >= self.batchMaxAgeSeconds {
                        try self.flushPendingSync()
                    }
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// Immediately records a sample and flushes pending writes (convenient for tests and explicit checkpoints).
    public func recordSample(
        system: SystemMetricsSnapshot,
        processes: [ProcessSnapshot],
        sampleIntervalSeconds: Double,
        watchedKeys: Set<String> = []
    ) async throws {
        let selected = Self.selectProcessesForRecording(processes, watchedKeys: watchedKeys)
        let pending = PendingSample(
            system: system,
            processes: selected,
            sampleIntervalSeconds: sampleIntervalSeconds,
            enqueuedAt: Date().timeIntervalSince1970
        )
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    self.pendingSamples.append(pending)
                    try self.flushPendingSync()
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// Flushes all buffered samples to SQLite asynchronously.
    public func flush() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    try self.flushPendingSync()
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// Synchronously flushes buffered samples (intended for app termination hooks).
    public func flushSync() {
        queue.sync {
            try? self.flushPendingSync()
        }
    }

    /// Selects active, top resource-consuming, and user-watched processes so storage stays compact while capturing every spike.
    public static func selectProcessesForRecording(
        _ processes: [ProcessSnapshot],
        watchedKeys: Set<String>
    ) -> [ProcessSnapshot] {
        guard !processes.isEmpty else { return [] }

        var chosenPIDs = Set<Int32>()

        // 1. Any process with meaningful CPU (>= 1%) or Disk I/O (>= 4 KB/s), or explicitly watched.
        for proc in processes {
            if proc.cpuPercent >= 1.0
                || proc.diskReadBytesPerSec >= 4096.0
                || proc.diskWriteBytesPerSec >= 4096.0
                || watchedKeys.contains(proc.processKey)
            {
                chosenPIDs.insert(proc.pid)
            }
        }

        // 2. Always include Top 15 by Memory so memory hogs & leaks are tracked continuously.
        for proc in processes.sorted(by: { $0.memoryBytes > $1.memoryBytes }).prefix(15) {
            chosenPIDs.insert(proc.pid)
        }

        // 3. Always include Top 10 by CPU and Top 10 by Disk I/O (when non-zero).
        for proc in processes.sorted(by: { $0.cpuPercent > $1.cpuPercent }).prefix(10) where proc.cpuPercent > 0 {
            chosenPIDs.insert(proc.pid)
        }
        for proc in processes.sorted(by: { $0.diskTotalBytesPerSec > $1.diskTotalBytesPerSec }).prefix(10) where proc.diskTotalBytesPerSec > 0 {
            chosenPIDs.insert(proc.pid)
        }

        return processes.filter { chosenPIDs.contains($0.pid) }
    }

    // MARK: - Read API

    public func querySystemTimeline(
        from: Date,
        to: Date,
        maxPoints: Int = 360
    ) async throws -> [SystemHistoryPoint] {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                do {
                    try self.flushPendingSync()
                    let points = try self.querySystemTimelineSync(from: from, to: to, maxPoints: maxPoints)
                    cont.resume(returning: points)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public func queryTopProcesses(
        from: Date,
        to: Date,
        sortBy: HistoryTopSort = .cpuAvg,
        limit: Int = 50
    ) async throws -> [IntervalProcessSummary] {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                do {
                    try self.flushPendingSync()
                    let rows = try self.queryTopProcessesSync(from: from, to: to, sortBy: sortBy, limit: limit)
                    cont.resume(returning: rows)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public func queryProcessTimeline(
        processKey: String,
        from: Date,
        to: Date,
        maxPoints: Int = 360
    ) async throws -> [ProcessTimelinePoint] {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                do {
                    try self.flushPendingSync()
                    let points = try self.queryProcessTimelineSync(
                        processKey: processKey,
                        from: from,
                        to: to,
                        maxPoints: maxPoints
                    )
                    cont.resume(returning: points)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public func searchRecordedProcesses(
        from: Date,
        to: Date,
        query: String = "",
        limit: Int = 60
    ) async throws -> [RecordedProcessDescriptor] {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                do {
                    try self.flushPendingSync()
                    let rows = try self.searchRecordedProcessesSync(from: from, to: to, query: query, limit: limit)
                    cont.resume(returning: rows)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public func databaseStats() async throws -> HistoryDatabaseStats {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                do {
                    try self.flushPendingSync()
                    let stats = try self.databaseStatsSync()
                    cont.resume(returning: stats)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public func performMaintenance(retentionDays: Int, downsampleOlderThanHours: Int = 24) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    try self.flushPendingSync()
                    try self.performMaintenanceSync(
                        retentionDays: retentionDays,
                        downsampleOlderThanHours: downsampleOlderThanHours
                    )
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public func clearAll() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    self.pendingSamples.removeAll()
                    self.metaIDCache.removeAll()
                    try self.execSync("DELETE FROM process_samples; DELETE FROM system_samples; DELETE FROM process_meta; VACUUM;")
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Schema & Migration (v1 -> v2 normalized)

    private func configureAndMigrateSync() throws {
        try execSync("""
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA temp_store = MEMORY;
        PRAGMA cache_size = -8000;
        PRAGMA busy_timeout = 3000;

        CREATE TABLE IF NOT EXISTS system_samples (
            ts INTEGER NOT NULL PRIMARY KEY,
            sample_sec REAL NOT NULL,
            cpu_total REAL NOT NULL,
            cpu_user REAL NOT NULL,
            cpu_sys REAL NOT NULL,
            mem_used INTEGER NOT NULL,
            mem_pct REAL NOT NULL,
            mem_pressure INTEGER NOT NULL,
            swap_used INTEGER NOT NULL,
            disk_read_bps REAL NOT NULL,
            disk_write_bps REAL NOT NULL,
            net_in_bps REAL NOT NULL,
            net_out_bps REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS process_meta (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            process_key TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL,
            bundle_id TEXT,
            exec_path TEXT NOT NULL
        );
        """)

        if try hasLegacyProcessSamplesSchemaSync() {
            try migrateV1ToV2Sync()
        } else {
            try execSync("""
            CREATE TABLE IF NOT EXISTS process_samples (
                ts INTEGER NOT NULL,
                sample_sec REAL NOT NULL,
                pid INTEGER NOT NULL,
                proc_id INTEGER NOT NULL,
                cpu_pct REAL NOT NULL,
                mem_bytes INTEGER NOT NULL,
                disk_read_bps REAL NOT NULL,
                disk_write_bps REAL NOT NULL,
                threads INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_proc_ts ON process_samples(ts);
            CREATE INDEX IF NOT EXISTS idx_proc_id_ts ON process_samples(proc_id, ts);
            PRAGMA user_version = 2;
            """)
        }
    }

    private func hasLegacyProcessSamplesSchemaSync() throws -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(process_samples);", -1, &stmt, nil) == SQLITE_OK,
              let qStmt = stmt else {
            return false
        }
        defer { sqlite3_finalize(qStmt) }
        while sqlite3_step(qStmt) == SQLITE_ROW {
            if readText(qStmt, 1) == "process_key" {
                return true
            }
        }
        return false
    }

    private func migrateV1ToV2Sync() throws {
        try execSync("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try execSync("""
            INSERT OR IGNORE INTO process_meta (process_key, name, bundle_id, exec_path)
            SELECT process_key, MAX(name), MAX(bundle_id), MAX(exec_path)
            FROM process_samples
            GROUP BY process_key;

            CREATE TABLE process_samples_v2 (
                ts INTEGER NOT NULL,
                sample_sec REAL NOT NULL,
                pid INTEGER NOT NULL,
                proc_id INTEGER NOT NULL,
                cpu_pct REAL NOT NULL,
                mem_bytes INTEGER NOT NULL,
                disk_read_bps REAL NOT NULL,
                disk_write_bps REAL NOT NULL,
                threads INTEGER NOT NULL
            );

            INSERT INTO process_samples_v2 (
                ts, sample_sec, pid, proc_id, cpu_pct, mem_bytes, disk_read_bps, disk_write_bps, threads
            )
            SELECT
                s.ts, s.sample_sec, s.pid, m.id, s.cpu_pct, s.mem_bytes, s.disk_read_bps, s.disk_write_bps, s.threads
            FROM process_samples s
            JOIN process_meta m ON m.process_key = s.process_key;

            DROP TABLE process_samples;
            ALTER TABLE process_samples_v2 RENAME TO process_samples;

            CREATE INDEX IF NOT EXISTS idx_proc_ts ON process_samples(ts);
            CREATE INDEX IF NOT EXISTS idx_proc_id_ts ON process_samples(proc_id, ts);
            PRAGMA user_version = 2;
            """)
            try execSync("COMMIT;")
        } catch {
            try? execSync("ROLLBACK;")
            throw error
        }

        // Reclaim freed space from removing repeated strings in legacy v1 rows.
        try? execSync("VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")
    }

    private func preloadMetaCacheSync() throws {
        guard let db else { return }
        metaIDCache.removeAll()
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, process_key FROM process_meta;", -1, &stmt, nil) == SQLITE_OK,
              let qStmt = stmt else {
            return
        }
        defer { sqlite3_finalize(qStmt) }
        while sqlite3_step(qStmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(qStmt, 0)
            let key = readText(qStmt, 1)
            metaIDCache[key] = id
        }
    }

    private func resolveMetaIDSync(
        for proc: ProcessSnapshot,
        insertStmt: OpaquePointer,
        lookupStmt: OpaquePointer
    ) throws -> Int64 {
        if let existing = metaIDCache[proc.processKey] {
            return existing
        }

        sqlite3_reset(insertStmt)
        sqlite3_clear_bindings(insertStmt)
        bindText(insertStmt, 1, proc.processKey)
        bindText(insertStmt, 2, proc.displayName)
        if let bundleId = proc.bundleIdentifier {
            bindText(insertStmt, 3, bundleId)
        } else {
            sqlite3_bind_null(insertStmt, 3)
        }
        bindText(insertStmt, 4, proc.executablePath)

        guard sqlite3_step(insertStmt) == SQLITE_DONE else {
            throw HistoryStoreError.executeFailed(lastErrorMessage())
        }

        sqlite3_reset(lookupStmt)
        sqlite3_clear_bindings(lookupStmt)
        bindText(lookupStmt, 1, proc.processKey)
        guard sqlite3_step(lookupStmt) == SQLITE_ROW else {
            throw HistoryStoreError.executeFailed("Failed to resolve process_meta id for \(proc.processKey)")
        }

        let id = sqlite3_column_int64(lookupStmt, 0)
        metaIDCache[proc.processKey] = id
        return id
    }

    // MARK: - Private Batched Flush (runs on serial queue)

    private func flushPendingSync() throws {
        guard !pendingSamples.isEmpty else { return }
        guard let db else { throw HistoryStoreError.openFailed("Database handle is closed") }

        let batch = pendingSamples
        pendingSamples.removeAll(keepingCapacity: true)

        try execSync("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let sysSQL = """
            INSERT OR REPLACE INTO system_samples (
                ts, sample_sec, cpu_total, cpu_user, cpu_sys,
                mem_used, mem_pct, mem_pressure, swap_used,
                disk_read_bps, disk_write_bps, net_in_bps, net_out_bps
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            let metaInsertSQL = """
            INSERT OR IGNORE INTO process_meta (process_key, name, bundle_id, exec_path)
            VALUES (?, ?, ?, ?);
            """
            let metaLookupSQL = "SELECT id FROM process_meta WHERE process_key = ? LIMIT 1;"
            let procSQL = """
            INSERT INTO process_samples (
                ts, sample_sec, pid, proc_id, cpu_pct, mem_bytes, disk_read_bps, disk_write_bps, threads
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """

            var sysStmt: OpaquePointer?
            var metaInsStmt: OpaquePointer?
            var metaLookStmt: OpaquePointer?
            var procStmt: OpaquePointer?

            guard sqlite3_prepare_v2(db, sysSQL, -1, &sysStmt, nil) == SQLITE_OK, let sStmt = sysStmt else {
                throw HistoryStoreError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(sStmt) }

            guard sqlite3_prepare_v2(db, metaInsertSQL, -1, &metaInsStmt, nil) == SQLITE_OK, let mIns = metaInsStmt else {
                throw HistoryStoreError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(mIns) }

            guard sqlite3_prepare_v2(db, metaLookupSQL, -1, &metaLookStmt, nil) == SQLITE_OK, let mLook = metaLookStmt else {
                throw HistoryStoreError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(mLook) }

            guard sqlite3_prepare_v2(db, procSQL, -1, &procStmt, nil) == SQLITE_OK, let pStmt = procStmt else {
                throw HistoryStoreError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(pStmt) }

            for item in batch {
                let ts = Int64(item.system.timestamp.timeIntervalSince1970)
                let interval = max(0.25, item.sampleIntervalSeconds)

                sqlite3_reset(sStmt)
                sqlite3_clear_bindings(sStmt)
                sqlite3_bind_int64(sStmt, 1, ts)
                sqlite3_bind_double(sStmt, 2, interval)
                sqlite3_bind_double(sStmt, 3, item.system.cpuTotalPercent)
                sqlite3_bind_double(sStmt, 4, item.system.cpuUserPercent)
                sqlite3_bind_double(sStmt, 5, item.system.cpuSystemPercent)
                sqlite3_bind_int64(sStmt, 6, Int64(bitPattern: item.system.memory.usedBytes))
                sqlite3_bind_double(sStmt, 7, item.system.memory.usedPercent)
                sqlite3_bind_int(sStmt, 8, Int32(item.system.memory.pressureLevel.rawValue))
                sqlite3_bind_int64(sStmt, 9, Int64(bitPattern: item.system.memory.swapUsedBytes))
                sqlite3_bind_double(sStmt, 10, item.system.disk.readBytesPerSec)
                sqlite3_bind_double(sStmt, 11, item.system.disk.writeBytesPerSec)
                sqlite3_bind_double(sStmt, 12, item.system.network.bytesInPerSec)
                sqlite3_bind_double(sStmt, 13, item.system.network.bytesOutPerSec)

                guard sqlite3_step(sStmt) == SQLITE_DONE else {
                    throw HistoryStoreError.executeFailed(lastErrorMessage())
                }

                for proc in item.processes {
                    let metaID = try resolveMetaIDSync(for: proc, insertStmt: mIns, lookupStmt: mLook)
                    sqlite3_reset(pStmt)
                    sqlite3_clear_bindings(pStmt)
                    sqlite3_bind_int64(pStmt, 1, ts)
                    sqlite3_bind_double(pStmt, 2, interval)
                    sqlite3_bind_int(pStmt, 3, proc.pid)
                    sqlite3_bind_int64(pStmt, 4, metaID)
                    sqlite3_bind_double(pStmt, 5, proc.cpuPercent)
                    sqlite3_bind_int64(pStmt, 6, Int64(bitPattern: proc.memoryBytes))
                    sqlite3_bind_double(pStmt, 7, proc.diskReadBytesPerSec)
                    sqlite3_bind_double(pStmt, 8, proc.diskWriteBytesPerSec)
                    sqlite3_bind_int(pStmt, 9, proc.threadCount)

                    guard sqlite3_step(pStmt) == SQLITE_DONE else {
                        throw HistoryStoreError.executeFailed(lastErrorMessage())
                    }
                }
            }

            try execSync("COMMIT;")
        } catch {
            try? execSync("ROLLBACK;")
            // Re-queue failed batch only if buffer isn't already huge.
            if pendingSamples.count < 60 {
                pendingSamples.insert(contentsOf: batch, at: 0)
            }
            throw error
        }
    }

    // MARK: - Private Read Queries

    private func querySystemTimelineSync(
        from: Date,
        to: Date,
        maxPoints: Int
    ) throws -> [SystemHistoryPoint] {
        guard let db else { return [] }
        let startTs = Int64(from.timeIntervalSince1970)
        let endTs = Int64(to.timeIntervalSince1970)
        guard endTs >= startTs else { return [] }

        let span = max(1, endTs - startTs)
        let bucketSec = max(1, span / Int64(max(1, maxPoints)))

        let sql: String
        if bucketSec <= 2 {
            sql = """
            SELECT ts, cpu_total, cpu_user, cpu_sys, mem_used, mem_pct, mem_pressure,
                   swap_used, disk_read_bps, disk_write_bps, net_in_bps, net_out_bps
            FROM system_samples
            WHERE ts >= ? AND ts <= ?
            ORDER BY ts ASC;
            """
        } else {
            sql = """
            SELECT (ts / \(bucketSec)) * \(bucketSec) AS bucket_ts,
                   MAX(cpu_total),
                   AVG(cpu_user),
                   AVG(cpu_sys),
                   MAX(mem_used),
                   MAX(mem_pct),
                   MAX(mem_pressure),
                   MAX(swap_used),
                   MAX(disk_read_bps),
                   MAX(disk_write_bps),
                   MAX(net_in_bps),
                   MAX(net_out_bps)
            FROM system_samples
            WHERE ts >= ? AND ts <= ?
            GROUP BY bucket_ts
            ORDER BY bucket_ts ASC;
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let qStmt = stmt else {
            throw HistoryStoreError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(qStmt) }

        sqlite3_bind_int64(qStmt, 1, startTs)
        sqlite3_bind_int64(qStmt, 2, endTs)

        var points: [SystemHistoryPoint] = []
        while sqlite3_step(qStmt) == SQLITE_ROW {
            points.append(
                SystemHistoryPoint(
                    timestamp: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(qStmt, 0))),
                    cpuTotalPercent: sqlite3_column_double(qStmt, 1),
                    cpuUserPercent: sqlite3_column_double(qStmt, 2),
                    cpuSystemPercent: sqlite3_column_double(qStmt, 3),
                    memoryUsedBytes: UInt64(max(0, sqlite3_column_int64(qStmt, 4))),
                    memoryUsedPercent: sqlite3_column_double(qStmt, 5),
                    memoryPressure: Int(sqlite3_column_int(qStmt, 6)),
                    swapUsedBytes: UInt64(max(0, sqlite3_column_int64(qStmt, 7))),
                    diskReadBytesPerSec: sqlite3_column_double(qStmt, 8),
                    diskWriteBytesPerSec: sqlite3_column_double(qStmt, 9),
                    netInBytesPerSec: sqlite3_column_double(qStmt, 10),
                    netOutBytesPerSec: sqlite3_column_double(qStmt, 11)
                )
            )
        }
        return points
    }

    private func queryTopProcessesSync(
        from: Date,
        to: Date,
        sortBy: HistoryTopSort,
        limit: Int
    ) throws -> [IntervalProcessSummary] {
        guard let db else { return [] }
        let startTs = Int64(from.timeIntervalSince1970)
        let endTs = Int64(to.timeIntervalSince1970)
        guard endTs >= startTs else { return [] }

        let orderClause: String
        switch sortBy {
        case .cpuAvg: orderClause = "avg_cpu DESC, peak_cpu DESC"
        case .cpuPeak: orderClause = "peak_cpu DESC, avg_cpu DESC"
        case .memoryPeak: orderClause = "peak_mem DESC, avg_mem DESC"
        case .diskTotalBytes: orderClause = "(est_read + est_write) DESC, peak_disk DESC"
        case .diskWriteBytes: orderClause = "est_write DESC, avg_write DESC"
        case .diskReadBytes: orderClause = "est_read DESC, avg_read DESC"
        }

        let sql = """
        WITH per_ts AS (
            SELECT
                ts,
                proc_id,
                MAX(sample_sec) AS sample_sec,
                SUM(cpu_pct) AS cpu_pct,
                SUM(mem_bytes) AS mem_bytes,
                SUM(disk_read_bps) AS disk_read_bps,
                SUM(disk_write_bps) AS disk_write_bps,
                COUNT(DISTINCT pid) AS pid_cnt,
                MAX(pid) AS latest_pid
            FROM process_samples
            WHERE ts >= ? AND ts <= ?
            GROUP BY proc_id, ts
        ),
        ranked AS (
            SELECT
                proc_id,
                COUNT(*) AS sample_count,
                MAX(pid_cnt) AS distinct_pids,
                MAX(latest_pid) AS latest_pid,
                AVG(cpu_pct) AS avg_cpu,
                MAX(cpu_pct) AS peak_cpu,
                CAST(AVG(mem_bytes) AS INTEGER) AS avg_mem,
                MAX(mem_bytes) AS peak_mem,
                AVG(disk_read_bps) AS avg_read,
                AVG(disk_write_bps) AS avg_write,
                MAX(disk_read_bps + disk_write_bps) AS peak_disk,
                CAST(SUM(disk_read_bps * sample_sec) AS INTEGER) AS est_read,
                CAST(SUM(disk_write_bps * sample_sec) AS INTEGER) AS est_write,
                MAX(ts) AS last_ts
            FROM per_ts
            GROUP BY proc_id
        )
        SELECT
            m.process_key, m.name, m.bundle_id, m.exec_path,
            r.sample_count, r.distinct_pids, r.latest_pid,
            r.avg_cpu, r.peak_cpu, r.avg_mem, r.peak_mem,
            r.avg_read, r.avg_write, r.peak_disk, r.est_read, r.est_write, r.last_ts
        FROM ranked r
        JOIN process_meta m ON m.id = r.proc_id
        ORDER BY \(orderClause)
        LIMIT ?;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let qStmt = stmt else {
            throw HistoryStoreError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(qStmt) }

        sqlite3_bind_int64(qStmt, 1, startTs)
        sqlite3_bind_int64(qStmt, 2, endTs)
        sqlite3_bind_int(qStmt, 3, Int32(max(1, limit)))

        var summaries: [IntervalProcessSummary] = []
        while sqlite3_step(qStmt) == SQLITE_ROW {
            summaries.append(
                IntervalProcessSummary(
                    processKey: readText(qStmt, 0),
                    name: readText(qStmt, 1),
                    bundleIdentifier: readOptionalText(qStmt, 2),
                    executablePath: readText(qStmt, 3),
                    sampleCount: Int(sqlite3_column_int(qStmt, 4)),
                    distinctPIDCount: Int(sqlite3_column_int(qStmt, 5)),
                    latestPID: sqlite3_column_int(qStmt, 6),
                    avgCPUPercent: sqlite3_column_double(qStmt, 7),
                    peakCPUPercent: sqlite3_column_double(qStmt, 8),
                    avgMemoryBytes: UInt64(max(0, sqlite3_column_int64(qStmt, 9))),
                    peakMemoryBytes: UInt64(max(0, sqlite3_column_int64(qStmt, 10))),
                    avgDiskReadBytesPerSec: sqlite3_column_double(qStmt, 11),
                    avgDiskWriteBytesPerSec: sqlite3_column_double(qStmt, 12),
                    peakDiskBytesPerSec: sqlite3_column_double(qStmt, 13),
                    estimatedDiskReadBytes: UInt64(max(0, sqlite3_column_int64(qStmt, 14))),
                    estimatedDiskWriteBytes: UInt64(max(0, sqlite3_column_int64(qStmt, 15))),
                    peakTimestamp: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(qStmt, 16)))
                )
            )
        }
        return summaries
    }

    private func queryProcessTimelineSync(
        processKey: String,
        from: Date,
        to: Date,
        maxPoints: Int
    ) throws -> [ProcessTimelinePoint] {
        guard let db else { return [] }
        let startTs = Int64(from.timeIntervalSince1970)
        let endTs = Int64(to.timeIntervalSince1970)
        guard endTs >= startTs else { return [] }

        guard let procID = lookupMetaIDSync(processKey: processKey) else {
            return []
        }

        let span = max(1, endTs - startTs)
        let bucketSec = max(1, span / Int64(max(1, maxPoints)))

        let sql = """
        WITH per_ts AS (
            SELECT
                ts,
                SUM(cpu_pct) AS cpu_pct,
                SUM(mem_bytes) AS mem_bytes,
                SUM(disk_read_bps) AS disk_read_bps,
                SUM(disk_write_bps) AS disk_write_bps,
                SUM(threads) AS threads,
                COUNT(*) AS inst_cnt
            FROM process_samples
            WHERE proc_id = ? AND ts >= ? AND ts <= ?
            GROUP BY ts
        )
        SELECT
            (ts / \(bucketSec)) * \(bucketSec) AS bucket_ts,
            AVG(cpu_pct),
            MAX(cpu_pct),
            MAX(mem_bytes),
            MAX(disk_read_bps),
            MAX(disk_write_bps),
            MAX(threads),
            MAX(inst_cnt)
        FROM per_ts
        GROUP BY bucket_ts
        ORDER BY bucket_ts ASC;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let qStmt = stmt else {
            throw HistoryStoreError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(qStmt) }

        sqlite3_bind_int64(qStmt, 1, procID)
        sqlite3_bind_int64(qStmt, 2, startTs)
        sqlite3_bind_int64(qStmt, 3, endTs)

        var points: [ProcessTimelinePoint] = []
        while sqlite3_step(qStmt) == SQLITE_ROW {
            points.append(
                ProcessTimelinePoint(
                    timestamp: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(qStmt, 0))),
                    cpuPercent: sqlite3_column_double(qStmt, 1),
                    peakCPUPercent: sqlite3_column_double(qStmt, 2),
                    memoryBytes: UInt64(max(0, sqlite3_column_int64(qStmt, 3))),
                    diskReadBytesPerSec: sqlite3_column_double(qStmt, 4),
                    diskWriteBytesPerSec: sqlite3_column_double(qStmt, 5),
                    threadCount: sqlite3_column_int(qStmt, 6),
                    instanceCount: Int(sqlite3_column_int(qStmt, 7))
                )
            )
        }
        return points
    }

    private func lookupMetaIDSync(processKey: String) -> Int64? {
        if let cached = metaIDCache[processKey] {
            return cached
        }
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id FROM process_meta WHERE process_key = ? LIMIT 1;", -1, &stmt, nil) == SQLITE_OK,
              let qStmt = stmt else {
            return nil
        }
        defer { sqlite3_finalize(qStmt) }
        bindText(qStmt, 1, processKey)
        if sqlite3_step(qStmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(qStmt, 0)
            metaIDCache[processKey] = id
            return id
        }
        return nil
    }

    private func searchRecordedProcessesSync(
        from: Date,
        to: Date,
        query: String,
        limit: Int
    ) throws -> [RecordedProcessDescriptor] {
        guard let db else { return [] }
        let startTs = Int64(from.timeIntervalSince1970)
        let endTs = Int64(to.timeIntervalSince1970)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        let whereFilter = trimmed.isEmpty
            ? "s.ts >= ? AND s.ts <= ?"
            : "s.ts >= ? AND s.ts <= ? AND (LOWER(m.name) LIKE ? OR LOWER(m.process_key) LIKE ? OR LOWER(m.exec_path) LIKE ?)"

        let sql = """
        SELECT
            m.process_key,
            m.name,
            m.bundle_id,
            m.exec_path,
            COUNT(*) AS sample_count,
            MAX(s.cpu_pct) AS peak_cpu,
            MAX(s.mem_bytes) AS peak_mem,
            MAX(s.disk_read_bps + s.disk_write_bps) AS peak_disk
        FROM process_samples s
        JOIN process_meta m ON m.id = s.proc_id
        WHERE \(whereFilter)
        GROUP BY s.proc_id
        ORDER BY peak_cpu DESC, peak_disk DESC, peak_mem DESC
        LIMIT ?;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let qStmt = stmt else {
            throw HistoryStoreError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(qStmt) }

        sqlite3_bind_int64(qStmt, 1, startTs)
        sqlite3_bind_int64(qStmt, 2, endTs)
        if trimmed.isEmpty {
            sqlite3_bind_int(qStmt, 3, Int32(max(1, limit)))
        } else {
            let pattern = "%\(trimmed.lowercased())%"
            bindText(qStmt, 3, pattern)
            bindText(qStmt, 4, pattern)
            bindText(qStmt, 5, pattern)
            sqlite3_bind_int(qStmt, 6, Int32(max(1, limit)))
        }

        var list: [RecordedProcessDescriptor] = []
        while sqlite3_step(qStmt) == SQLITE_ROW {
            list.append(
                RecordedProcessDescriptor(
                    processKey: readText(qStmt, 0),
                    name: readText(qStmt, 1),
                    bundleIdentifier: readOptionalText(qStmt, 2),
                    executablePath: readText(qStmt, 3),
                    sampleCount: Int(sqlite3_column_int(qStmt, 4)),
                    peakCPUPercent: sqlite3_column_double(qStmt, 5),
                    peakMemoryBytes: UInt64(max(0, sqlite3_column_int64(qStmt, 6))),
                    peakDiskBytesPerSec: sqlite3_column_double(qStmt, 7)
                )
            )
        }
        return list
    }

    private func databaseStatsSync() throws -> HistoryDatabaseStats {
        guard let db else { return .empty }
        let sql = """
        SELECT
            (SELECT COUNT(*) FROM system_samples),
            (SELECT COUNT(*) FROM process_samples),
            (SELECT MIN(ts) FROM system_samples),
            (SELECT MAX(ts) FROM system_samples);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let qStmt = stmt else {
            throw HistoryStoreError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(qStmt) }

        var sysCount = 0
        var procCount = 0
        var oldest: Date?
        var newest: Date?

        if sqlite3_step(qStmt) == SQLITE_ROW {
            sysCount = Int(sqlite3_column_int64(qStmt, 0))
            procCount = Int(sqlite3_column_int64(qStmt, 1))
            if sqlite3_column_type(qStmt, 2) != SQLITE_NULL {
                oldest = Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(qStmt, 2)))
            }
            if sqlite3_column_type(qStmt, 3) != SQLITE_NULL {
                newest = Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(qStmt, 3)))
            }
        }

        var fileSize: UInt64 = 0
        if databasePath != ":memory:" {
            let fm = FileManager.default
            for suffix in ["", "-wal", "-shm"] {
                if let attrs = try? fm.attributesOfItem(atPath: databasePath + suffix),
                   let size = attrs[.size] as? NSNumber {
                    fileSize &+= size.uint64Value
                }
            }
        }

        return HistoryDatabaseStats(
            databasePath: databasePath,
            fileSizeBytes: fileSize,
            systemSampleCount: sysCount,
            processSampleCount: procCount,
            oldestTimestamp: oldest,
            newestTimestamp: newest
        )
    }

    private func performMaintenanceSync(retentionDays: Int, downsampleOlderThanHours: Int) throws {
        let now = Int64(Date().timeIntervalSince1970)
        let cutoffDelete = now - Int64(max(1, retentionDays)) * 86_400
        let cutoffRollup = now - Int64(max(1, downsampleOlderThanHours)) * 3_600

        try execSync("BEGIN IMMEDIATE TRANSACTION;")
        do {
            // 1. Prune expired rows beyond retentionDays.
            try execSync("DELETE FROM process_samples WHERE ts < \(cutoffDelete);")
            try execSync("DELETE FROM system_samples WHERE ts < \(cutoffDelete);")

            // 2. Roll up fine-grained system samples older than downsampleOlderThanHours into 60s buckets.
            try execSync("""
            CREATE TEMP TABLE IF NOT EXISTS tmp_sys_rollup AS
            SELECT
                (ts / 60) * 60 AS ts,
                60.0 AS sample_sec,
                AVG(cpu_total) AS cpu_total,
                AVG(cpu_user) AS cpu_user,
                AVG(cpu_sys) AS cpu_sys,
                CAST(MAX(mem_used) AS INTEGER) AS mem_used,
                MAX(mem_pct) AS mem_pct,
                MAX(mem_pressure) AS mem_pressure,
                CAST(MAX(swap_used) AS INTEGER) AS swap_used,
                AVG(disk_read_bps) AS disk_read_bps,
                AVG(disk_write_bps) AS disk_write_bps,
                AVG(net_in_bps) AS net_in_bps,
                AVG(net_out_bps) AS net_out_bps
            FROM system_samples
            WHERE ts < \(cutoffRollup) AND sample_sec < 59.0
            GROUP BY (ts / 60) * 60;

            DELETE FROM system_samples WHERE ts < \(cutoffRollup) AND sample_sec < 59.0;
            INSERT OR REPLACE INTO system_samples SELECT * FROM tmp_sys_rollup;
            DROP TABLE tmp_sys_rollup;
            """)

            // 3. Roll up fine-grained process samples older than downsampleOlderThanHours into 60s buckets.
            try execSync("""
            CREATE TEMP TABLE IF NOT EXISTS tmp_proc_rollup AS
            SELECT
                (ts / 60) * 60 AS ts,
                60.0 AS sample_sec,
                MAX(pid) AS pid,
                proc_id,
                AVG(cpu_pct) AS cpu_pct,
                CAST(MAX(mem_bytes) AS INTEGER) AS mem_bytes,
                AVG(disk_read_bps) AS disk_read_bps,
                AVG(disk_write_bps) AS disk_write_bps,
                MAX(threads) AS threads
            FROM process_samples
            WHERE ts < \(cutoffRollup) AND sample_sec < 59.0
            GROUP BY (ts / 60) * 60, proc_id;

            DELETE FROM process_samples WHERE ts < \(cutoffRollup) AND sample_sec < 59.0;
            INSERT INTO process_samples SELECT * FROM tmp_proc_rollup;
            DROP TABLE tmp_proc_rollup;
            """)

            // 4. Clean up orphaned metadata rows no longer referenced by any sample.
            try execSync("""
            DELETE FROM process_meta
            WHERE id NOT IN (SELECT DISTINCT proc_id FROM process_samples);
            """)

            try execSync("COMMIT;")
        } catch {
            try? execSync("ROLLBACK;")
            throw error
        }

        try? preloadMetaCacheSync()
        try? execSync("PRAGMA wal_checkpoint(PASSIVE);")
    }

    // MARK: - SQLite C Helpers

    private func execSync(_ sql: String) throws {
        guard let db else { throw HistoryStoreError.openFailed("Database handle is closed") }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? lastErrorMessage()
            if let errMsg { sqlite3_free(errMsg) }
            throw HistoryStoreError.executeFailed(msg)
        }
    }

    private func bindText(_ stmt: OpaquePointer, _ idx: Int32, _ value: String) {
        value.withCString { cStr in
            _ = sqlite3_bind_text(stmt, idx, cStr, -1, sqliteTransient)
        }
    }

    private func readText(_ stmt: OpaquePointer, _ col: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: ptr)
    }

    private func readOptionalText(_ stmt: OpaquePointer, _ col: Int32) -> String? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, col) else {
            return nil
        }
        return String(cString: ptr)
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "Unknown SQLite error" }
        return String(cString: sqlite3_errmsg(db))
    }
}
