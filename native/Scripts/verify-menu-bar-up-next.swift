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
        func display(at date: Date) -> MenuBarUpNext? { MenuBarUpNext(workspace: workspace, now: date) }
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
        precondition(display(at: now)?.refreshAt == now.addingTimeInterval(60))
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
        precondition(display(at: now.addingTimeInterval(33))?.refreshAt == now.addingTimeInterval(60))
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
        print("PASS: upcoming, inactive, blocked, missing, invalid and empty schedules")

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
}
