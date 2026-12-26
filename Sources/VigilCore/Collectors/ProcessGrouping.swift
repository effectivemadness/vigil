import Foundation

public enum ProcessGrouping {
    public static func sortProcesses(
        _ processes: [ProcessSnapshot],
        by field: ProcessSortField,
        ascending: Bool
    ) -> [ProcessSnapshot] {
        processes.sorted { lhs, rhs in
            let cmp: Bool
            switch field {
            case .cpu:
                if lhs.cpuPercent != rhs.cpuPercent {
                    cmp = lhs.cpuPercent < rhs.cpuPercent
                } else {
                    cmp = lhs.memoryBytes < rhs.memoryBytes
                }
            case .memory:
                if lhs.memoryBytes != rhs.memoryBytes {
                    cmp = lhs.memoryBytes < rhs.memoryBytes
                } else {
                    cmp = lhs.cpuPercent < rhs.cpuPercent
                }
            case .diskRead:
                if lhs.diskReadBytesPerSec != rhs.diskReadBytesPerSec {
                    cmp = lhs.diskReadBytesPerSec < rhs.diskReadBytesPerSec
                } else {
                    cmp = lhs.totalDiskReadBytes < rhs.totalDiskReadBytes
                }
            case .diskWrite:
                if lhs.diskWriteBytesPerSec != rhs.diskWriteBytesPerSec {
                    cmp = lhs.diskWriteBytesPerSec < rhs.diskWriteBytesPerSec
                } else {
                    cmp = lhs.totalDiskWriteBytes < rhs.totalDiskWriteBytes
                }
            case .diskTotal:
                if lhs.diskTotalBytesPerSec != rhs.diskTotalBytesPerSec {
                    cmp = lhs.diskTotalBytesPerSec < rhs.diskTotalBytesPerSec
                } else {
                    cmp = (lhs.totalDiskReadBytes &+ lhs.totalDiskWriteBytes) < (rhs.totalDiskReadBytes &+ rhs.totalDiskWriteBytes)
                }
            case .name:
                cmp = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            case .pid:
                cmp = lhs.pid < rhs.pid
            case .threads:
                if lhs.threadCount != rhs.threadCount {
                    cmp = lhs.threadCount < rhs.threadCount
                } else {
                    cmp = lhs.cpuPercent < rhs.cpuPercent
                }
            }
            return ascending ? cmp : !cmp
        }
    }

    public static func filter(_ processes: [ProcessSnapshot], query: String) -> [ProcessSnapshot] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return processes }
        let lower = trimmed.lowercased()
        return processes.filter { proc in
            proc.name.lowercased().contains(lower)
                || (proc.appName?.lowercased().contains(lower) ?? false)
                || (proc.bundleIdentifier?.lowercased().contains(lower) ?? false)
                || proc.executablePath.lowercased().contains(lower)
                || proc.username.lowercased().contains(lower)
                || String(proc.pid) == trimmed
        }
    }

    public static func buildGroups(
        from processes: [ProcessSnapshot],
        sortField: ProcessSortField,
        ascending: Bool
    ) -> [ProcessGroup] {
        var buckets: [String: [ProcessSnapshot]] = [:]
        for proc in processes {
            let key: String
            if let bundleId = proc.bundleIdentifier, !bundleId.isEmpty {
                key = "bundle:\(bundleId)"
            } else if let appName = proc.appName, !appName.isEmpty {
                key = "app:\(appName)"
            } else {
                key = "proc:\(proc.name)"
            }
            buckets[key, default: []].append(proc)
        }

        let groups: [ProcessGroup] = buckets.map { key, members in
            let sortedMembers = sortProcesses(members, by: sortField, ascending: ascending)
            // Pick primary process: prefer lowest PID inside the group or main executable without "Helper".
            let primary = members.min { lhs, rhs in
                let lhsIsHelper = lhs.name.localizedCaseInsensitiveContains("helper")
                let rhsIsHelper = rhs.name.localizedCaseInsensitiveContains("helper")
                if lhsIsHelper != rhsIsHelper {
                    return !lhsIsHelper
                }
                return lhs.pid < rhs.pid
            } ?? sortedMembers[0]

            let groupName = primary.appName ?? primary.name
            return ProcessGroup(
                id: key,
                name: groupName,
                bundleIdentifier: primary.bundleIdentifier,
                representativePath: primary.executablePath,
                primaryPID: primary.pid,
                processes: sortedMembers
            )
        }

        return groups.sorted { lhs, rhs in
            let cmp: Bool
            switch sortField {
            case .cpu:
                cmp = lhs.totalCPUPercent < rhs.totalCPUPercent
            case .memory:
                cmp = lhs.totalMemoryBytes < rhs.totalMemoryBytes
            case .diskRead:
                cmp = lhs.totalDiskReadBytesPerSec < rhs.totalDiskReadBytesPerSec
            case .diskWrite:
                cmp = lhs.totalDiskWriteBytesPerSec < rhs.totalDiskWriteBytesPerSec
            case .diskTotal:
                cmp = lhs.diskTotalBytesPerSec < rhs.diskTotalBytesPerSec
            case .name:
                cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            case .pid:
                cmp = lhs.primaryPID < rhs.primaryPID
            case .threads:
                cmp = lhs.totalThreads < rhs.totalThreads
            }
            return ascending ? cmp : !cmp
        }
    }

    public static func buildTree(
        from allProcesses: [ProcessSnapshot],
        query: String,
        sortField: ProcessSortField,
        ascending: Bool,
        collapsedPIDs: Set<Int32>
    ) -> [ProcessTreeRow] {
        var byPID: [Int32: ProcessSnapshot] = [:]
        byPID.reserveCapacity(allProcesses.count)
        for p in allProcesses {
            byPID[p.pid] = p
        }

        // If searching, retain matching processes plus all of their ancestors so the tree stays coherent.
        let allowedPIDs: Set<Int32>?
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            allowedPIDs = nil
        } else {
            let matched = filter(allProcesses, query: trimmed)
            var keep = Set<Int32>()
            for m in matched {
                var cur: Int32? = m.pid
                var guardSteps = 0
                while let pid = cur, guardSteps < 64 {
                    guardSteps += 1
                    if !keep.insert(pid).inserted { break }
                    if let parent = byPID[pid]?.ppid, parent > 0, byPID[parent] != nil {
                        cur = parent
                    } else {
                        cur = nil
                    }
                }
            }
            allowedPIDs = keep
        }

        let visibleProcesses: [ProcessSnapshot]
        if let allowedPIDs {
            visibleProcesses = allProcesses.filter { allowedPIDs.contains($0.pid) }
        } else {
            visibleProcesses = allProcesses
        }

        let visibleSet = Set(visibleProcesses.map(\.pid))
        var childrenMap: [Int32: [ProcessSnapshot]] = [:]
        var roots: [ProcessSnapshot] = []

        for proc in visibleProcesses {
            if proc.ppid > 0 && proc.ppid != proc.pid && visibleSet.contains(proc.ppid) {
                childrenMap[proc.ppid, default: []].append(proc)
            } else {
                roots.append(proc)
            }
        }

        let sortedRoots = sortProcesses(roots, by: sortField, ascending: ascending)
        var rows: [ProcessTreeRow] = []
        rows.reserveCapacity(visibleProcesses.count)
        var visited = Set<Int32>()

        func traverse(_ proc: ProcessSnapshot, depth: Int) {
            guard visited.insert(proc.pid).inserted else { return }
            let rawChildren = childrenMap[proc.pid] ?? []
            let sortedChildren = sortProcesses(rawChildren, by: sortField, ascending: ascending)
            rows.append(
                ProcessTreeRow(
                    process: proc,
                    depth: depth,
                    hasChildren: !sortedChildren.isEmpty,
                    childCount: sortedChildren.count
                )
            )
            if collapsedPIDs.contains(proc.pid) && allowedPIDs == nil {
                return
            }
            for child in sortedChildren {
                traverse(child, depth: depth + 1)
            }
        }

        for root in sortedRoots {
            traverse(root, depth: 0)
        }

        return rows
    }
}
