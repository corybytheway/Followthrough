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
    // A day boundary must not hide the next scheduled session or cut an
    // active session short. Start is inclusive and end is exclusive.
    func upNext<T>(at date: Date) -> Element? where Element == UpNextBlock<T> {
        lazy.filter { $0.end > date && $0.start < $0.end }.min(by: Element.precedes)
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
        let ready = tasks.filter { $0.active && $0.status == "ready" }
        let byID = Dictionary(ready.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let whole = Date.ISO8601FormatStyle()
        func date(_ value: String) -> Date? {
            (try? fractional.parse(value)) ?? (try? whole.parse(value))
        }
        return blocks.compactMap { block -> UpNextBlock<FTTask>? in
            guard let task = byID[block.taskId], let end = date(block.end), end > now,
                  let start = date(block.start), start < end,
                  !hasUnfinishedPrerequisites(for: task) else { return nil }
            return .init(task: task, start: start, end: end)
        }.sorted(by: UpNextBlock.precedes)
    }

    func nextScheduledTask(at date: Date = .now) -> FTTask? {
        upcomingBlocks(at: date).upNext(at: date)?.task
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
        let next = blocks.upNext(at: date)?.task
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
