import VigilCore
import Foundation
import Observation

public enum VigilTab: String, CaseIterable, Identifiable {
    case processes = "프로세스"
    case performance = "성능"
    case history = "기록 조회"
    case settings = "설정"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .processes: return "list.bullet.rectangle.portrait"
        case .performance: return "waveform.path.ecg"
        case .history: return "clock.arrow.trianglehead.counterclockwise.rotate.90"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
@Observable
final class AppState {
    var selectedTab: VigilTab = .processes
    var selectedPerformanceSection: PerformanceSection = .cpu

    // Cross-tab navigation from Process Inspector -> History drill-down
    var historyFocusProcessKey: String?
    var historyFocusProcessName: String?
    var historyFocusTrigger: Int = 0

    // Triggers Cmd+F search field focus on active page
    var searchFocusTrigger: Int = 0

    func openHistory(for processKey: String, name: String) {
        historyFocusProcessKey = processKey
        historyFocusProcessName = name
        historyFocusTrigger += 1
        selectedTab = .history
    }
}

enum PerformanceSection: String, CaseIterable, Identifiable {
    case cpu = "CPU"
    case memory = "메모리"
    case disk = "디스크"
    case network = "네트워크"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .network: return "network"
        }
    }
}
