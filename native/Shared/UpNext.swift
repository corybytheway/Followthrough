// Created by Cory McCabe
import Foundation

/// The calendar fixes the order. Each surface carries only the task fields it needs.
struct UpNextBlock<Task: Identifiable & Codable & Equatable & Sendable>: Codable, Equatable, Sendable where Task.ID == String {
    let task: Task
    let start: Date
    let end: Date

    static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        (lhs.start, lhs.task.id, lhs.end) < (rhs.start, rhs.task.id, rhs.end)
    }
}

extension Array {
    func upNext<T>(at date: Date, timeZone: String?) -> Element? where Element == UpNextBlock<T> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        guard let today = calendar.dateInterval(of: .day, for: date) else { return nil }
        return lazy.filter {
            $0.start >= today.start && $0.start < today.end && $0.end > date && $0.start < $0.end
        }.min(by: Element.precedes)
    }

    func timelineDates<T>(from now: Date, timeZone: String?) -> [Date] where Element == UpNextBlock<T> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        let boundaries = flatMap { [calendar.startOfDay(for: $0.start), $0.start, $0.end] }
        return [now] + Set(boundaries.filter { $0 > now }).sorted()
    }
}

#if !os(watchOS)
extension Workspace {
    func upcomingBlocks(at now: Date) -> [UpNextBlock<FTTask>] {
        let active = Dictionary(uniqueKeysWithValues: tasks.filter(\.active).map { ($0.id, $0) })
        return blocks.compactMap { block -> UpNextBlock<FTTask>? in
            guard let task = active[block.taskId], let end = Date.iso(block.end), end > now,
                  let start = Date.iso(block.start), start < end else { return nil }
            return .init(task: task, start: start, end: end)
        }.sorted(by: UpNextBlock.precedes)
    }

    func nextScheduledTask(at date: Date = .now) -> FTTask? {
        upcomingBlocks(at: date).upNext(at: date, timeZone: settings.timeZone)?.task
    }
}

/// App Group data contains no workspace credentials, notes, or unscheduled tasks.
struct WidgetPlan: Codable, Sendable {
    struct Preview: Identifiable, Codable, Equatable, Sendable {
        let id: String
        let title: String
        let project: String?
        let remaining: String
    }

    let updatedAt: Date
    let timeZone: String
    let blocks: [UpNextBlock<Preview>]

    init(workspace: Workspace, now: Date, updatedAt: Date) {
        self.updatedAt = updatedAt
        timeZone = workspace.settings.timeZone
        blocks = workspace.upcomingBlocks(at: now).prefix(24).map { block in
            let task = block.task
            let preview = Preview(id: task.id, title: task.title, project: workspace.project(task.projectId)?.label,
                                  remaining: task.remainingLabel)
            return .init(task: preview, start: block.start, end: block.end)
        }
    }

    func preview(at date: Date) -> SharedPreview {
        let next = blocks.upNext(at: date, timeZone: timeZone)?.task
        return .init(title: next?.title ?? "That’s it for today!", taskId: next?.id,
                     project: next?.project, remaining: next?.remaining, updatedAt: updatedAt, hasSyncedWorkspace: true)
    }

    func timelineDates(from now: Date) -> [Date] {
        blocks.timelineDates(from: now, timeZone: timeZone)
    }
}

extension SharedStorage {
    static func saveWidgetPlan(_ plan: WidgetPlan?) {
        let file = directory.appendingPathComponent("widget.json")
        guard let plan else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try? JSONEncoder().encode(plan).write(to: file, options: .atomic)
    }

    static func widgetPlan() -> WidgetPlan? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("widget.json")) else { return nil }
        return try? JSONDecoder().decode(WidgetPlan.self, from: data)
    }
}
#endif
