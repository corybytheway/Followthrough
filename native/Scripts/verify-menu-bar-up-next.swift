// Created by Cory McCabe
// xcrun swiftc native/Shared/Models.swift native/Shared/UpNext.swift native/App/MenuBarUpNext.swift native/Scripts/verify-menu-bar-up-next.swift -o /tmp/verify-up-next
import Foundation

@main
struct VerifyMenuBarUpNext {
    static func main() {
        let now = Date.iso("2026-12-12T23:30:00Z")!
        let project = FTProject(id: "film", name: "Behind The Film", shortName: "BTF",
                                aliases: ["Film"], description: "", color: "#4465FF")
        let task = FTTask(id: "current", title: "BTF: complete this", projectId: project.id,
                          notes: "", source: "", steps: [], estimateMinutes: 90, remainingMinutes: 90,
                          priority: .low, status: "ready", dueDate: nil, notBefore: nil, blockers: [],
                          splittable: true, createdAt: "", updatedAt: "", completedAt: nil, deletedAt: nil)
        var later = task
        later.id = "later"
        later.projectId = nil
        later.title = "Send invoice"
        later.priority = .top
        let current = FTBlock(id: "a", taskId: task.id, start: "2026-12-12T23:15:00.000Z", end: "2026-12-12T23:37:00Z")
        let future = FTBlock(id: "b", taskId: later.id, start: "2026-12-13T00:37:00Z", end: "2026-12-13T01:37:00Z")
        let settings = FTSettings(timeZone: "UTC", workStart: "00:00", workEnd: "23:59", workDays: [],
                                  maxBlockMinutes: 90, breakEveryMinutes: 90, breakMinutes: 15)
        var workspace = Workspace(projects: [project], tasks: [later, task], busy: [], blocks: [future, current],
                                  settings: settings, plannedAt: nil, currentDate: "2026-12-12", revision: 1, warnings: [])
        func display(at date: Date) -> MenuBarUpNext? {
            MenuBarUpNext.presentation(workspace: workspace, now: date).entry
        }
        func expect(_ title: String?, at date: Date = now) {
            let actual = display(at: date)?.title()
            precondition(actual == title, "Expected \(title ?? "icon only"), got \(actual ?? "icon only")")
        }

        expect("BTF: complete t… (7m left)")
        let entry = display(at: now)!
        precondition(entry.title(characterLimit: 8) == "BTF: com… (7m left)")
        precondition(entry.title(characterLimit: 10) == "BTF: compl… (7m left)")
        precondition(entry.title(characterLimit: 18) == entry.fullTitle)
        precondition(entry.title(characterLimit: 30) == entry.fullTitle)
        precondition(entry.title() == "BTF: complete t… (7m left)")
        precondition(display(at: now)?.task == task)
        precondition(display(at: now)?.fullTitle == "BTF: complete this (7m left)")
        precondition(MenuBarUpNext.presentation(workspace: workspace, now: now).refreshAt == now.addingTimeInterval(60))
        expect("BTF: complete t… (6m left)", at: now.addingTimeInterval(60))
        expect("BTF: complete t… (1m left)", at: current.endDate.addingTimeInterval(-0.1))
        expect("Send invoice (in 1hr)", at: current.endDate)
        expect("Send invoice (in 1m)", at: future.startDate.addingTimeInterval(-1))
        expect("Send invoice (1hr left)", at: future.startDate)
        expect(nil, at: future.endDate)
        print("PASS: active block, minute ticks, block boundaries, priority, midnight and no upcoming task")

        workspace.blocks = [future]
        expect("Send invoice (in 1hr 7m)")
        precondition(workspace.todayTasks(at: now).isEmpty)
        precondition(display(at: now)?.task == workspace.nextScheduledTask(at: now))
        precondition(WidgetPlan(workspace: workspace, now: now, updatedAt: now).preview(at: now).taskId == later.id)
        print("PASS: menu and widget show tomorrow's first task when Today is empty")
        precondition(display(at: now)?.title(characterLimit: 5) == "Send inv… (in 1hr 7m)")
        print("PASS: adjustable length, unchanged full title and intact countdown in both modes")
        let midMinute = MenuBarUpNext.presentation(workspace: workspace, now: now.addingTimeInterval(33))
        precondition(midMinute.refreshAt == now.addingTimeInterval(60))
        workspace.blocks += [current]
        for status in ["done", "archived", "waiting"] {
            workspace.tasks[1].status = status
            expect("Send invoice (in 1hr 7m)")
        }
        workspace.tasks[1] = task
        workspace.tasks[1].blockers = [later.id]
        expect("Send invoice (in 1hr 7m)")
        workspace.tasks[1] = task
        workspace.blocks = [FTBlock(id: "bad", taskId: task.id, start: "invalid", end: future.end),
                            FTBlock(id: "missing", taskId: "missing", start: current.start, end: current.end)]
        expect(nil)
        workspace.blocks = []
        expect(nil)
        precondition(MenuBarUpNext.presentation(workspace: workspace, now: now).refreshAt == nil)
        print("PASS: upcoming, inactive, blocked, missing, invalid and empty schedules")

        verifyWorkHours(workspace, task: later)

        workspace.blocks = [current]
        workspace.tasks[1].title = "123456789012345678901234567890"
        for limit in [30, 50] {
            precondition(display(at: now)?.title(characterLimit: limit) == "BTF: 1234567890123456789012345… (7m left)")
        }
        print("PASS: 8–30 character range including previously saved limits of 5 and 50")
        workspace.tasks[1].title = "⚡️ Film: Behind The Film: BTF: 123456789🎬"
        expect("BTF: 123456789🎬 (7m left)")
        workspace.tasks[1].title = "123456789👩🏽‍💻 plus"
        expect("BTF: 123456789👩🏽‍💻… (7m left)")
        workspace.tasks[1].title = "Cut\nfilm"
        expect("BTF: Cut film (7m left)")
        print("PASS: single project label, 15-character limit including spaces, emoji and newlines")
    }

    private static func verifyWorkHours(_ original: Workspace, task: FTTask) {
        var workspace = original
        workspace.settings.timeZone = "America/Los_Angeles"
        workspace.settings.workDays = Array(0...6)
        workspace.settings.workStart = "09:00"
        workspace.settings.workEnd = "23:30"
        func schedule(_ start: String, _ end: String) {
            workspace.blocks = [FTBlock(id: "session", taskId: task.id, start: start, end: end)]
        }
        func check(_ stamp: String, _ expected: String?, refresh: String? = nil, line: UInt = #line) {
            let result = MenuBarUpNext.presentation(workspace: workspace, now: Date.iso(stamp)!)
            let actual = result.entry?.fullTitle
            precondition(actual == expected, "\(stamp): expected \(expected ?? "quiet"), got \(actual ?? "quiet")", line: line)
            if let refresh {
                precondition(result.refreshAt == Date.iso(refresh)!, "\(stamp): expected refresh at \(refresh)", line: line)
            }
        }

        schedule("2026-12-15T09:00:00-08:00", "2026-12-15T10:00:00-08:00")
        let preview = "2026-12-15T07:30:00-08:00"
        for stamp in ["2026-12-14T23:59:59-08:00", "2026-12-15T00:00:00-08:00",
                      "2026-12-15T02:00:00-08:00", "2026-12-15T02:17:29.691-08:00",
                      "2026-12-15T07:29:59-08:00"] {
            check(stamp, nil, refresh: preview)
        }
        let lateNight = Date.iso("2026-12-15T10:17:29.691Z")!
        precondition(workspace.nextScheduledTask(at: lateNight)?.id == task.id)
        let widget = WidgetPlan(workspace: workspace, now: lateNight, updatedAt: lateNight)
        precondition(widget.preview(at: lateNight).taskId == task.id)
        check(preview, "Send invoice (in 1hr 30m)", refresh: "2026-12-15T07:31:00-08:00")
        check("2026-12-15T08:59:59-08:00", "Send invoice (in 1m)", refresh: "2026-12-15T09:00:00-08:00")
        check("2026-12-15T09:00:00-08:00", "Send invoice (1hr left)")
        print("PASS: Dec 15 late night, midnight, exact 90-minute reveal, unchanged widget and shared selection")

        schedule("2026-12-15T15:00:00-08:00", "2026-12-15T16:00:00-08:00")
        workspace.busy = [FTBusy(id: "meeting", title: "Meeting", start: "2026-12-15T12:00:00-08:00",
                                 end: "2026-12-15T15:00:00-08:00", source: "manual")]
        check("2026-12-15T08:59:59-08:00", nil, refresh: "2026-12-15T09:00:00-08:00")
        check("2026-12-15T09:00:00-08:00", "Send invoice (in 6hr)")
        check("2026-12-15T12:00:00-08:00", "Send invoice (in 3hr)")
        workspace.busy = []
        schedule("2026-12-15T23:00:00-08:00", "2026-12-15T23:30:00-08:00")
        check("2026-12-15T15:30:00-08:00", "Send invoice (in 7hr 30m)")
        check("2026-12-15T23:29:59-08:00", "Send invoice (1m left)", refresh: "2026-12-15T23:30:00-08:00")
        check("2026-12-15T23:30:00-08:00", nil, refresh: "2026-12-16T07:30:00-08:00")
        print("PASS: delayed first task, long break, UTC midnight and unfinished work rolling into tomorrow")

        schedule("2026-12-14T23:30:00-08:00", "2026-12-15T01:00:00-08:00")
        check("2026-12-14T23:59:59-08:00", "Send invoice (1hr 1m left)")
        check("2026-12-15T00:00:00-08:00", "Send invoice (1hr left)")
        check("2026-12-15T01:00:00-08:00", nil)
        workspace.settings.workStart = "22:00"
        workspace.settings.workEnd = "06:00"
        workspace.settings.workDays = [1] // Monday only
        schedule("2026-12-15T04:30:00-08:00", "2026-12-15T05:30:00-08:00")
        check("2026-12-14T21:59:59-08:00", nil, refresh: "2026-12-14T22:00:00-08:00")
        check("2026-12-14T22:00:00-08:00", "Send invoice (in 6hr 30m)")
        check("2026-12-15T02:00:00-08:00", "Send invoice (in 2hr 30m)")
        schedule("2026-12-15T06:00:00-08:00", "2026-12-15T06:30:00-08:00")
        check("2026-12-15T02:00:00-08:00", nil, refresh: "2026-12-15T04:30:00-08:00")
        schedule("2026-12-15T04:30:00-08:00", "2026-12-15T05:30:00-08:00")
        workspace.settings.workDays = [2] // Tuesday's shift starts that evening.
        check("2026-12-15T02:00:00-08:00", nil, refresh: "2026-12-15T03:00:00-08:00")
        print("PASS: running block across midnight and overnight hours anchored to the opening weekday")

        workspace.settings.workStart = "05:00"
        workspace.settings.workEnd = "13:00"
        schedule("2026-12-15T05:00:00-08:00", "2026-12-15T06:00:00-08:00")
        check("2026-12-15T03:29:59-08:00", nil, refresh: "2026-12-15T03:30:00-08:00")
        check("2026-12-15T03:30:00-08:00", "Send invoice (in 1hr 30m)")
        workspace.settings.workDays = [0]
        workspace.settings.workStart = "04:00"
        schedule("2026-03-08T04:00:00-07:00", "2026-03-08T05:00:00-07:00")
        check("2026-03-08T01:30:00-08:00", "Send invoice (in 1hr 30m)")
        workspace.settings.workStart = "02:00"
        schedule("2026-11-01T02:00:00-08:00", "2026-11-01T03:00:00-08:00")
        check("2026-11-01T01:00:00-07:00", nil, refresh: "2026-11-01T01:30:00-07:00")
        check("2026-11-01T01:00:00-08:00", "Send invoice (in 1hr)")
        print("PASS: early mornings and elapsed preview time across both daylight-saving transitions")
    }
}
