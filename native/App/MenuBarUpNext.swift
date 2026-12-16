// Created by Cory McCabe
#if os(macOS)
import Foundation

/// The status item and its popover must refer to the same calendar block.
struct MenuBarUpNext: Equatable {
    static let characterLimitRange = 8...30
    static let defaultCharacterLimit = 15
    private static let previewInterval: TimeInterval = 90 * 60

    static func clampedCharacterLimit(_ value: Int) -> Int {
        min(max(value, characterLimitRange.lowerBound), characterLimitRange.upperBound)
    }

    let task: FTTask
    private let label: String
    private let timing: String

    var fullTitle: String { "\(label) \(timing)" }

    func title(characterLimit: Int = Self.defaultCharacterLimit) -> String {
        let prefix = label.prefix(Self.clampedCharacterLimit(characterLimit))
        return prefix.endIndex == label.endIndex ? fullTitle : "\(prefix)… \(timing)"
    }

    /// A hidden task still needs a timer so it can appear without a network refresh.
    static func presentation(workspace: Workspace, now: Date) -> (entry: Self?, refreshAt: Date?) {
        guard let next = workspace.upcomingBlocks(at: now).upNext(at: now) else { return (nil, nil) }
        let preview = next.start.addingTimeInterval(-previewInterval)
        if now < preview {
            // Breaks and meetings within a work session never hide its next task.
            let opening = sessionStart(containing: next.start, settings: workspace.settings)
            let visibleAt = min(preview, opening ?? preview)
            if now < visibleAt { return (nil, visibleAt) }
        }

        let task = next.task
        let active = next.start <= now
        let boundary = active ? next.end : next.start
        let minutes = Int(ceil(boundary.timeIntervalSince(now) / 60))
        let refreshAt = boundary.addingTimeInterval(-Double(minutes - 1) * 60)

        var parts: [String] = []
        if minutes >= 60 { parts.append("\(minutes / 60)hr") }
        if minutes % 60 != 0 { parts.append("\(minutes % 60)m") }
        let duration = parts.joined(separator: " ")
        let timing = active ? String(localized: "(\(duration) left)") : String(localized: "(in \(duration))")

        // Strip legacy labels on a copy before applying the schedule's label.
        var displayTask = task
        displayTask.title = task.displayTitle(project: workspace.project(task.projectId), scopedProjectID: task.projectId)
        let label = workspace.label(displayTask).replacingOccurrences(of: #"\R"#, with: " ", options: .regularExpression)
        return (Self(task: task, label: label, timing: timing), refreshAt)
    }

    private static func sessionStart(containing start: Date, settings: FTSettings) -> Date? {
        func clock(_ value: String) -> (hour: Int, minute: Int)? {
            let parts = value.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
                  (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
            return (hour, minute)
        }
        guard let zone = TimeZone(identifier: settings.timeZone),
              let open = clock(settings.workStart), let close = clock(settings.workEnd),
              open != close else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let day = calendar.startOfDay(for: start)
        // An overnight session belongs to the weekday it opened, even after midnight.
        let overnight = open > close
        for offset in (overnight ? [-1, 0] : [0]) {
            guard let firstDay = calendar.date(byAdding: .day, value: offset, to: day),
                  settings.workDays.contains(calendar.component(.weekday, from: firstDay) - 1),
                  let lastDay = calendar.date(byAdding: .day, value: overnight ? 1 : 0, to: firstDay),
                  let opening = calendar.date(bySettingHour: open.hour, minute: open.minute, second: 0, of: firstDay),
                  let closing = calendar.date(bySettingHour: close.hour, minute: close.minute, second: 0,
                                              of: lastDay, repeatedTimePolicy: .last),
                  opening <= start, start < closing else { continue }
            return opening
        }
        return nil
    }
}
#endif
