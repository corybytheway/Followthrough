// Created by Cory McCabe
import Foundation

/// Consecutive quarter-hour starts that select the same task. Only placement
/// times and scheduled task IDs enter the cache, never meeting details.
struct RolloverWindow: Codable, Equatable, Sendable {
    let start: Date
    let lastStart: Date
    let limit: Date
    let duration: TimeInterval
    let alternateID: String?

    var valid: Bool { start <= lastStart && lastStart < limit && duration > 0 }
}

struct RolloverForecast: Codable, Equatable, Sendable {
    static let quantum: TimeInterval = 15 * 60
    static let timelineLimit = 128
    let highestRankedID: String?
    let rolloverAt: Date?
    var windows: [RolloverWindow]

    static func quarter(_ date: Date, rounding: FloatingPointRoundingRule) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / quantum).rounded(rounding) * quantum)
    }

    // lib/scheduler.ts rounds down only once the highest-ranked ready task
    // has an elapsed block. A lower-ranked gap filler can't trigger rollover.
    func planningStart(at date: Date) -> Date {
        Self.quarter(date, rounding: rolloverAt.map { $0 <= date } == true ? .down : .up)
    }

    func placement(at date: Date) -> (window: RolloverWindow, start: Date)? {
        let earliest = planningStart(at: date)
        for window in windows where window.lastStart >= earliest && window.limit > date {
            var start = max(window.start, earliest)
            if start.addingTimeInterval(window.duration) <= date { start.addTimeInterval(Self.quantum) }
            if start <= window.lastStart { return (window, start) }
        }
        return nil
    }

    // Before rollover, a start is usable through its exact timestamp.
    // After rollover, it lasts until the quarter-hour or work interval ends.
    func transition(after start: Date, in window: RolloverWindow) -> Date {
        let step = rolloverAt.map { $0 <= start } == true ? min(Self.quantum, window.duration) : 1
        return min(start.addingTimeInterval(step), window.limit)
    }
}

/// The calendar fixes the order. Each surface carries only the task fields it needs.
struct UpNextBlock<Task: Identifiable & Codable & Equatable & Sendable>: Codable, Equatable, Sendable where Task.ID == String {
    let task: Task
    let start: Date
    let end: Date

    var forecast: RolloverForecast? = nil

    static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        (lhs.start, lhs.task.id, lhs.end) < (rhs.start, rhs.task.id, rhs.end)
    }
}

extension Array {
    func upNext<T>(at date: Date) -> Element? where Element == UpNextBlock<T> {
        let scheduled = lazy.filter { $0.end > date && $0.start < $0.end }.min(by: Element.precedes)
        guard let anchor = first(where: { $0.forecast != nil }), let forecast = anchor.forecast,
              date >= anchor.start else { return scheduled }
        // Only the running highest-ranked session is protected by the planner.
        if let scheduled, scheduled.start <= date, scheduled.task.id == forecast.highestRankedID {
            return scheduled
        }
        guard let (window, start) = forecast.placement(at: date) else { return nil }
        let choice: Element
        if let id = window.alternateID {
            guard let other = first(where: { $0.task.id == id }) else { return nil }
            choice = other
        } else {
            choice = anchor
        }
        // Honor an earlier calendar appointment only while it can still fit.
        if let scheduled, choice.start > start, scheduled.start < choice.start,
           start.addingTimeInterval(scheduled.end.timeIntervalSince(scheduled.start)) <= window.limit {
            return scheduled
        }
        return .init(task: choice.task, start: start, end: Swift.min(start.addingTimeInterval(window.duration), window.limit))
    }

    func timelineDates<T>(from now: Date, timeZone: String?) -> [Date] where Element == UpNextBlock<T> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        var boundaries = Set<Date>()
        for block in self {
            boundaries.insert(calendar.startOfDay(for: block.start))
            boundaries.insert(block.start)
            boundaries.insert(block.end)
            guard let forecast = block.forecast else { continue }
            if let rolloverAt = forecast.rolloverAt { boundaries.insert(rolloverAt) }
            // Future reloads read the next batch from the same saved windows.
            let earliest = forecast.planningStart(at: now)
            var remaining = RolloverForecast.timelineLimit
            for window in forecast.windows where window.lastStart >= earliest {
                var start = Swift.max(window.start, earliest)
                while start <= window.lastStart && remaining > 0 {
                    boundaries.insert(forecast.transition(after: start, in: window))
                    remaining -= 1
                    start.addTimeInterval(RolloverForecast.quantum)
                }
                if remaining == 0 { break }
            }
        }
        return [now] + boundaries.filter { $0 > now }.sorted().prefix(RolloverForecast.timelineLimit - 1)
    }
}

#if !os(watchOS)
extension Workspace {
    func upcomingBlocks(at now: Date) -> [UpNextBlock<FTTask>] {
        let ready = availableTasks.filter {
            $0.status == "ready" && $0.remainingMinutes > 0 && !hasUnfinishedPrerequisites(for: $0)
        }
        let byID = Dictionary(ready.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let whole = Date.ISO8601FormatStyle()
        func date(_ value: String) -> Date? {
            (try? fractional.parse(value)) ?? (try? whole.parse(value))
        }
        var result = blocks.compactMap { block -> UpNextBlock<FTTask>? in
            guard let task = byID[block.taskId], let end = date(block.end),
                  let start = date(block.start), start < end else { return nil }
            return .init(task: task, start: start, end: end)
        }.sorted(by: UpNextBlock.precedes)
        guard let first = result.first else { return [] }
        let scheduled = Set(result.map { $0.task.id })
        // Unscheduled tasks take part in the server's rounding decision, but
        // only tasks with an actual calendar block can appear in the cache.
        let highest = result.first { $0.task.id == ready.first?.id }
        let windows = rolloverWindows(from: max(first.start, now), anchor: first,
                                      ranked: ready.filter { scheduled.contains($0.id) }, parse: date)
        if !windows.isEmpty {
            result[0].forecast = .init(highestRankedID: highest?.task.id, rolloverAt: highest?.end, windows: windows)
        }
        var alternatives = Set(windows.compactMap(\.alternateID))
        return result.filter { $0.end > now || $0.forecast != nil || alternatives.remove($0.task.id) != nil }
    }

    /// For each free interval, assign the starts that can fit the first
    /// candidate. Only the shorter tail can go to a lower-ranked task.
    private func rolloverWindows(from now: Date, anchor: UpNextBlock<FTTask>, ranked: [FTTask],
                                 parse: (String) -> Date?) -> [RolloverWindow] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: settings.timeZone) ?? .current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        func time(_ value: String, on day: Date) -> Date? {
            let parts = value.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            return calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day)
        }
        // A session spanning midnight or outside the working day cannot
        // have been produced by these settings. Keep its calendar bounds.
        guard settings.workDays.contains(calendar.component(.weekday, from: anchor.start) - 1),
              let open = time(settings.workStart, on: anchor.start), anchor.start >= open,
              let close = time(settings.workEnd, on: anchor.start), anchor.end <= close else { return [] }
        let earliest = RolloverForecast.quarter(now, rounding: .down)
        let firstDay = calendar.startOfDay(for: now)
        let busyTimes = busy.compactMap { event -> DateInterval? in
            guard let start = parse(event.start), let end = parse(event.end),
                  end > start, end > earliest else { return nil }
            return DateInterval(start: start, end: end)
        }.sorted { $0.start < $1.start }
        var windows: [RolloverWindow] = []
        // Match the planner's 42-day horizon, using local work hours across DST.
        for offset in 0..<42 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: firstDay),
                  settings.workDays.contains(calendar.component(.weekday, from: day) - 1),
                  let open = time(settings.workStart, on: day), let close = time(settings.workEnd, on: day),
                  close > earliest else { continue }
            let stamp = formatter.string(from: day)
            let candidates = ranked.filter { ($0.notBefore ?? "") <= stamp }
            var cursor = max(earliest, RolloverForecast.quarter(open, rounding: .up))
            func fill(until limit: Date) {
                guard cursor < limit else { return }
                for task in candidates {
                    let split = task.splittable && task.estimateMinutes >= 60
                    let minutes = split ? min(task.remainingMinutes, settings.maxBlockMinutes) : task.remainingMinutes
                    let duration = Double(minutes) * 60
                    let lastStart = RolloverForecast.quarter(limit.addingTimeInterval(split ? -60 : -duration), rounding: .down)
                    guard duration > 0, lastStart >= cursor else { continue }
                    windows.append(.init(start: cursor, lastStart: lastStart, limit: limit, duration: duration,
                                         alternateID: task.id == anchor.task.id ? nil : task.id))
                    cursor = lastStart.addingTimeInterval(RolloverForecast.quantum)
                    if cursor >= limit { break }
                }
            }
            for event in busyTimes where event.end > cursor {
                if event.start >= close { break }
                fill(until: RolloverForecast.quarter(event.start, rounding: .down))
                cursor = max(cursor, RolloverForecast.quarter(event.end, rounding: .up))
                if cursor >= close { break }
            }
            fill(until: close)
        }
        return windows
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
    let widgetAccess: FTMembership.WidgetAccess?

    init(workspace: Workspace, now: Date, updatedAt: Date) {
        self.updatedAt = updatedAt
        widgetAccess = workspace.membership?.widgetAccess
        timeZone = workspace.settings.timeZone
        blocks = workspace.upcomingBlocks(at: now).map { block in
            let task = block.task
            let preview = Preview(id: task.id, title: task.title, project: workspace.project(task.projectId)?.label,
                                  remaining: task.remainingLabel)
            return .init(task: preview, start: block.start, end: block.end, forecast: block.forecast)
        }
    }

    func preview(at date: Date) -> SharedPreview {
        let next = blocks.upNext(at: date)?.task
        let expired = next == nil && !blocks.isEmpty
        return .init(title: next?.title ?? (expired ? "Open Followthrough to sync" : "That’s it for today!"), taskId: next?.id,
                     project: next?.project, remaining: next?.remaining, updatedAt: updatedAt, hasSyncedWorkspace: !expired)
    }

    // WidgetKit may defer a reload. Pre-schedule a privacy-safe entry exactly
    // at expiry even if the app never foregrounds or a task spans the cutoff.
    func lockScreenDates(from now: Date) -> [Date] {
        guard let access = widgetAccess else { return timelineDates(from: now) }
        guard access.allowsDetails(at: now) else { return [now] }
        guard let end = access.until else { return timelineDates(from: now) }
        return timelineDates(from: now).filter { $0 < end } + [end]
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
