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
        guard let next = workspace.upcomingBlocks(at: now).upNext(at: now) else { return nil }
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
