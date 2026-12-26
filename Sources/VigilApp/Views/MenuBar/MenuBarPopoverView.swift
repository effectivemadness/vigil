import VigilCore
import SwiftUI

struct MenuBarPopoverView: View {
    let engine: MonitoringEngine
    let onOpenMainWindow: () -> Void
    let onOpenHistory: () -> Void
    let onQuit: () -> Void

    var body: some View {
        let sys = engine.latestSystem
        let hist = engine.liveSystemHistory
        let topCPU = ProcessGrouping.sortProcesses(engine.latestProcesses, by: .cpu, ascending: false).prefix(5)

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "eye.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text("Vigil")
                    .font(.headline)
                Spacer()
                Circle()
                    .fill(engine.settings.isRecordingEnabled ? Color.green : Color.secondary)
                    .frame(width: 7, height: 7)
                Text(engine.settings.isRecordingEnabled ? "기록 중" : "기록 꺼짐")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // Compact live metrics
            HStack(spacing: 8) {
                compactTile(
                    title: "CPU",
                    value: VigilFormat.percent(sys.cpuTotalPercent),
                    values: hist.map(\.cpuTotalPercent),
                    maxVal: 100,
                    color: .blue
                )
                compactTile(
                    title: "메모리",
                    value: VigilFormat.percent(sys.memory.usedPercent, decimals: 0),
                    values: hist.map { $0.memory.usedPercent },
                    maxVal: 100,
                    color: .purple
                )
                compactTile(
                    title: "디스크 IO",
                    value: VigilFormat.rate(sys.disk.totalBytesPerSec),
                    values: hist.map { $0.disk.totalBytesPerSec },
                    maxVal: nil,
                    color: .orange
                )
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("상위 프로세스 (CPU)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                ForEach(Array(topCPU)) { proc in
                    HStack(spacing: 6) {
                        Image(nsImage: AppIconCache.shared.icon(executablePath: proc.executablePath, pid: proc.pid))
                            .resizable()
                            .frame(width: 14, height: 14)
                        Text(proc.displayName)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        Text(VigilFormat.percent(proc.cpuPercent))
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.blue)
                            .frame(width: 46, alignment: .trailing)
                        Text(VigilFormat.bytes(proc.memoryBytes))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 58, alignment: .trailing)
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                Button("메인 창 열기", action: onOpenMainWindow)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                Button("기록 조회", action: onOpenHistory)
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                Spacer()

                Button("종료", role: .destructive, action: onQuit)
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(12)
        .frame(width: 310)
    }

    private func compactTile(
        title: String,
        value: String,
        values: [Double],
        maxVal: Double?,
        color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospacedDigit().weight(.semibold))
                .lineLimit(1)
            MiniSparklineView(
                values: values,
                maxValue: maxVal,
                primaryColor: color,
                fillOpacity: 0.25,
                lineWidth: 1.3
            )
            .frame(height: 22)
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
    }
}
