import Foundation
import Observation
import ServiceManagement

@MainActor
@Observable
final class LaunchAtLoginManager {
    private(set) var isEnabled: Bool = false
    private(set) var statusMessage: String?

    var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    init() {
        refresh()
    }

    func refresh() {
        guard isRunningFromAppBundle else {
            isEnabled = false
            statusMessage = "앱 번들(Vigil.app)로 실행할 때 로그인 시 자동 실행을 등록할 수 있습니다."
            return
        }
        let status = SMAppService.mainApp.status
        isEnabled = (status == .enabled)
        switch status {
        case .enabled:
            statusMessage = "macOS 로그인 시 Vigil이 자동으로 시작됩니다."
        case .requiresApproval:
            statusMessage = "시스템 설정 > 일반 > 로그인 항목에서 승인이 필요합니다."
        case .notRegistered:
            statusMessage = "비활성화됨"
        case .notFound:
            statusMessage = "앱 번들 정보를 찾을 수 없습니다."
        @unknown default:
            statusMessage = nil
        }
    }

    func setEnabled(_ enable: Bool) {
        guard isRunningFromAppBundle else {
            refresh()
            return
        }
        do {
            if enable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refresh()
        } catch {
            statusMessage = "설정 변경 실패: \(error.localizedDescription)"
            refresh()
        }
    }
}
