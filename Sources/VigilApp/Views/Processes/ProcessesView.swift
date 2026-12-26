import AppKit
import VigilCore
import SwiftUI

struct ProcessesView: View {
    @Environment(MonitoringEngine.self) private var engine
    @Environment(AppState.self) private var appState

    @State private var viewMode: ProcessViewMode = .apps
    @State private var sortField: ProcessSortField = .cpu
    @State private var sortAscending: Bool = false
    @State private var searchText: String = ""
    @State private var showWatchedOnly: Bool = false

    @State private var expandedGroupIDs: Set<String> = []
    @State private var collapsedTreePIDs: Set<Int32> = []
    @State private var selectedPID: Int32?

    @State private var actionError: String?
    @State private var pendingTermination: TerminationRequest?
    @FocusState private var isSearchFocused: Bool

    private struct TerminationRequest: Identifiable {
        let id = UUID()
        let process: ProcessSnapshot
        let force: Bool
        let tree: Bool
    }

    private var filteredProcesses: [ProcessSnapshot] {
        var base = engine.latestProcesses
        if showWatchedOnly {
            let watched = engine.settings.watchedProcessKeys
            base = base.filter { watched.contains($0.processKey) }
        }
        return ProcessGrouping.filter(base, query: searchText)
    }

    private var selectedProcess: ProcessSnapshot? {
        guard let pid = selectedPID else { return nil }
        return engine.latestProcesses.first { $0.pid == pid }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top 60-second live sparkline strip
            topSummaryStrip
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            Divider()

            // Controls bar
            controlsToolbar
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

            Divider()

            // Main table + optional right-side Inspector
            HSplitView {
                processListContainer
                    .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)

                if let selected = selectedProcess {
                    ProcessInspectorView(
                        process: selected,
                        onClose: { selectedPID = nil },
                        onOpenHistory: {
                            appState.openHistory(for: selected.processKey, name: selected.displayName)
                        },
                        onRequestTerminate: { force, tree in
                            pendingTermination = TerminationRequest(process: selected, force: force, tree: tree)
                        }
                    )
                    .frame(minWidth: 320, idealWidth: 350, maxWidth: 440, maxHeight: .infinity)
                }
            }
        }
        .onChange(of: appState.searchFocusTrigger) { _, _ in
            if appState.selectedTab == .processes {
                isSearchFocused = true
            }
        }
        .alert("프로세스 종료 확인", isPresented: Binding(
            get: { pendingTermination != nil },
            set: { if !$0 { pendingTermination = nil } }
        ), presenting: pendingTermination) { req in
            Button("취소", role: .cancel) {}
            Button(req.force ? "강제 종료" : "종료", role: .destructive) {
                executeTermination(req)
            }
        } message: { req in
            if req.tree {
                Text("'\(req.process.displayName)' (PID \(req.process.pid)) 및 모든 자식 프로세스를 \(req.force ? "강제 " : "")종료하시겠습니까?")
            } else {
                Text("'\(req.process.displayName)' (PID \(req.process.pid))을(를) \(req.force ? "강제 " : "")종료하시겠습니까?")
            }
        }
        .alert("작업 실패", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
    }

    // MARK: - Top Summary Strip

    private var topSummaryStrip: some View {
        let sys = engine.latestSystem
        let hist = engine.liveSystemHistory

        return HStack(spacing: 10) {
            MetricSummaryCard(
                title: "CPU",
                value: VigilFormat.percent(sys.cpuTotalPercent),
                subtitle: "사용자 \(VigilFormat.percent(sys.cpuUserPercent)) · 시스템 \(VigilFormat.percent(sys.cpuSystemPercent))",
                values: hist.map(\.cpuTotalPercent),
                maxValue: 100,
                primaryColor: .blue,
                isHighlighted: sortField == .cpu
            ) {
                sortField = .cpu
                sortAscending = false
            }

            MetricSummaryCard(
                title: "메모리",
                value: "\(VigilFormat.bytes(sys.memory.usedBytes)) / \(VigilFormat.bytes(sys.memory.totalBytes))",
                subtitle: "압력: \(sys.memory.pressureLevel.label) · 스왑 \(VigilFormat.bytes(sys.memory.swapUsedBytes))",
                values: hist.map { $0.memory.usedPercent },
                maxValue: 100,
                primaryColor: .purple,
                isHighlighted: sortField == .memory
            ) {
                sortField = .memory
                sortAscending = false
            }

            MetricSummaryCard(
                title: "디스크 I/O",
                value: VigilFormat.rate(sys.disk.totalBytesPerSec),
                subtitle: "R \(VigilFormat.rate(sys.disk.readBytesPerSec)) · W \(VigilFormat.rate(sys.disk.writeBytesPerSec))",
                values: hist.map { $0.disk.readBytesPerSec },
                secondaryValues: hist.map { $0.disk.writeBytesPerSec },
                primaryColor: .green,
                secondaryColor: .orange,
                isHighlighted: sortField == .diskTotal || sortField == .diskRead || sortField == .diskWrite
            ) {
                sortField = .diskTotal
                sortAscending = false
            }

            MetricSummaryCard(
                title: "네트워크",
                value: VigilFormat.rate(sys.network.totalBytesPerSec),
                subtitle: "↓ \(VigilFormat.rate(sys.network.bytesInPerSec)) · ↑ \(VigilFormat.rate(sys.network.bytesOutPerSec))",
                values: hist.map { $0.network.bytesInPerSec },
                secondaryValues: hist.map { $0.network.bytesOutPerSec },
                primaryColor: .cyan,
                secondaryColor: .pink
            ) {
                appState.selectedPerformanceSection = .network
                appState.selectedTab = .performance
            }
        }
    }

    // MARK: - Controls Toolbar

    private var controlsToolbar: some View {
        HStack(spacing: 10) {
            Picker("보기", selection: $viewMode) {
                ForEach(ProcessViewMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 175)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                TextField("프로세스 이름, PID, 경로 검색 (⌘F)", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .focused($isSearchFocused)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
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
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
            .frame(minWidth: 200, maxWidth: 320)

            Toggle(isOn: $showWatchedOnly) {
                Label("관심", systemImage: showWatchedOnly ? "star.fill" : "star")
                    .font(.caption)
            }
            .toggleStyle(.button)
            .help("관심 프로세스로 고정된 항목만 보기")

            Spacer()

            Text("\(filteredProcesses.count)개 프로세스")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            Button {
                engine.isUIPaused.toggle()
            } label: {
                Label(engine.isUIPaused ? "재개" : "일시 정지", systemImage: engine.isUIPaused ? "play.fill" : "pause.fill")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .tint(engine.isUIPaused ? .orange : nil)
            .help("화면 갱신만 일시 정지합니다 (백그라운드 기록은 계속 유지됩니다)")
        }
    }

    // MARK: - Process Table

    private var processListContainer: some View {
        VStack(spacing: 0) {
            tableHeader
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    switch viewMode {
                    case .apps:
                        let groups = ProcessGrouping.buildGroups(
                            from: filteredProcesses,
                            sortField: sortField,
                            ascending: sortAscending
                        )
                        ForEach(groups) { group in
                            groupRow(group)
                            if expandedGroupIDs.contains(group.id) || group.processes.count > 1 && !searchText.isEmpty {
                                ForEach(group.processes) { proc in
                                    processRow(proc, indentLevel: 1, hasDisclosure: false, isExpanded: false)
                                }
                            }
                        }

                    case .tree:
                        let rows = ProcessGrouping.buildTree(
                            from: engine.latestProcesses,
                            query: searchText,
                            sortField: sortField,
                            ascending: sortAscending,
                            collapsedPIDs: collapsedTreePIDs
                        )
                        ForEach(rows) { row in
                            processRow(
                                row.process,
                                indentLevel: min(row.depth, 8),
                                hasDisclosure: row.hasChildren,
                                isExpanded: !collapsedTreePIDs.contains(row.process.pid),
                                onToggleDisclosure: {
                                    if collapsedTreePIDs.contains(row.process.pid) {
                                        collapsedTreePIDs.remove(row.process.pid)
                                    } else {
                                        collapsedTreePIDs.insert(row.process.pid)
                                    }
                                }
                            )
                        }

                    case .list:
                        let sorted = ProcessGrouping.sortProcesses(
                            filteredProcesses,
                            by: sortField,
                            ascending: sortAscending
                        )
                        ForEach(sorted) { proc in
                            processRow(proc, indentLevel: 0, hasDisclosure: false, isExpanded: false)
                        }
                    }
                }
            }
        }
    }

    private var tableHeader: some View {
        HStack(spacing: 8) {
            headerButton("프로세스", field: .name, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            headerButton("PID", field: .pid, alignment: .trailing)
                .frame(width: 58, alignment: .trailing)
            headerButton("CPU", field: .cpu, alignment: .trailing)
                .frame(width: 72, alignment: .trailing)
            headerButton("메모리", field: .memory, alignment: .trailing)
                .frame(width: 84, alignment: .trailing)
            headerButton("디스크 읽기", field: .diskRead, alignment: .trailing)
                .frame(width: 88, alignment: .trailing)
            headerButton("디스크 쓰기", field: .diskWrite, alignment: .trailing)
                .frame(width: 88, alignment: .trailing)
            headerButton("스레드", field: .threads, alignment: .trailing)
                .frame(width: 52, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func headerButton(_ title: String, field: ProcessSortField, alignment: Alignment) -> some View {
        Button {
            if sortField == field {
                sortAscending.toggle()
            } else {
                sortField = field
                sortAscending = (field == .name)
            }
        } label: {
            HStack(spacing: 3) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(sortField == field ? Color.accentColor : .secondary)
                if sortField == field {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
                if alignment == .leading { Spacer(minLength: 0) }
            }
            .frame(maxWidth: .infinity, alignment: alignment)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func groupRow(_ group: ProcessGroup) -> some View {
        let isExpanded = expandedGroupIDs.contains(group.id)
        let isSingle = group.processes.count == 1
        let primary = group.processes.first { $0.pid == group.primaryPID } ?? group.processes[0]
        let isSelected = selectedPID == primary.pid
        let isWatched = engine.settings.watchedProcessKeys.contains(primary.processKey)

        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                if !isSingle {
                    Button {
                        if isExpanded {
                            expandedGroupIDs.remove(group.id)
                        } else {
                            expandedGroupIDs.insert(group.id)
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Spacer().frame(width: 18)
                }

                Image(nsImage: AppIconCache.shared.icon(executablePath: group.representativePath, pid: group.primaryPID))
                    .resizable()
                    .frame(width: 16, height: 16)

                Text(group.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)

                if !isSingle {
                    Text("\(group.processes.count)")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.16), in: Capsule())
                        .foregroundStyle(.secondary)
                }

                if isWatched {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.yellow)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text("\(group.primaryPID)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .trailing)

            metricCell(VigilFormat.percent(group.totalCPUPercent), heat: min(1.0, group.totalCPUPercent / 100.0), color: .blue)
                .frame(width: 72, alignment: .trailing)

            metricCell(VigilFormat.bytes(group.totalMemoryBytes), heat: min(1.0, Double(group.totalMemoryBytes) / Double(max(1, engine.hardwareInfo.physicalMemoryBytes)) * 4), color: .purple)
                .frame(width: 84, alignment: .trailing)

            metricCell(VigilFormat.rate(group.totalDiskReadBytesPerSec), heat: min(1.0, group.totalDiskReadBytesPerSec / (20 * 1024 * 1024)), color: .green)
                .frame(width: 88, alignment: .trailing)

            metricCell(VigilFormat.rate(group.totalDiskWriteBytesPerSec), heat: min(1.0, group.totalDiskWriteBytesPerSec / (20 * 1024 * 1024)), color: .orange)
                .frame(width: 88, alignment: .trailing)

            Text("\(group.totalThreads)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            selectedPID = primary.pid
        }
        .onTapGesture(count: 2) {
            if !isSingle {
                if isExpanded { expandedGroupIDs.remove(group.id) } else { expandedGroupIDs.insert(group.id) }
            } else {
                appState.openHistory(for: primary.processKey, name: primary.displayName)
            }
        }
        .contextMenu {
            processContextMenu(for: primary)
        }
    }

    private func processRow(
        _ proc: ProcessSnapshot,
        indentLevel: Int,
        hasDisclosure: Bool,
        isExpanded: Bool,
        onToggleDisclosure: (() -> Void)? = nil
    ) -> some View {
        let isSelected = selectedPID == proc.pid
        let isWatched = engine.settings.watchedProcessKeys.contains(proc.processKey)

        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                if indentLevel > 0 {
                    Spacer().frame(width: CGFloat(indentLevel) * 16)
                }

                if hasDisclosure {
                    Button {
                        onToggleDisclosure?()
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Spacer().frame(width: 18)
                }

                Image(nsImage: AppIconCache.shared.icon(executablePath: proc.executablePath, pid: proc.pid))
                    .resizable()
                    .frame(width: 15, height: 15)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        Text(proc.name)
                            .font(.callout)
                            .lineLimit(1)
                        if isWatched {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.yellow)
                        }
                        if !proc.hasDetailedUsage {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8))
                                .foregroundStyle(.tertiary)
                                .help("시스템 보호 프로세스 (디스크 I/O 등 일부 지표 제한)")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text("\(proc.pid)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .trailing)

            metricCell(VigilFormat.percent(proc.cpuPercent), heat: min(1.0, proc.cpuPercent / 100.0), color: .blue)
                .frame(width: 72, alignment: .trailing)

            metricCell(VigilFormat.bytes(proc.memoryBytes), heat: min(1.0, Double(proc.memoryBytes) / Double(max(1, engine.hardwareInfo.physicalMemoryBytes)) * 4), color: .purple)
                .frame(width: 84, alignment: .trailing)

            metricCell(VigilFormat.rate(proc.diskReadBytesPerSec), heat: min(1.0, proc.diskReadBytesPerSec / (20 * 1024 * 1024)), color: .green)
                .frame(width: 88, alignment: .trailing)

            metricCell(VigilFormat.rate(proc.diskWriteBytesPerSec), heat: min(1.0, proc.diskWriteBytesPerSec / (20 * 1024 * 1024)), color: .orange)
                .frame(width: 88, alignment: .trailing)

            Text("\(proc.threadCount)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4.5)
        .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            selectedPID = proc.pid
        }
        .onTapGesture(count: 2) {
            appState.openHistory(for: proc.processKey, name: proc.displayName)
        }
        .contextMenu {
            processContextMenu(for: proc)
        }
    }

    private func metricCell(_ text: String, heat: Double, color: Color) -> some View {
        let clampedHeat = max(0, min(1, heat))
        return Text(text)
            .font(.caption.monospacedDigit().weight(clampedHeat > 0.25 ? .semibold : .regular))
            .foregroundStyle(clampedHeat > 0.05 ? .primary : .secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(clampedHeat > 0.03 ? color.opacity(0.08 + clampedHeat * 0.26) : Color.clear)
            )
    }

    @ViewBuilder
    private func processContextMenu(for proc: ProcessSnapshot) -> some View {
        Button("상세 정보 열기") {
            selectedPID = proc.pid
        }
        Button("기록에서 시계열 추이 보기") {
            appState.openHistory(for: proc.processKey, name: proc.displayName)
        }
        let isWatched = engine.settings.watchedProcessKeys.contains(proc.processKey)
        Button(isWatched ? "관심 프로세스 해제" : "관심 프로세스 고정 (항상 기록)") {
            engine.settings.toggleWatched(processKey: proc.processKey)
        }
        Divider()
        if !proc.executablePath.isEmpty {
            Button("실행 경로 복사") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(proc.executablePath, forType: .string)
            }
            Button("Finder에서 보기") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: proc.executablePath)])
            }
            Divider()
        }
        Button("종료 (SIGTERM)") {
            pendingTermination = TerminationRequest(process: proc, force: false, tree: false)
        }
        Button("강제 종료 (SIGKILL)") {
            pendingTermination = TerminationRequest(process: proc, force: true, tree: false)
        }
        Button("프로세스 트리 종료") {
            pendingTermination = TerminationRequest(process: proc, force: false, tree: true)
        }
    }

    private func executeTermination(_ req: TerminationRequest) {
        do {
            if req.tree {
                _ = try engine.terminateProcessTree(rootPID: req.process.pid, force: req.force)
            } else {
                try engine.terminateProcess(pid: req.process.pid, force: req.force)
            }
        } catch {
            actionError = error.localizedDescription
        }
    }
}
