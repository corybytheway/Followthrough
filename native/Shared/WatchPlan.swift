// Created by Cory McCabe
import Foundation

struct WatchPlanTask: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let project: String?
    let remainingMinutes: Int
    let updatedAt: String
    let canComplete: Bool
    var projectName: String? = nil
    var projectColor: String? = nil
    var estimateMinutes: Int? = nil
    var priority: WatchTaskPriority? = nil
    var dueDate: String? = nil
    var status: String? = nil

    var remainingLabel: String { Self.duration(remainingMinutes) }
    var durationLabel: String { Self.duration(estimateMinutes ?? remainingMinutes) }
    var canPostpone: Bool { status == nil || status == "ready" }

    private static func duration(_ value: Int) -> String {
        let hours = value / 60, minutes = value % 60
        if hours == 0 { return "\(minutes)m" }
        return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
    }

    var valid: Bool {
        !id.isEmpty && id.utf16.count <= 200 && !title.isEmpty && title.utf16.count <= 4000
            && (0...60000).contains(remainingMinutes) && updatedAt.utf16.count <= 100
            && estimateMinutes.map { (0...60000).contains($0) } != false
            && project.map { $0.utf16.count <= 200 } != false
            && projectName.map { $0.utf16.count <= 400 } != false
            && projectColor.map { $0.utf16.count <= 20 } != false
            && dueDate.map { WatchCalendarDay.date($0) != nil } != false
            && status.map { $0.utf16.count <= 40 } != false
    }
}

enum WatchTaskPriority: String, Codable, Sendable {
    case top, high, medium, low
    var title: LocalizedStringResource {
        switch self {
        case .top: "Top"
        case .high: "High"
        case .medium: "Medium"
        case .low: "Low"
        }
    }
    var listLabel: LocalizedStringResource {
        switch self {
        case .top: "Top priority"
        case .high: "High priority"
        case .medium: "Medium priority"
        case .low: "Low priority"
        }
    }
}

/// Deadlines are calendar days, not midnight UTC timestamps.
enum WatchCalendarDay {
    static func date(_ value: String, calendar: Calendar = Calendar(identifier: .gregorian)) -> Date? {
        let parts = value.split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
              calendar.component(.year, from: date) == year, calendar.component(.month, from: date) == month,
              calendar.component(.day, from: date) == day else { return nil }
        return date
    }
}

typealias WatchPlanBlock = UpNextBlock<WatchPlanTask>

/// A bounded, account-bound copy of active tasks and scheduled work. No credentials.
struct WatchPlanSnapshot: Codable, Equatable, Sendable {
    let workspaceID: String
    let updatedAt: Date
    let blocks: [WatchPlanBlock]
    var tasks: [WatchPlanTask]? = nil
    var totalTaskCount: Int? = nil
    var timeZone: String? = nil
    var revision: Int? = nil
    var hasMoreBlocks: Bool? = nil

    /// A queued reply may arrive after a newer application context.
    func supersedes(_ previous: Self?) -> Bool {
        guard let previous, previous.workspaceID == workspaceID else { return true }
        if let revision, let old = previous.revision, revision != old { return revision > old }
        if previous.revision != nil && revision == nil { return false }
        return updatedAt >= previous.updatedAt
    }

    /// Reuse scheduled details when a long schedule leaves room for only
    /// part of the separate list. Legacy plans also contain just blocks.
    var listedTasks: [WatchPlanTask] {
        if let tasks, totalTaskCount == nil || tasks.count == totalTaskCount { return tasks }
        var result = tasks ?? []
        var seen = Set(result.map(\.id))
        for block in blocks.sorted(by: WatchPlanBlock.precedes) where seen.insert(block.task.id).inserted {
            if result.count >= 128 { break }
            result.append(block.task)
        }
        return result
    }

    // Version 1 peers reject the entire context above 64 blocks.
    static let transferBlockLimit = 64
    private static let transferBytes = 44_000

    /// Reserve space for the transfer envelope. Favor upcoming sessions,
    /// then fit as much of the task list as possible without repeated trimming.
    static func bounded(workspaceID: String, updatedAt: Date, blocks: [WatchPlanBlock], tasks: [WatchPlanTask],
                        timeZone: String? = nil, revision: Int? = nil) -> Self {
        var retained = Array(blocks.prefix(transferBlockLimit))
        var clippedForecast = false
        func snapshot(_ blockCount: Int, _ taskCount: Int) -> Self {
            let partial = clippedForecast || blockCount < blocks.count
            return Self(workspaceID: workspaceID, updatedAt: updatedAt, blocks: Array(retained.prefix(blockCount)),
                        tasks: Array(tasks.prefix(taskCount)), totalTaskCount: tasks.count,
                        timeZone: timeZone, revision: revision, hasMoreBlocks: partial ? true : nil)
        }
        func size(_ value: some Encodable) -> Int {
            (try? JSONEncoder().encode(value).count) ?? Int.max
        }
        func largestPrefix(_ limit: Int, fits: (Int) -> Bool) -> Int {
            if fits(limit) { return limit }
            var low = 0, high = limit
            while low < high {
                let mid = (low + high + 1) / 2
                if fits(mid) { low = mid } else { high = mid - 1 }
            }
            return low
        }
        if let windows = retained.first?.forecast?.windows, size(snapshot(retained.count, 0)) > transferBytes {
            // On a fragmented calendar the forecast alone may exceed the
            // envelope. Reserve at least half for actual sessions and tasks.
            let keep = largestPrefix(windows.count) { size(Array(windows.prefix($0))) <= transferBytes / 2 }
            if keep < windows.count {
                retained[0].forecast?.windows = Array(windows.prefix(keep))
                clippedForecast = true
            }
        }
        let count = largestPrefix(retained.count) { size(snapshot($0, 0)) <= transferBytes }
        let taskCount = largestPrefix(min(128, tasks.count)) { size(snapshot(count, $0)) <= transferBytes }
        return snapshot(count, taskCount)
    }

    func next(at date: Date = .now) -> WatchPlanBlock? {
        blocks.upNext(at: date)
    }

    func task(_ id: String) -> WatchPlanTask? { tasks?.first { $0.id == id } ?? blocks.first { $0.task.id == id }?.task }

    func nextBlock(for id: String, at date: Date = .now) -> WatchPlanBlock? {
        if let current = next(at: date), current.task.id == id { return current }
        return blocks.filter { $0.task.id == id && $0.end > date }.min { $0.start < $1.start }
    }

    func timelineDates(from now: Date) -> [Date] {
        blocks.timelineDates(from: now, timeZone: timeZone)
    }

    var needsSyncWhenEmpty: Bool { hasMoreBlocks == true || !blocks.isEmpty }

    // Existing caches may contain up to 128 blocks. Only the sender needs
    // the stricter cap for a Watch running the previous release.
    var valid: Bool {
        workspaceID.count == 64 && workspaceID.allSatisfy(\.isHexDigit) && blocks.count <= 128
            && blocks.allSatisfy { block in
                block.task.valid && block.start < block.end &&
                    (block.forecast?.windows.allSatisfy(\.valid) ?? true)
            }
            && tasks.map { $0.count <= 128 && $0.allSatisfy(\.valid) && Set($0.map(\.id)).count == $0.count } != false
            && totalTaskCount.map { $0 >= (tasks?.count ?? 0) } != false
            && timeZone.map { TimeZone(identifier: $0) != nil } != false
    }
}

enum WatchTaskActionKind: String, Codable, CaseIterable, Sendable {
    case complete, addTime, postpone, nextWeek, trash
}

struct WatchTaskAction: Codable, Equatable, Sendable {
    let taskID: String
    let updatedAt: String
    let kind: WatchTaskActionKind
    var valid: Bool { !taskID.isEmpty && taskID.utf16.count <= 200 && !updatedAt.isEmpty && updatedAt.utf16.count <= 100 }
}

enum WatchTaskActionError: LocalizedError {
    case stale, unavailable, blocked, maximumTime, deadline, workdays
    var errorDescription: String? {
        switch self {
        case .stale: "This task changed. Its details are updating. Try the action again in a moment."
        case .unavailable: "This task is no longer available."
        case .blocked: "Finish this task’s blockers before marking it complete."
        case .maximumTime: "This task has reached the maximum duration."
        case .deadline: "Postponing would pass this task’s deadline. Change its deadline in Followthrough first."
        case .workdays: "Choose at least one workday in Followthrough before postponing a task."
        }
    }
}

/// Only the Watch app and its complication extension share this cache.
enum WatchPlanStorage {
    static var file: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "FollowthroughWatchAppGroup") as? String,
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return root.appendingPathComponent("Library/Application Support/WatchPlan/plan.json")
    }
    static func load() -> WatchPlanSnapshot? {
        guard let file, let data = try? Data(contentsOf: file),
              let value = try? JSONDecoder().decode(WatchPlanSnapshot.self, from: data), value.valid else { return nil }
        return value
    }
    static func save(_ snapshot: WatchPlanSnapshot?) throws {
        guard let file else { throw WatchCaptureError.storage }
        if let snapshot {
            guard snapshot.valid else { throw WatchCaptureError.invalidRequest }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
        } else if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }
}

#if !os(watchOS)
extension Workspace {
    func watchSnapshot(workspaceID: String, now: Date) -> WatchPlanSnapshot {
        // One lookahead block records whether the transport omitted work.
        let upcoming = upcomingBlocks(at: now).prefix(WatchPlanSnapshot.transferBlockLimit + 1).map { block in
            WatchPlanBlock(task: watchTask(block.task), start: block.start, end: block.end, forecast: block.forecast)
        }
        return .bounded(workspaceID: workspaceID, updatedAt: now, blocks: upcoming,
                        tasks: tasksForList(includeCompleted: false).map(watchTask),
                        timeZone: settings.timeZone, revision: revision)
    }

    func watchTask(_ task: FTTask) -> WatchPlanTask {
        let project = self.project(task.projectId)
        return WatchPlanTask(id: task.id, title: String(task.title.prefix(300)),
            project: project.map { String($0.label.prefix(80)) },
            remainingMinutes: task.remainingMinutes, updatedAt: task.updatedAt,
            canComplete: !hasUnfinishedPrerequisites(for: task),
            projectName: project.map { String($0.name.prefix(200)) }, projectColor: project?.color,
            estimateMinutes: task.estimateMinutes, priority: WatchTaskPriority(rawValue: task.priority.rawValue),
            dueDate: task.dueDate, status: task.status)
    }
}
#endif
