import AppKit
import VigilCore
import SwiftUI

struct SettingsView: View {
    @Environment(MonitoringEngine.self) private var engine
    @Environment(LaunchAtLoginManager.self) private var launchAtLogin

    @State private var dbStats: HistoryDatabaseStats = .empty
    @State private var statusBanner: String?
    @State private var showClearConfirmation: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("설정")
                    .font(.title2.bold())

                collectionSection
                menuBarSection
                startupSection
                watchedProcessesSection
                databaseSection
            }
            .padding(20)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .task {
            await refreshStats()
            launchAtLogin.refresh()
        }
        .alert("기록 전체 삭제", isPresented: $showClearConfirmation) {
            Button("취소", role: .cancel) {}
            Button("모두 삭제", role: .destructive) {
                Task {
                    try? await engine.historyStore.clearAll()
                    await refreshStats()
                    statusBanner = "모든 리소스 기록을 삭제했습니다."
                }
            }
        } message: {
            Text("SQLite에 저장된 모든 시계열 리소스 기록이 영구 삭제됩니다. 계속하시겠습니까?")
        }
    }

    private var collectionSection: some View {
        settingsCard("수집 및 기록") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("수집 주기")
                        .font(.callout.weight(.medium))
                    Text("짧을수록 순간 스파이크를 정밀하게 포착하며, 길수록 CPU/디스크 사용량이 줄어듭니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("수집 주기", selection: Binding(
                    get: { engine.settings.samplingInterval },
                    set: { engine.updateSamplingInterval($0) }
                )) {
                    ForEach(SamplingIntervalOption.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .labelsHidden()
                .frame(width: 140)
            }

            Divider()

            Toggle(isOn: Binding(
                get: { engine.settings.isRecordingEnabled },
                set: { engine.settings.isRecordingEnabled = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("백그라운드 SQLite 기록 활성화")
                        .font(.callout.weight(.medium))
                    Text("창을 닫고 메뉴바에 상주하는 동안에도 CPU · 메모리 · 디스크 I/O 기록을 계속 저장합니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("기록 보관 기간")
                        .font(.callout.weight(.medium))
                    Text("24시간이 지난 데이터는 1분 단위로 자동 압축되어 용량을 절약합니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("보관 기간", selection: Binding(
                    get: { engine.settings.retentionDays },
                    set: { engine.settings.retentionDays = $0 }
                )) {
                    ForEach(RetentionDaysOption.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .labelsHidden()
                .frame(width: 100)
            }
        }
    }

    private var menuBarSection: some View {
        settingsCard("메뉴바 상주 모니터") {
            Toggle("메뉴바에 메모리 사용률 함께 표시", isOn: Binding(
                get: { engine.settings.showMemoryInMenuBar },
                set: { engine.settings.showMemoryInMenuBar = $0 }
            ))
            Toggle("메뉴바에 디스크 I/O 속도 함께 표시", isOn: Binding(
                get: { engine.settings.showDiskIOInMenuBar },
                set: { engine.settings.showDiskIOInMenuBar = $0 }
            ))
            Text("메인 창을 닫아도 앱은 메뉴바에 남아 계속 수집합니다. 완전히 종료하려면 메뉴바 팝오버에서 '종료' 또는 ⌘Q를 사용하세요.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var startupSection: some View {
        settingsCard("로그인 시 자동 실행") {
            Toggle(isOn: Binding(
                get: { launchAtLogin.isEnabled },
                set: { launchAtLogin.setEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("macOS 로그인 시 Vigil 자동 시작")
                        .font(.callout.weight(.medium))
                    if let msg = launchAtLogin.statusMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(!launchAtLogin.isRunningFromAppBundle)
        }
    }

    private var watchedProcessesSection: some View {
        settingsCard("관심 프로세스 (임계치 무관하게 항상 기록)") {
            let keys = Array(engine.settings.watchedProcessKeys).sorted()
            if keys.isEmpty {
                Text("고정된 관심 프로세스가 없습니다. 프로세스 목록이나 기록 조회 화면에서 별(★) 버튼으로 고정하면 CPU/IO가 0일 때도 모든 시점의 메모리를 빠짐없이 기록합니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(keys, id: \.self) { key in
                        HStack {
                            Image(systemName: "star.fill")
                                .foregroundStyle(.yellow)
                                .font(.caption)
                            Text(key)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("해제") {
                                engine.settings.toggleWatched(processKey: key)
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                }
            }
        }
    }

    private var databaseSection: some View {
        settingsCard("기록 데이터베이스 (SQLite WAL)") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                StatPill(label: "DB 크기", value: VigilFormat.bytes(dbStats.fileSizeBytes))
                StatPill(label: "시스템 샘플", value: "\(dbStats.systemSampleCount.formatted())")
                StatPill(label: "프로세스 샘플", value: "\(dbStats.processSampleCount.formatted())")
            }

            if !dbStats.databasePath.isEmpty {
                HStack {
                    Text(dbStats.databasePath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Finder에서 열기") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dbStats.databasePath)])
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            HStack(spacing: 10) {
                Button("지금 압축 및 만료 데이터 정리") {
                    Task {
                        try? await engine.historyStore.performMaintenance(
                            retentionDays: engine.settings.retentionDays.rawValue
                        )
                        await refreshStats()
                        statusBanner = "데이터베이스 정리 및 압축을 완료했습니다."
                    }
                }
                .buttonStyle(.bordered)

                Button("전체 기록 삭제", role: .destructive) {
                    showClearConfirmation = true
                }
                .buttonStyle(.bordered)

                Spacer()

                if let banner = statusBanner {
                    Text(banner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func settingsCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
        }
    }

    private func refreshStats() async {
        if let stats = try? await engine.historyStore.databaseStats() {
            dbStats = stats
        }
    }
}
