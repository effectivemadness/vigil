import Darwin
import Foundation

public enum ProcessControlError: Error, LocalizedError, Sendable {
    case protectedProcess(pid: Int32)
    case permissionDenied(pid: Int32)
    case processNotFound(pid: Int32)
    case failed(pid: Int32, errno: Int32)

    public var errorDescription: String? {
        switch self {
        case .protectedProcess(let pid):
            return "시스템 보호 프로세스(PID \(pid))는 종료할 수 없습니다."
        case .permissionDenied(let pid):
            return "PID \(pid)를 종료할 권한이 없습니다."
        case .processNotFound(let pid):
            return "PID \(pid)가 이미 종료되었거나 찾을 수 없습니다."
        case .failed(let pid, let code):
            return "PID \(pid) 종료 실패 (errno \(code): \(String(cString: strerror(code))))"
        }
    }
}

public enum ProcessControl {
    public static func terminate(pid: Int32, force: Bool = false) throws {
        guard pid > 1 else {
            throw ProcessControlError.protectedProcess(pid: pid)
        }
        let sig = force ? SIGKILL : SIGTERM
        if kill(pid, sig) != 0 {
            let err = errno
            switch err {
            case EPERM:
                throw ProcessControlError.permissionDenied(pid: pid)
            case ESRCH:
                throw ProcessControlError.processNotFound(pid: pid)
            default:
                throw ProcessControlError.failed(pid: pid, errno: err)
            }
        }
    }

    /// Terminates a process and all its descendant processes (children first, then root).
    public static func terminateTree(rootPID: Int32, allProcesses: [ProcessSnapshot], force: Bool = false) throws -> Int {
        guard rootPID > 1 else {
            throw ProcessControlError.protectedProcess(pid: rootPID)
        }

        var childrenByParent: [Int32: [Int32]] = [:]
        for proc in allProcesses {
            childrenByParent[proc.ppid, default: []].append(proc.pid)
        }

        // Post-order traversal so children receive signals before parent.
        var order: [Int32] = []
        var visited = Set<Int32>()

        func dfs(_ pid: Int32) {
            guard visited.insert(pid).inserted else { return }
            for child in childrenByParent[pid] ?? [] {
                dfs(child)
            }
            order.append(pid)
        }

        dfs(rootPID)

        var terminatedCount = 0
        var lastError: Error?

        for pid in order {
            do {
                try terminate(pid: pid, force: force)
                terminatedCount += 1
            } catch ProcessControlError.processNotFound {
                continue
            } catch {
                lastError = error
            }
        }

        if terminatedCount == 0, let lastError {
            throw lastError
        }
        return terminatedCount
    }
}
