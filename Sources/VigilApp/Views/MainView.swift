import VigilCore
import SwiftUI

struct MainView: View {
    @Environment(MonitoringEngine.self) private var engine
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var bindableState = appState

        HStack(spacing: 0) {
            sidebar
                .frame(width: 176)

            Divider()

            VStack(spacing: 0) {
                contentView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                statusFooter
            }
        }
        .frame(minWidth: 980, minHeight: 640)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "eye.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Vigil")
                        .font(.headline.weight(.bold))
                    Text("macOS 리소스 모니터")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 10)

            ForEach(VigilTab.allCases) { tab in
                sidebarButton(tab)
            }

            Spacer()

            // Live mini telemetry card pinned at bottom of sidebar
            let sys = engine.latestSystem
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Circle()
                        .fill(engine.settings.isRecordingEnabled ? Color.green : Color.secondary)
                        .frame(width: 6, height: 6)
                    Text(engine.settings.isRecordingEnabled ? "백그라운드 기록 중" : "기록 중지됨")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text("CPU")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(VigilFormat.percent(sys.cpuTotalPercent))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                }
                HStack {
                    Text("메모리")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(VigilFormat.bytes(sys.memory.usedBytes))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                }
                HStack {
                    Text("디스크 IO")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(VigilFormat.rate(sys.disk.totalBytesPerSec))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                }
            }
            .padding(10)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
            .padding(10)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func sidebarButton(_ tab: VigilTab) -> some View {
        let isSelected = appState.selectedTab == tab
        return Button {
            appState.selectedTab = tab
        } label: {
            HStack(spacing: 9) {
                Image(systemName: tab.systemImage)
                    .font(.callout)
                    .frame(width: 18)
                Text(tab.rawValue)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                Spacer()
                if tab == .processes {
                    Text("\(engine.latestProcesses.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .foregroundStyle(isSelected ? .white : .primary)
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private var contentView: some View {
        switch appState.selectedTab {
        case .processes:
            ProcessesView()
        case .performance:
            PerformanceView()
        case .history:
            HistoryView()
        case .settings:
            SettingsView()
        }
    }

    private var statusFooter: some View {
        let sys = engine.latestSystem
        return HStack(spacing: 14) {
            Text("프로세스 \(sys.processCount) · 스레드 \(sys.threadCount)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

            if engine.isUIPaused {
                Text("화면 일시 정지됨 (⌘P로 재개)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
            }

            Spacer()

            if let updated = engine.lastSampleDate {
                Text("최근 수집 \(VigilFormat.shortTime(updated)) · 주기 \(Int(engine.settings.samplingInterval.rawValue))초")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
