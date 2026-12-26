import AppKit
import VigilCore
import SwiftUI

struct ProcessInspectorView: View {
    @Environment(MonitoringEngine.self) private var engine

    let process: ProcessSnapshot
    let onClose: () -> Void
    let onOpenHistory: () -> Void
    let onRequestTerminate: (_ force: Bool, _ tree: Bool) -> Void

    @State private var openFileCount: Int32 = -1
    @State private var openFilePaths: [String] = []
    @State private var isLoadingFiles: Bool = false

    private var series: [LiveProcessSamplePoint] {
        engine.liveSeries(for: process.pid)
    }

    private var isWatched: Bool {
        engine.settings.watchedProcessKeys.contains(process.processKey)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                quickActionButtons
                liveMetricsGrid
                liveChartsSection
                metadataSection
                openFilesSection
            }
            .padding(14)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: process.pid) {
            await loadOpenFiles()
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(nsImage: AppIconCache.shared.icon(executablePath: process.executablePath, pid: process.pid))
                .resizable()
                .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text(process.displayName)
                    .font(.headline)
                    .lineLimit(2)
                Text("PID \(process.pid) · PPID \(process.ppid) · \(process.username)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var quickActionButtons: some View {
        VStack(spacing: 8) {
            Button(action: onOpenHistory) {
                HStack {
                    Image(systemName: "chart.xyaxis.line")
                    Text("기록에서 시계열 추이 보기")
                        .fontWeight(.medium)
                    Spacer()
                    Image(systemName: "arrow.right")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)

            HStack(spacing: 8) {
                Button {
                    engine.settings.toggleWatched(processKey: process.processKey)
                } label: {
                    Label(isWatched ? "관심 고정됨" : "관심 고정", systemImage: isWatched ? "star.fill" : "star")
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(isWatched ? .yellow : nil)

                Menu {
                    Button("종료 (SIGTERM)") { onRequestTerminate(false, false) }
                    Button("강제 종료 (SIGKILL)") { onRequestTerminate(true, false) }
                    Divider()
                    Button("프로세스 트리 종료") { onRequestTerminate(false, true) }
                    Button("프로세스 트리 강제 종료") { onRequestTerminate(true, true) }
                } label: {
                    Label("종료", systemImage: "xmark.octagon")
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                }
                .menuStyle(.borderedButton)
                .tint(.red)
            }
        }
    }

    private var liveMetricsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            StatPill(label: "CPU 사용률", value: VigilFormat.percent(process.cpuPercent), valueColor: .blue)
            StatPill(label: "물리 메모리", value: VigilFormat.bytes(process.memoryBytes), valueColor: .purple)
            StatPill(label: "디스크 읽기", value: VigilFormat.rate(process.diskReadBytesPerSec), valueColor: .green)
            StatPill(label: "디스크 쓰기", value: VigilFormat.rate(process.diskWriteBytesPerSec), valueColor: .orange)
            StatPill(label: "누적 읽기", value: VigilFormat.bytes(process.totalDiskReadBytes))
            StatPill(label: "누적 쓰기", value: VigilFormat.bytes(process.totalDiskWriteBytes))
        }
    }

    private var liveChartsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("실시간 60초 추이")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            chartCard(
                title: "CPU (%)",
                current: VigilFormat.percent(process.cpuPercent),
                values: series.map(\.cpuPercent),
                color: .blue
            )

            chartCard(
                title: "메모리",
                current: VigilFormat.bytes(process.memoryBytes),
                values: series.map { Double($0.memoryBytes) },
                color: .purple
            )

            chartCard(
                title: "디스크 I/O (읽기/쓰기)",
                current: VigilFormat.rate(process.diskTotalBytesPerSec),
                values: series.map(\.diskReadBytesPerSec),
                secondary: series.map(\.diskWriteBytesPerSec),
                color: .green,
                secondaryColor: .orange
            )
        }
    }

    private func chartCard(
        title: String,
        current: String,
        values: [Double],
        secondary: [Double]? = nil,
        color: Color,
        secondaryColor: Color = .orange
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(current)
                    .font(.caption2.monospacedDigit().weight(.semibold))
            }
            MiniSparklineView(
                values: values,
                secondaryValues: secondary,
                primaryColor: color,
                secondaryColor: secondaryColor,
                showGrid: true
            )
            .frame(height: 44)
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
    }

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("프로세스 정보")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            infoRow("스레드", "\(process.threadCount)")
            infoRow("RSS 메모리", VigilFormat.bytes(process.residentBytes))
            if let bundleId = process.bundleIdentifier {
                infoRow("번들 ID", bundleId)
            }
            if process.startTime > 0 {
                infoRow("시작 시각", VigilFormat.mediumDateTime(Date(timeIntervalSince1970: process.startTime)))
            }
            if !process.executablePath.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("실행 경로")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(process.executablePath)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .foregroundStyle(.primary)
                }
            }
            if !process.commandLine.isEmpty && process.commandLine != process.executablePath {
                VStack(alignment: .leading, spacing: 2) {
                    Text("명령줄")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(process.commandLine)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(4)
                }
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
    }

    private var openFilesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("열린 파일\(openFileCount >= 0 ? " (\(openFileCount))" : "")")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task { await loadOpenFiles() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if isLoadingFiles {
                ProgressView()
                    .controlSize(.small)
            } else if openFilePaths.isEmpty {
                Text("조회 가능한 열린 파일이 없거나 권한이 제한된 프로세스입니다.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(openFilePaths.prefix(20), id: \.self) { path in
                        Text(path)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    if openFilePaths.count > 20 {
                        Text("외 \(openFilePaths.count - 20)개...")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption2.monospacedDigit())
                .textSelection(.enabled)
        }
    }

    private func loadOpenFiles() async {
        isLoadingFiles = true
        let result = await engine.inspectProcessOpenFiles(pid: process.pid)
        openFileCount = result.count
        openFilePaths = result.paths
        isLoadingFiles = false
    }
}
