import VigilCore
import SwiftUI

struct PerformanceView: View {
    @Environment(MonitoringEngine.self) private var engine
    @Environment(AppState.self) private var appState

    var body: some View {
        HSplitView {
            resourceSidebar
                .frame(minWidth: 210, idealWidth: 230, maxWidth: 270, maxHeight: .infinity)

            ScrollView {
                detailPane
                    .padding(18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Left Resource List

    private var resourceSidebar: some View {
        let sys = engine.latestSystem
        let hist = engine.liveSystemHistory

        return ScrollView {
            VStack(spacing: 8) {
                resourceRow(
                    section: .cpu,
                    headline: VigilFormat.percent(sys.cpuTotalPercent),
                    subline: "\(engine.hardwareInfo.logicalCoreCount)코어",
                    values: hist.map(\.cpuTotalPercent),
                    maxVal: 100,
                    color: .blue
                )

                resourceRow(
                    section: .memory,
                    headline: VigilFormat.bytes(sys.memory.usedBytes),
                    subline: "\(VigilFormat.percent(sys.memory.usedPercent, decimals: 0)) · \(sys.memory.pressureLevel.label)",
                    values: hist.map { $0.memory.usedPercent },
                    maxVal: 100,
                    color: .purple
                )

                resourceRow(
                    section: .disk,
                    headline: VigilFormat.rate(sys.disk.totalBytesPerSec),
                    subline: "R \(VigilFormat.rate(sys.disk.readBytesPerSec))",
                    values: hist.map { $0.disk.readBytesPerSec },
                    secondary: hist.map { $0.disk.writeBytesPerSec },
                    color: .green,
                    secondaryColor: .orange
                )

                resourceRow(
                    section: .network,
                    headline: VigilFormat.rate(sys.network.totalBytesPerSec),
                    subline: "↓ \(VigilFormat.rate(sys.network.bytesInPerSec))",
                    values: hist.map { $0.network.bytesInPerSec },
                    secondary: hist.map { $0.network.bytesOutPerSec },
                    color: .cyan,
                    secondaryColor: .pink
                )
            }
            .padding(10)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }

    private func resourceRow(
        section: PerformanceSection,
        headline: String,
        subline: String,
        values: [Double],
        secondary: [Double]? = nil,
        maxVal: Double? = nil,
        color: Color,
        secondaryColor: Color = .orange
    ) -> some View {
        let isSelected = appState.selectedPerformanceSection == section
        return Button {
            appState.selectedPerformanceSection = section
        } label: {
            HStack(spacing: 10) {
                MiniSparklineView(
                    values: values,
                    secondaryValues: secondary,
                    maxValue: maxVal,
                    primaryColor: color,
                    secondaryColor: secondaryColor,
                    fillOpacity: 0.25,
                    lineWidth: 1.4
                )
                .frame(width: 58, height: 34)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(color.opacity(0.35), lineWidth: 0.8))

                VStack(alignment: .leading, spacing: 2) {
                    Text(section.rawValue)
                        .font(.callout.weight(.semibold))
                    Text(headline)
                        .font(.caption.monospacedDigit().weight(.medium))
                    Text(subline)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Detail Panes

    @ViewBuilder
    private var detailPane: some View {
        switch appState.selectedPerformanceSection {
        case .cpu:
            cpuDetailView
        case .memory:
            memoryDetailView
        case .disk:
            diskDetailView
        case .network:
            networkDetailView
        }
    }

    private var cpuDetailView: some View {
        let sys = engine.latestSystem
        let hist = engine.liveSystemHistory
        let hw = engine.hardwareInfo

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("CPU")
                    .font(.title2.bold())
                Spacer()
                Text(hw.cpuBrand)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            // Large 60s CPU chart
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("전체 사용률", systemImage: "circle.fill")
                        .font(.caption)
                        .foregroundStyle(.blue)
                    Label("커널(시스템)", systemImage: "circle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Text("최근 60초 · \(VigilFormat.percent(sys.cpuTotalPercent))")
                        .font(.caption.monospacedDigit().weight(.semibold))
                }
                MiniSparklineView(
                    values: hist.map(\.cpuTotalPercent),
                    secondaryValues: hist.map(\.cpuSystemPercent),
                    maxValue: 100,
                    primaryColor: .blue,
                    secondaryColor: .orange,
                    fillOpacity: 0.24,
                    lineWidth: 2,
                    showGrid: true
                )
                .frame(height: 170)
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.16), lineWidth: 1))

            // Core summary stats
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                StatPill(label: "전체 사용률", value: VigilFormat.percent(sys.cpuTotalPercent), valueColor: .blue)
                StatPill(label: "사용자 / 시스템", value: "\(VigilFormat.percent(sys.cpuUserPercent)) / \(VigilFormat.percent(sys.cpuSystemPercent))")
                StatPill(label: "로드 애버리지", value: sys.loadAverage.map { String(format: "%.2f", $0) }.joined(separator: " "))
                StatPill(label: "업타임", value: VigilFormat.uptime(sys.uptimeSeconds))
                StatPill(label: "프로세스", value: "\(sys.processCount)")
                StatPill(label: "스레드", value: "\(sys.threadCount)")
                if hw.performanceCoreCount > 0 || hw.efficiencyCoreCount > 0 {
                    StatPill(label: "코어 구성", value: "P \(hw.performanceCoreCount) · E \(hw.efficiencyCoreCount)")
                } else {
                    StatPill(label: "논리 코어", value: "\(hw.logicalCoreCount)")
                }
                StatPill(label: "OS", value: hw.osVersionString)
            }

            // Per-core load grid
            if !sys.perCoreUsage.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("코어별 실시간 부하")
                        .font(.headline)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                        ForEach(sys.perCoreUsage) { core in
                            coreTile(core)
                        }
                    }
                }
            }
        }
    }

    private func coreTile(_ core: CoreUsage) -> some View {
        let color: Color = core.cluster == .performance ? .blue : (core.cluster == .efficiency ? .teal : .accentColor)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("코어 \(core.index)")
                    .font(.caption.weight(.semibold))
                Text(core.cluster.rawValue)
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(color.opacity(0.18), in: Capsule())
                    .foregroundStyle(color)
                Spacer()
                Text(VigilFormat.percent(core.totalPercent, decimals: 0))
                    .font(.caption.monospacedDigit().weight(.semibold))
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.secondary.opacity(0.15))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(color)
                        .frame(width: geo.size.width * CGFloat(min(1, core.totalPercent / 100.0)))
                }
            }
            .frame(height: 8)

            Text("U \(VigilFormat.percent(core.userPercent, decimals: 0)) · S \(VigilFormat.percent(core.systemPercent, decimals: 0))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(9)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
    }

    private var memoryDetailView: some View {
        let mem = engine.latestSystem.memory
        let hist = engine.liveSystemHistory
        let pressureColor: Color = mem.pressureLevel == .normal ? .green : (mem.pressureLevel == .warning ? .orange : .red)

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("메모리")
                    .font(.title2.bold())
                Spacer()
                Text("총 \(VigilFormat.bytes(mem.totalBytes))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("메모리 사용률 (최근 60초)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(VigilFormat.bytes(mem.usedBytes)) (\(VigilFormat.percent(mem.usedPercent)))")
                        .font(.caption.monospacedDigit().weight(.semibold))
                }
                MiniSparklineView(
                    values: hist.map { $0.memory.usedPercent },
                    maxValue: 100,
                    primaryColor: .purple,
                    fillOpacity: 0.24,
                    lineWidth: 2,
                    showGrid: true
                )
                .frame(height: 170)
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.16), lineWidth: 1))

            // Memory composition bar
            VStack(alignment: .leading, spacing: 8) {
                Text("메모리 구성")
                    .font(.headline)

                let total = max(1.0, Double(mem.totalBytes))
                let appBytes = mem.usedBytes >= (mem.wiredBytes + mem.compressedBytes)
                    ? mem.usedBytes - mem.wiredBytes - mem.compressedBytes : 0

                GeometryReader { geo in
                    HStack(spacing: 1) {
                        Rectangle().fill(Color.purple)
                            .frame(width: geo.size.width * CGFloat(Double(appBytes) / total))
                        Rectangle().fill(Color.orange)
                            .frame(width: geo.size.width * CGFloat(Double(mem.wiredBytes) / total))
                        Rectangle().fill(Color.pink)
                            .frame(width: geo.size.width * CGFloat(Double(mem.compressedBytes) / total))
                        Rectangle().fill(Color.blue.opacity(0.45))
                            .frame(width: geo.size.width * CGFloat(min(Double(mem.cachedFilesBytes), Double(mem.freeBytes)) / total))
                        Rectangle().fill(Color.secondary.opacity(0.14))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .frame(height: 18)

                HStack(spacing: 14) {
                    legendDot("앱 메모리", VigilFormat.bytes(appBytes), .purple)
                    legendDot("Wired", VigilFormat.bytes(mem.wiredBytes), .orange)
                    legendDot("압축됨", VigilFormat.bytes(mem.compressedBytes), .pink)
                    legendDot("캐시 파일", VigilFormat.bytes(mem.cachedFilesBytes), .blue.opacity(0.6))
                }
                .font(.caption)
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.16), lineWidth: 1))

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                StatPill(label: "사용 중", value: VigilFormat.bytes(mem.usedBytes), valueColor: .purple)
                StatPill(label: "여유 / 사용 가능", value: VigilFormat.bytes(mem.freeBytes))
                StatPill(label: "메모리 압력", value: mem.pressureLevel.label, valueColor: pressureColor)
                StatPill(label: "스왑 사용량", value: "\(VigilFormat.bytes(mem.swapUsedBytes)) / \(VigilFormat.bytes(mem.swapTotalBytes))")
            }
        }
    }

    private var diskDetailView: some View {
        let disk = engine.latestSystem.disk
        let hist = engine.liveSystemHistory

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("디스크 I/O")
                    .font(.title2.bold())
                Spacer()
                Text("합계 \(VigilFormat.rate(disk.totalBytesPerSec))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("읽기 \(VigilFormat.rate(disk.readBytesPerSec))", systemImage: "circle.fill")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.green)
                    Label("쓰기 \(VigilFormat.rate(disk.writeBytesPerSec))", systemImage: "circle.fill")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.orange)
                    Spacer()
                }
                MiniSparklineView(
                    values: hist.map { $0.disk.readBytesPerSec },
                    secondaryValues: hist.map { $0.disk.writeBytesPerSec },
                    primaryColor: .green,
                    secondaryColor: .orange,
                    fillOpacity: 0.24,
                    lineWidth: 2,
                    showGrid: true
                )
                .frame(height: 170)
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.16), lineWidth: 1))

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                StatPill(label: "읽기 속도", value: VigilFormat.rate(disk.readBytesPerSec), valueColor: .green)
                StatPill(label: "쓰기 속도", value: VigilFormat.rate(disk.writeBytesPerSec), valueColor: .orange)
                StatPill(label: "읽기 / 쓰기 IOPS", value: "\(Int(disk.readOpsPerSec)) / \(Int(disk.writeOpsPerSec))")
                StatPill(label: "부팅 후 누적 R/W", value: "\(VigilFormat.bytes(disk.totalBytesRead)) / \(VigilFormat.bytes(disk.totalBytesWritten))")
            }

            if !disk.volumes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("마운트된 볼륨")
                        .font(.headline)

                    ForEach(disk.volumes) { vol in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(vol.name)
                                    .font(.callout.weight(.semibold))
                                Text(vol.mountPath)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(VigilFormat.bytes(vol.usedBytes)) / \(VigilFormat.bytes(vol.totalBytes)) (\(VigilFormat.percent(vol.usedPercent, decimals: 0)))")
                                    .font(.caption.monospacedDigit())
                            }
                            ProgressView(value: min(1.0, vol.usedPercent / 100.0))
                                .tint(vol.usedPercent > 88 ? .red : .accentColor)
                        }
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
                    }
                }
            }
        }
    }

    private var networkDetailView: some View {
        let net = engine.latestSystem.network
        let hist = engine.liveSystemHistory

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("네트워크")
                    .font(.title2.bold())
                Spacer()
                Text("합계 \(VigilFormat.rate(net.totalBytesPerSec))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("수신 \(VigilFormat.rate(net.bytesInPerSec))", systemImage: "circle.fill")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.cyan)
                    Label("송신 \(VigilFormat.rate(net.bytesOutPerSec))", systemImage: "circle.fill")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.pink)
                    Spacer()
                }
                MiniSparklineView(
                    values: hist.map { $0.network.bytesInPerSec },
                    secondaryValues: hist.map { $0.network.bytesOutPerSec },
                    primaryColor: .cyan,
                    secondaryColor: .pink,
                    fillOpacity: 0.24,
                    lineWidth: 2,
                    showGrid: true
                )
                .frame(height: 170)
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.16), lineWidth: 1))

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                StatPill(label: "수신 속도", value: VigilFormat.rate(net.bytesInPerSec), valueColor: .cyan)
                StatPill(label: "송신 속도", value: VigilFormat.rate(net.bytesOutPerSec), valueColor: .pink)
                StatPill(label: "누적 수신", value: VigilFormat.bytes(net.totalBytesIn))
                StatPill(label: "누적 송신", value: VigilFormat.bytes(net.totalBytesOut))
            }

            if !net.interfaces.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("네트워크 인터페이스")
                        .font(.headline)

                    ForEach(net.interfaces) { iface in
                        HStack {
                            Circle()
                                .fill(iface.isUp ? Color.green : Color.secondary.opacity(0.4))
                                .frame(width: 8, height: 8)
                            Text(iface.name)
                                .font(.callout.monospaced().weight(.semibold))
                                .frame(width: 70, alignment: .leading)
                            Text("↓ \(VigilFormat.rate(iface.bytesInPerSec))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.cyan)
                                .frame(width: 110, alignment: .trailing)
                            Text("↑ \(VigilFormat.rate(iface.bytesOutPerSec))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.pink)
                                .frame(width: 110, alignment: .trailing)
                            Spacer()
                            Text("누적 ↓\(VigilFormat.bytes(iface.totalBytesIn)) / ↑\(VigilFormat.bytes(iface.totalBytesOut))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(9)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
                    }
                }
            }
        }
    }

    private func legendDot(_ name: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text("\(name) \(value)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}
