import VigilCore
import SwiftUI

struct HistoryView: View {
    @Environment(MonitoringEngine.self) private var engine
    @Environment(AppState.self) private var appState

    @State private var timeRange: TimeRangePreset = .last1Hour
    @State private var selectedMetric: HistoryMetric = .cpu
    @State private var topSort: HistoryTopSort = .cpuAvg
    @State private var selectedWindow: ClosedRange<Date>?

    @State private var queryStart: Date = Date().addingTimeInterval(-3600)
    @State private var queryEnd: Date = Date()
    @State private var systemTimeline: [SystemHistoryPoint] = []
    @State private var topProcesses: [IntervalProcessSummary] = []

    @State private var processSearchText: String = ""
    @State private var searchedProcesses: [RecordedProcessDescriptor] = []

    @State private var focusedProcessKey: String?
    @State private var focusedProcessName: String?
    @State private var focusedProcessPath: String = ""
    @State private var processTimeline: [ProcessTimelinePoint] = []

    @State private var dbStats: HistoryDatabaseStats = .empty
    @State private var isLoading: Bool = false
    @State private var autoRefresh: Bool = true
    @FocusState private var isSearchFocused: Bool

    private var effectiveInterval: ClosedRange<Date> {
        selectedWindow ?? (queryStart...queryEnd)
    }

    var body: some View {
        VStack(spacing: 0) {
            topControlBar
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            Divider()

            // Upper section: Interactive System Timeline
            systemTimelineCard
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            Divider()

            // Lower section: Split between [Interval Top Processes] and [Single-Process Detailed Timeline]
            HSplitView {
                intervalTopProcessesPane
                    .frame(minWidth: 420, idealWidth: 480, maxWidth: .infinity, maxHeight: .infinity)

                processDrillDownPane
                    .frame(minWidth: 400, idealWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            consumePendingFocusIfNeeded()
            await reloadAll()
        }
        .onChange(of: appState.historyFocusTrigger) { _, _ in
            consumePendingFocusIfNeeded()
            Task { await reloadFocusedProcess() }
        }
        .onChange(of: appState.searchFocusTrigger) { _, _ in
            if appState.selectedTab == .history {
                isSearchFocused = true
            }
        }
        .onChange(of: timeRange) { _, _ in
            selectedWindow = nil
            Task { await reloadAll() }
        }
        .onChange(of: topSort) { _, _ in
            Task { await reloadTopProcesses() }
        }
        .onChange(of: selectedMetric) { _, newMetric in
            // Auto-align default sort to match chosen metric for convenience.
            switch newMetric {
            case .cpu: topSort = .cpuAvg
            case .memory: topSort = .memoryPeak
            case .diskIO: topSort = .diskTotalBytes
            case .network: break
            }
        }
        .onChange(of: engine.lastSampleDate) { _, _ in
            guard autoRefresh, selectedWindow == nil, !isLoading else { return }
            // Refresh smoothly every ~4 seconds while on short ranges.
            if timeRange == .last15Minutes || timeRange == .last1Hour {
                let sec = Int(Date().timeIntervalSince1970)
                if sec % 4 == 0 {
                    Task { await reloadAll(silent: true) }
                }
            }
        }
    }

    // MARK: - Top Control Bar

    private var topControlBar: some View {
        HStack(spacing: 10) {
            // Time range presets
            HStack(spacing: 4) {
                ForEach(TimeRangePreset.allCases) { preset in
                    Button {
                        timeRange = preset
                    } label: {
                        Text(preset.rawValue)
                            .font(.caption.weight(timeRange == preset ? .semibold : .regular))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(timeRange == preset ? Color.accentColor : Color.secondary.opacity(0.12))
                            )
                            .foregroundStyle(timeRange == preset ? .white : .primary)
                            .contentShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().frame(height: 18)

            Picker("지표", selection: $selectedMetric) {
                ForEach(HistoryMetric.allCases) { metric in
                    Text(metric.rawValue).tag(metric)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)

            Spacer()

            if let oldest = dbStats.oldestTimestamp {
                Text("보관 시작: \(VigilFormat.mediumDateTime(oldest))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Toggle("실시간", isOn: $autoRefresh)
                .toggleStyle(.checkbox)
                .font(.caption)

            Button {
                Task { await reloadAll() }
            } label: {
                Label("새로 고침", systemImage: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    // MARK: - System Timeline Card

    private var systemTimelineCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("시스템 \(selectedMetric.rawValue) 추이")
                    .font(.headline)
                Text("그래프 위를 클릭하거나 드래그하면 해당 시점/구간의 상위 프로세스를 조회합니다")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()

                if let win = selectedWindow {
                    HStack(spacing: 6) {
                        Image(systemName: "scope")
                            .foregroundStyle(Color.accentColor)
                            .font(.caption)
                        Text("\(VigilFormat.mediumDateTime(win.lowerBound)) ~ \(VigilFormat.shortTime(win.upperBound))")
                            .font(.caption.monospacedDigit().weight(.semibold))
                        Button("초기화") {
                            selectedWindow = nil
                            Task {
                                await reloadTopProcesses()
                                await reloadFocusedProcess()
                            }
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
            }

            InteractiveTimelineChart(
                points: chartPointsForSystemMetric(),
                domainStart: queryStart,
                domainEnd: queryEnd,
                primaryLabel: metricPrimaryLabel,
                secondaryLabel: metricSecondaryLabel,
                primaryColor: metricPrimaryColor,
                secondaryColor: metricSecondaryColor,
                fixedMaxValue: (selectedMetric == .cpu || selectedMetric == .memory) ? 100.0 : nil,
                valueFormatter: metricValueFormatter,
                selectedRange: selectedWindow,
                clickRadiusSeconds: timeRange.defaultClickWindowSeconds,
                expectedStepSeconds: engine.settings.samplingInterval.rawValue
            ) { newRange in
                selectedWindow = newRange
                Task {
                    await reloadTopProcesses()
                    await reloadFocusedProcess()
                }
            }
            .frame(height: 175)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
    }

    // MARK: - Left Bottom: Interval Top Processes

    private var intervalTopProcessesPane: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack {
                    Text(selectedWindow == nil ? "전체 범위 리소스 상위 프로세스" : "선택 구간 리소스 상위 프로세스")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Picker("정렬", selection: $topSort) {
                        ForEach(HistoryTopSort.allCases) { opt in
                            Text(opt.rawValue).tag(opt)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 130)
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    TextField("기록된 프로세스 이름으로 찾기 (예: WindowServer, Chrome, mds)", text: $processSearchText)
                        .textFieldStyle(.plain)
                        .font(.caption)
                        .focused($isSearchFocused)
                        .onChange(of: processSearchText) { _, newValue in
                            Task { await runProcessSearch(query: newValue) }
                        }
                    if !processSearchText.isEmpty {
                        Button {
                            processSearchText = ""
                            searchedProcesses = []
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
            }
            .padding(10)

            Divider()

            if !processSearchText.trimmingCharacters(in: .whitespaces).isEmpty {
                // Search results list
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if searchedProcesses.isEmpty {
                            Text("해당 기간에 일치하는 프로세스 기록이 없습니다.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(24)
                        } else {
                            ForEach(searchedProcesses) { desc in
                                searchedProcessRow(desc)
                            }
                        }
                    }
                }
            } else {
                // Interval top processes header + table
                HStack(spacing: 6) {
                    Text("프로세스")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("평균/최대 CPU")
                        .frame(width: 96, alignment: .trailing)
                    Text("최대 메모리")
                        .frame(width: 78, alignment: .trailing)
                    Text("디스크 읽기")
                        .frame(width: 76, alignment: .trailing)
                    Text("디스크 쓰기")
                        .frame(width: 76, alignment: .trailing)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(nsColor: .windowBackgroundColor))

                Divider()

                ScrollView {
                    LazyVStack(spacing: 0) {
                        if topProcesses.isEmpty {
                            Text("선택한 구간에 기록된 프로세스 데이터가 없습니다.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(24)
                        } else {
                            ForEach(topProcesses) { item in
                                topProcessRow(item)
                            }
                        }
                    }
                }
            }
        }
    }

    private func topProcessRow(_ item: IntervalProcessSummary) -> some View {
        let isSelected = focusedProcessKey == item.processKey
        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(nsImage: AppIconCache.shared.icon(executablePath: item.executablePath, pid: item.latestPID))
                    .resizable()
                    .frame(width: 15, height: 15)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text("\(item.sampleCount)샘플 · 최대 \(item.distinctPIDCount) PID")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 1) {
                Text(VigilFormat.percent(item.avgCPUPercent))
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.blue)
                Text("최대 \(VigilFormat.percent(item.peakCPUPercent))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 96, alignment: .trailing)

            Text(VigilFormat.bytes(item.peakMemoryBytes))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.purple)
                .frame(width: 78, alignment: .trailing)

            VStack(alignment: .trailing, spacing: 1) {
                Text(VigilFormat.bytes(item.estimatedDiskReadBytes))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(item.estimatedDiskReadBytes > 0 ? .green : .secondary)
                Text(VigilFormat.rate(item.avgDiskReadBytesPerSec))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 76, alignment: .trailing)

            VStack(alignment: .trailing, spacing: 1) {
                Text(VigilFormat.bytes(item.estimatedDiskWriteBytes))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(item.estimatedDiskWriteBytes > 0 ? .orange : .secondary)
                Text(VigilFormat.rate(item.avgDiskWriteBytesPerSec))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 76, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            selectProcess(key: item.processKey, name: item.name, path: item.executablePath)
        }
    }

    private func searchedProcessRow(_ desc: RecordedProcessDescriptor) -> some View {
        let isSelected = focusedProcessKey == desc.processKey
        return HStack(spacing: 8) {
            Image(nsImage: AppIconCache.shared.icon(executablePath: desc.executablePath))
                .resizable()
                .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(desc.name)
                    .font(.callout.weight(.medium))
                Text(desc.executablePath.isEmpty ? desc.processKey : desc.executablePath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text("최대 CPU \(VigilFormat.percent(desc.peakCPUPercent))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.blue)
                Text("메모리 \(VigilFormat.bytes(desc.peakMemoryBytes)) · IO \(VigilFormat.rate(desc.peakDiskBytesPerSec))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            selectProcess(key: desc.processKey, name: desc.name, path: desc.executablePath)
        }
    }

    // MARK: - Right Bottom: Specific Process Detailed Timeline

    private var processDrillDownPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let key = focusedProcessKey {
                    let displayName = focusedProcessName ?? key
                    let isWatched = engine.settings.watchedProcessKeys.contains(key)

                    HStack(alignment: .center, spacing: 8) {
                        Image(nsImage: AppIconCache.shared.icon(executablePath: focusedProcessPath))
                            .resizable()
                            .frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(displayName)
                                .font(.headline)
                                .lineLimit(1)
                            Text(focusedProcessPath.isEmpty ? key : focusedProcessPath)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button {
                            engine.settings.toggleWatched(processKey: key)
                        } label: {
                            Label(isWatched ? "고정됨" : "항상 기록", systemImage: isWatched ? "star.fill" : "star")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(isWatched ? .yellow : nil)
                    }

                    // Summary stats for this process in the current range
                    let peakCPUPoint = processTimeline.max(by: { $0.peakCPUPercent < $1.peakCPUPercent })
                    let peakMemPoint = processTimeline.max(by: { $0.memoryBytes < $1.memoryBytes })
                    let peakDiskPoint = processTimeline.max(by: { $0.diskTotalBytesPerSec < $1.diskTotalBytesPerSec })

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        StatPill(
                            label: "최대 CPU\(peakCPUPoint.map { " (\($0.timestamp.formatted(date: .omitted, time: .shortened)))" } ?? "")",
                            value: VigilFormat.percent(peakCPUPoint?.peakCPUPercent ?? 0),
                            valueColor: .blue
                        )
                        StatPill(
                            label: "최대 메모리",
                            value: VigilFormat.bytes(peakMemPoint?.memoryBytes ?? 0),
                            valueColor: .purple
                        )
                        StatPill(
                            label: "최대 디스크 I/O\(peakDiskPoint.map { " (\($0.timestamp.formatted(date: .omitted, time: .shortened)))" } ?? "")",
                            value: VigilFormat.rate(peakDiskPoint?.diskTotalBytesPerSec ?? 0),
                            valueColor: .orange
                        )
                    }

                    processMetricChartCard(
                        title: "CPU 사용률 (%)",
                        points: processTimeline.map {
                            TimelineChartPoint(timestamp: $0.timestamp, primary: $0.peakCPUPercent, secondary: nil)
                        },
                        domainStart: queryStart,
                        domainEnd: queryEnd,
                        primaryLabel: "CPU",
                        primaryColor: .blue,
                        formatter: { VigilFormat.percent($0) }
                    )

                    processMetricChartCard(
                        title: "메모리 사용량",
                        points: processTimeline.map {
                            TimelineChartPoint(timestamp: $0.timestamp, primary: Double($0.memoryBytes), secondary: nil)
                        },
                        domainStart: queryStart,
                        domainEnd: queryEnd,
                        primaryLabel: "메모리",
                        primaryColor: .purple,
                        formatter: { VigilFormat.bytes($0) }
                    )

                    processMetricChartCard(
                        title: "디스크 I/O (읽기 · 쓰기 속도)",
                        points: processTimeline.map {
                            TimelineChartPoint(
                                timestamp: $0.timestamp,
                                primary: $0.diskReadBytesPerSec,
                                secondary: $0.diskWriteBytesPerSec
                            )
                        },
                        domainStart: queryStart,
                        domainEnd: queryEnd,
                        primaryLabel: "읽기",
                        secondaryLabel: "쓰기",
                        primaryColor: .green,
                        secondaryColor: .orange,
                        formatter: { VigilFormat.rate($0) }
                    )
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "chart.xyaxis.line")
                            .font(.system(size: 32))
                            .foregroundStyle(.secondary)
                        Text("특정 프로세스 시계열 상세 추적")
                            .font(.headline)
                        Text("왼쪽 목록에서 프로세스를 클릭하거나 이름을 검색하면,\n해당 프로세스의 시간대별 CPU · 메모리 · 디스크 I/O 추이를 확인할 수 있습니다.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 280)
                }
            }
            .padding(12)
        }
    }

    private func processMetricChartCard(
        title: String,
        points: [TimelineChartPoint],
        domainStart: Date,
        domainEnd: Date,
        primaryLabel: String,
        secondaryLabel: String? = nil,
        primaryColor: Color,
        secondaryColor: Color = .orange,
        formatter: @escaping (Double) -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let sec = secondaryLabel {
                    HStack(spacing: 8) {
                        Label(primaryLabel, systemImage: "circle.fill")
                            .font(.caption2)
                            .foregroundStyle(primaryColor)
                        Label(sec, systemImage: "circle.fill")
                            .font(.caption2)
                            .foregroundStyle(secondaryColor)
                    }
                }
            }

            InteractiveTimelineChart(
                points: points,
                domainStart: domainStart,
                domainEnd: domainEnd,
                primaryLabel: primaryLabel,
                secondaryLabel: secondaryLabel,
                primaryColor: primaryColor,
                secondaryColor: secondaryColor,
                valueFormatter: formatter,
                selectedRange: selectedWindow,
                clickRadiusSeconds: timeRange.defaultClickWindowSeconds,
                expectedStepSeconds: engine.settings.samplingInterval.rawValue
            ) { newRange in
                selectedWindow = newRange
                Task { await reloadTopProcesses() }
            }
            .frame(height: 112)
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
    }

    // MARK: - Chart Mapping Helpers

    private func chartPointsForSystemMetric() -> [TimelineChartPoint] {
        systemTimeline.map { pt in
            switch selectedMetric {
            case .cpu:
                return TimelineChartPoint(timestamp: pt.timestamp, primary: pt.cpuTotalPercent, secondary: pt.cpuSystemPercent)
            case .memory:
                return TimelineChartPoint(timestamp: pt.timestamp, primary: pt.memoryUsedPercent, secondary: nil)
            case .diskIO:
                return TimelineChartPoint(timestamp: pt.timestamp, primary: pt.diskReadBytesPerSec, secondary: pt.diskWriteBytesPerSec)
            case .network:
                return TimelineChartPoint(timestamp: pt.timestamp, primary: pt.netInBytesPerSec, secondary: pt.netOutBytesPerSec)
            }
        }
    }

    private var metricPrimaryLabel: String {
        switch selectedMetric {
        case .cpu: return "전체 CPU"
        case .memory: return "메모리"
        case .diskIO: return "읽기"
        case .network: return "수신"
        }
    }

    private var metricSecondaryLabel: String? {
        switch selectedMetric {
        case .cpu: return "시스템"
        case .memory: return nil
        case .diskIO: return "쓰기"
        case .network: return "송신"
        }
    }

    private var metricPrimaryColor: Color {
        switch selectedMetric {
        case .cpu: return .blue
        case .memory: return .purple
        case .diskIO: return .green
        case .network: return .cyan
        }
    }

    private var metricSecondaryColor: Color {
        switch selectedMetric {
        case .cpu: return .orange
        case .memory: return .pink
        case .diskIO: return .orange
        case .network: return .pink
        }
    }

    private var metricValueFormatter: (Double) -> String {
        switch selectedMetric {
        case .cpu, .memory:
            return { VigilFormat.percent($0) }
        case .diskIO, .network:
            return { VigilFormat.rate($0) }
        }
    }

    // MARK: - Data Loading

    private func consumePendingFocusIfNeeded() {
        if let key = appState.historyFocusProcessKey {
            focusedProcessKey = key
            focusedProcessName = appState.historyFocusProcessName
            if let live = engine.latestProcesses.first(where: { $0.processKey == key }) {
                focusedProcessPath = live.executablePath
            }
        }
    }

    private func selectProcess(key: String, name: String, path: String) {
        focusedProcessKey = key
        focusedProcessName = name
        focusedProcessPath = path
        Task { await reloadFocusedProcess() }
    }

    private func reloadAll(silent: Bool = false) async {
        if !silent { isLoading = true }
        defer { if !silent { isLoading = false } }

        let end = Date()
        let start = end.addingTimeInterval(-timeRange.durationSeconds)
        queryStart = start
        queryEnd = end

        async let sysTask = engine.historyStore.querySystemTimeline(from: start, to: end, maxPoints: 360)
        async let statsTask = engine.historyStore.databaseStats()

        let interval = effectiveInterval
        async let topTask = engine.historyStore.queryTopProcesses(
            from: interval.lowerBound,
            to: interval.upperBound,
            sortBy: topSort,
            limit: 60
        )

        if let sys = try? await sysTask {
            systemTimeline = sys
        }
        if let stats = try? await statsTask {
            dbStats = stats
        }
        if let top = try? await topTask {
            topProcesses = top
            if focusedProcessKey == nil, let first = top.first {
                focusedProcessKey = first.processKey
                focusedProcessName = first.name
                focusedProcessPath = first.executablePath
            }
        }

        await reloadFocusedProcess()
    }

    private func reloadTopProcesses() async {
        let interval = effectiveInterval
        if let top = try? await engine.historyStore.queryTopProcesses(
            from: interval.lowerBound,
            to: interval.upperBound,
            sortBy: topSort,
            limit: 60
        ) {
            topProcesses = top
        }
    }

    private func reloadFocusedProcess() async {
        guard let key = focusedProcessKey else {
            processTimeline = []
            return
        }
        if let pts = try? await engine.historyStore.queryProcessTimeline(
            processKey: key,
            from: queryStart,
            to: queryEnd,
            maxPoints: 300
        ) {
            processTimeline = pts
        }
    }

    private func runProcessSearch(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchedProcesses = []
            return
        }
        if let found = try? await engine.historyStore.searchRecordedProcesses(
            from: queryStart,
            to: queryEnd,
            query: trimmed,
            limit: 40
        ) {
            searchedProcesses = found
        }
    }
}
