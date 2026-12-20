// Created by Cory McCabe
import Foundation

// xcrun swiftc native/Shared/Models.swift native/Scripts/verify-task-duration.swift -o /tmp/followthrough-task-duration
@main
struct VerifyTaskDuration {
    static func main() {
        var task = FTTask(id: "test", title: "Proposal", projectId: nil, notes: "", source: "",
                          steps: [], estimateMinutes: 120, remainingMinutes: 120, priority: .medium,
                          status: "ready", dueDate: nil, notBefore: nil, blockers: [], splittable: true,
                          createdAt: "test", updatedAt: "test")
        var time = TaskTimeDraft(task)
        precondition(time.changes.isEmpty && time.remaining == 120)
        time.selectedEstimate = 60
        precondition(time.changes == ["estimateMinutes": .number(60)] && time.remaining == 60)
        time.worked = "30"
        precondition(time.remaining == 30 && time.changes["loggedMinutes"] == .number(30))
        time.selectedEstimate = 120
        precondition(time.remaining == 90)
        time.left = "60"
        precondition(time.estimate == 90 && time.logged == 30 && time.remaining == 60)
        time.left = ""
        time.worked = "105"
        precondition(time.remaining == 15)
        time.worked = "120"
        precondition(!time.valid(for: "ready") && time.valid(for: "done"))
        time.left = "15"
        precondition(time.estimate == 135 && time.remaining == 15 && time.valid(for: "ready"))
        for bad in ["-1", "0", "2.5", "1e2", "60001", "99999999999999999999999"] {
            time.worked = bad
            precondition(!time.valid(for: "ready"))
        }
        task.remainingMinutes = 90
        var legacy = TaskTimeDraft(task)
        precondition(legacy.changes.isEmpty && legacy.logged == 0 && legacy.remaining == 90)
        legacy.selectedEstimate = 180
        precondition(!legacy.valid(for: "ready") && legacy.projected == nil)
        legacy.left = "90"
        precondition(legacy.valid(for: "ready") && legacy.logged == 0)
        precondition(TaskEditReconciliation.changedFields(legacy.changes, from: task)["remainingMinutes"] == .number(90))
        task.loggedMinutes = 30
        var known = TaskTimeDraft(task)
        known.selectedEstimate = 60
        precondition(known.remaining == 30 && known.logged == 30 && known.changes == ["estimateMinutes": .number(60)])
        known.worked = "15"
        precondition(known.logged == 45 && known.remaining == 15)
        precondition(known.changes["loggedMinutes"] == .number(45))
        precondition((try? JSONDecoder().decode(FTTask.self, from: JSONEncoder().encode(task))) == task)
        print("PASS: estimate revisions, work entries, explicit completion and legacy confirmation")
        precondition(FTTask.durationPresets.map(FTTask.duration) == [
            "15m", "30m", "45m", "1h", "1h 30m", "2h", "3h", "4h", "6h", "1d", "2d", "3d", "1w"
        ])
        precondition(FTTask.workdayMinutes == 480 && FTTask.workweekMinutes == 2400)
        precondition(Set(FTTask.durationPresets).count == FTTask.durationPresets.count)
        for (minutes, expected) in [(1, 15), (15, 15), (16, 30), (46, 60),
            (75, 90), (90, 90), (91, 120), (241, 360), (361, 480), (481, 720),
            (1800, 1920), (2401, 2640), (10080, 10080), (59999, 60000), (60000, 60000)] {
            precondition(FTTask.durationPreset(minutes) == expected)
        }
        for minutes in 1...FTTask.maxTaskMinutes {
            let rounded = FTTask.durationPreset(minutes)
            precondition(FTTask.durationPreset(rounded) == rounded)
            precondition(rounded >= minutes && rounded <= FTTask.maxTaskMinutes)
        }
        for (estimate, remaining, roundedEstimate, roundedRemaining) in [(75, 30, 90, 45), (120, 75, 120, 75), (75, 75, 90, 90)] {
            let rounded = FTTask.editorDurations(estimate: estimate, remaining: remaining)
            precondition(rounded.estimate == roundedEstimate && rounded.remaining == roundedRemaining)
        }
        let reopened = FTTask.editorDurations(estimate: 2640, remaining: 255)
        precondition(reopened.estimate == 2640 && reopened.remaining == 255)
        let options = FTTask.durationOptions([2400, 2640, 2640])
        precondition(options.contains(2640) && options == FTTask.durationOptions(options + [60]))
        for (minutes, label) in [(720, "1d 4h"), (960, "2d"), (1800, "3d 6h"), (2640, "1w 4h"), (60000, "25w"), (0, "0m")] {
            precondition(FTTask.duration(minutes) == label)
        }
        for minutes in [59, 60, 89, 90, 120] {
            precondition(TaskSplitPreference.allow.allowsSplitting(estimate: minutes) == (minutes >= 60))
            precondition(TaskSplitPreference.automatic.allowsSplitting(estimate: minutes) == (minutes >= 90))
            precondition(!TaskSplitPreference.single.allowsSplitting(estimate: minutes))
        }
        print("PASS: duration presets, split preferences, calendar-derived durations, and progress preservation")
    }
}
