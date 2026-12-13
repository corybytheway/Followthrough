// Created by Cory McCabe
#if os(macOS)
import Foundation

/// The status item and its popover must refer to the same calendar block.
struct MenuBarUpNext: Equatable {
    static let characterLimitRange = 8...30
    static let defaultCharacterLimit = 15

    static func clampedCharacterLimit(_ value: Int) -> Int {
        min(max(value, characterLimitRange.lowerBound), characterLimitRange.upperBound)
    }

    let task: FTTask
    private let label: String
    private let timing: String
    let refreshAt: Date

    var fullTitle: String { "\(label) \(timing)" }

    func title(characterLimit: Int = Self.defaultCharacterLimit) -> String {
        let prefix = label.prefix(Self.clampedCharacterLimit(characterLimit))
        return prefix.endIndex == label.endIndex ? fullTitle : "\(prefix)… \(timing)"
    }

    init?(workspace: Workspace, now: Date) {
        let ready = workspace.tasks.filter { $0.active && $0.status == "ready" }
        let tasks = Dictionary(ready.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        func date(_ value: String) -> Date? {
            (try? fractional.parse(value)) ?? (try? Date.ISO8601FormatStyle().parse(value))
        }

        // The earliest unexpired block is either in progress or next, even
        // across midnight. A task can have several separate work sessions.
        var next: (task: FTTask, start: Date, end: Date)?
        for block in workspace.blocks {
            guard let task = tasks[block.taskId],
                  let end = date(block.end), end > now,
                  let start = date(block.start), start < end,
                  start < (next?.start ?? .distantFuture),
                  !workspace.hasUnfinishedPrerequisites(for: task) else { continue }
            next = (task, start, end)
        }
        guard let next else { return nil }
        task = next.task
        let active = next.start <= now
        let boundary = active ? next.end : next.start
        let minutes = Int(ceil(boundary.timeIntervalSince(now) / 60))
        refreshAt = boundary.addingTimeInterval(-Double(minutes - 1) * 60)

        var parts: [String] = []
        if minutes >= 60 { parts.append("\(minutes / 60)hr") }
        if minutes % 60 != 0 { parts.append("\(minutes % 60)m") }
        let duration = parts.joined(separator: " ")
        timing = active ? String(localized: "(\(duration) left)") : String(localized: "(in \(duration))")

        // Strip legacy labels on a copy before applying the schedule's label.
        var displayTask = task
        displayTask.title = task.displayTitle(project: workspace.project(task.projectId), scopedProjectID: task.projectId)
        label = workspace.label(displayTask).replacingOccurrences(of: #"\R"#, with: " ", options: .regularExpression)
    }
}
#endif
