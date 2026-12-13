// Created by Cory McCabe
import Foundation

/// Forecast the first placement after a session expires. A shorter scheduled
/// task may fit a gap instead. No busy event details enter either cache.
struct RolloverSlot: Codable, Equatable, Sendable {
    static let quantum: TimeInterval = 15 * 60
    let start: Date
    let end: Date
    let alternateID: String?
    var expires: Date { min(end, start.addingTimeInterval(Self.quantum)) }
}

struct RolloverForecast: Codable, Equatable, Sendable {
    let highestRankedID: String
    let slots: [RolloverSlot]
}

/// The calendar fixes the order. Each surface carries only the task fields it needs.
struct UpNextBlock<Task: Identifiable & Codable & Equatable & Sendable>: Codable, Equatable, Sendable where Task.ID == String {
    let task: Task
    let start: Date
    let end: Date

    var rollover: RolloverForecast? = nil

    static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        (lhs.start, lhs.task.id, lhs.end) < (rhs.start, rhs.task.id, rhs.end)
    }
}

extension Array {
    // A day boundary must not hide the next scheduled session or cut an
    // active session short. Start is inclusive and end is exclusive.
    func upNext<T>(at date: Date) -> Element? where Element == UpNextBlock<T> {
        let scheduled = lazy.filter { $0.end > date && $0.start < $0.end }.min(by: Element.precedes)
        // Keep the live calendar until a session expires. Elapsed time
        // alone does not complete work (lib/scheduler.ts).
        guard let prior = first(where: { $0.rollover != nil && $0.end <= date }),
              let forecast = prior.rollover else { return scheduled }
        // The planner preserves a running highest-ranked session even if
        // there is no longer room to start that task from scratch.
        if let scheduled, scheduled.start <= date, scheduled.task.id == forecast.highestRankedID {
            return scheduled
        }
        guard let slot = forecast.slots.first(where: { $0.expires > date }) else { return scheduled }
        let choice: Element
        if let id = slot.alternateID {
            guard let other = first(where: { $0.task.id == id }) else { return scheduled }
            choice = other
        } else {
            choice = prior
        }
        if let scheduled {
            // Preserve a real active split and never pull a later appointment
            // ahead of an earlier one solely because its priority is higher.
            if scheduled.task.id == choice.task.id && scheduled.start <= date { return scheduled }
            if choice.start > slot.start && scheduled.start < choice.start { return scheduled }
        }
        return .init(task: choice.task, start: slot.start, end: slot.end)
    }

    func timelineDates<T>(from now: Date, timeZone: String?) -> [Date] where Element == UpNextBlock<T> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        var boundaries = Set<Date>()
        for block in self {
            boundaries.insert(calendar.startOfDay(for: block.start))
            boundaries.insert(block.start)
            boundaries.insert(block.end)
            for slot in block.rollover?.slots ?? [] {
                boundaries.insert(slot.start)
                boundaries.insert(slot.expires)
            }
        }
        return [now] + boundaries.filter { $0 > now }.sorted()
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
        // A task with no placement (for example a nine-hour unsplittable
        // task in an eight-hour day) must not suppress all other rollovers.
        let scheduled = Set(result.map { $0.task.id })
        let ranked = ready.filter { scheduled.contains($0.id) }
        let slots = rolloverSlots(after: first, now: now, ranked: ranked, parse: date)
        if let highest = ranked.first, !slots.isEmpty {
            result[0].rollover = .init(highestRankedID: highest.id, slots: slots)
        }
        var alternatives = Set(slots.compactMap(\.alternateID))
        // Retain one copy of any elapsed task that can fill a later gap.
        return result.filter { $0.end > now || $0.rollover != nil || alternatives.remove($0.task.id) != nil }
    }

    /// Only the first placement matters for Up Next. Forecast through
    /// the next available workday even when it already has a cached plan.
    private func rolloverSlots(after block: UpNextBlock<FTTask>, now: Date,
                               ranked: [FTTask], parse: (String) -> Date?) -> [RolloverSlot] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: settings.timeZone) ?? .current
        func minutes(_ time: String) -> Int? {
            let parts = time.split(separator: ":").compactMap { Int($0) }
            return parts.count == 2 ? parts[0] * 60 + parts[1] : nil
        }
        guard let workStart = minutes(settings.workStart), let workEnd = minutes(settings.workEnd),
              let firstDay = calendar.dateInterval(of: .day, for: block.start),
              settings.workDays.contains(calendar.component(.weekday, from: block.start) - 1),
              (block.task.notBefore ?? "") <= day(block.start) else { return [] }
        let busyTimes = busy.compactMap { event -> DateInterval? in
            guard let start = parse(event.start), let end = parse(event.end),
                  end > start, end > block.end else { return nil }
            return DateInterval(start: start, end: end)
        }.sorted { $0.start < $1.start }
        let quantum = RolloverSlot.quantum
        let earliest = Date(timeIntervalSince1970: floor(max(block.end, now).timeIntervalSince1970 / quantum) * quantum)
        var slots: [RolloverSlot] = []
        // Use local dates across DST, skipping fully booked workdays.
        // Bound the search to the planner's 42-day horizon.
        for offset in 0..<42 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: firstDay.start),
                  settings.workDays.contains(calendar.component(.weekday, from: date) - 1),
                  let interval = calendar.dateInterval(of: .day, for: date),
                  interval.end > earliest else { continue }
            let count = slots.count
            let stamp = day(interval.start)
            let candidates = ranked.filter { ($0.notBefore ?? "") <= stamp }
            var start = max(interval.start, earliest)
            while start < interval.end {
                defer { start.addTimeInterval(quantum) }
                let clock = calendar.component(.hour, from: start) * 60 + calendar.component(.minute, from: start)
                guard clock >= workStart, clock < workEnd else { continue }
                var space = workEnd - clock
                if let conflict = busyTimes.first(where: { $0.end > start && $0.start < interval.end }) {
                    space = min(space, Int(floor(conflict.start.timeIntervalSince(start) / quantum)) * 15)
                }
                guard space > 0 else { continue }
                for task in candidates {
                    let split = task.splittable && task.estimateMinutes >= 60
                    let length = split ? min(task.remainingMinutes, settings.maxBlockMinutes, space) : task.remainingMinutes
                    guard length > 0, length <= space else { continue }
                    let end = start.addingTimeInterval(Double(length) * 60)
                    guard end <= interval.end else { continue }
                    slots.append(.init(start: start, end: end, alternateID: task.id == block.task.id ? nil : task.id))
                    break
                }
            }
            if offset > 0 && slots.count > count { break }
        }
        return slots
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
        blocks = workspace.upcomingBlocks(at: now).map { block in
            let task = block.task
            let preview = Preview(id: task.id, title: task.title, project: workspace.project(task.projectId)?.label,
                                  remaining: task.remainingLabel)
            return .init(task: preview, start: block.start, end: block.end, rollover: block.rollover)
        }
    }

    func preview(at date: Date) -> SharedPreview {
        let next = blocks.upNext(at: date)?.task
        return .init(title: next?.title ?? "That’s it for today!", taskId: next?.id,
                     project: next?.project, remaining: next?.remaining, updatedAt: updatedAt, hasSyncedWorkspace: true)
    }

    func timelineDates(from now: Date) -> [Date] {
        // Reloading can schedule the next batch from the complete on-disk plan.
        Array(blocks.timelineDates(from: now, timeZone: timeZone).prefix(128))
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
