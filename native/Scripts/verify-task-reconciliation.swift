// Created by Cory McCabe
import Foundation

@main struct VerifyTaskReconciliation {
    struct Failure: Error { let message: String }
    static var checks = 0
    static func expect(_ description: String, _ condition: Bool) throws {
        guard condition else { throw Failure(message: description) }
        checks += 1; print("PASS: " + description)
    }
    static func task() -> FTTask {
        FTTask(id: "test", title: "Original title", projectId: nil, notes: "Original notes", source: "Original request", steps: [], estimateMinutes: 30, remainingMinutes: 30, priority: .medium, status: "ready", dueDate: nil, notBefore: nil, blockers: [], splittable: true, createdAt: "2026-10-01T09:00:00Z", updatedAt: "2026-10-15T09:00:00Z")
    }
    static func edit(_ patch: [String: JSONValue], base: FTTask?) -> PendingMutation {
        var patch = patch; patch["expectedUpdatedAt"] = .string(task().updatedAt)
        return PendingMutation(endpoint: "api/native/workspace", body: ["action": .string("update_task"), "id": .string("test"), "task": .object(patch)], title: "Test", baseTask: base)
    }
    static func isReview(_ resolution: TaskEditReconciliation.Resolution) -> Bool {
        if case .review = resolution { return true }; return false
    }
    static func readyToSend(_ operation: PendingMutation, after confirmed: FTTask) -> Bool {
        guard case .object(let patch) = operation.body["task"],
              patch["expectedUpdatedAt"] == .string(confirmed.updatedAt),
              case .retry = TaskEditReconciliation.resolve(operation, latest: confirmed) else { return false }
        return true
    }
    static func verifyPendingWorkLogs() throws {
        var base = task()
        base.estimateMinutes = 120
        base.remainingMinutes = 120
        base.splitPreference = .automatic
        func log(_ minutes: Int, on shown: FTTask) -> [String: JSONValue] {
            var draft = TaskTimeDraft(shown)
            draft.logging = true
            draft.worked = String(minutes)
            return TaskEditReconciliation.changedFields(draft.changes, from: shown)
        }
        let firstPatch = log(30, on: base)
        let first = edit(firstPatch, base: base)
        let shown = TaskCompletionPresentation.task(base, operations: [first], blocked: nil)
        try expect("Reopening shows the pending 30 minutes and 90 left without changing the server snapshot",
                   shown.loggedMinutes == 30 && shown.remainingMinutes == 90 && shown.updatedAt == base.updatedAt
                   && first.baseTask == base && base.loggedMinutes == nil && base.remainingMinutes == 120)
        try expect("Saving the same draft again still counts as a duplicate",
                   TaskEditReconciliation.isLatestQueuedPatch(firstPatch, taskID: base.id, operations: [first]))

        var confirmed = base
        confirmed.updatedAt = "2026-10-15T09:04:00Z"
        confirmed.loggedMinutes = 30
        confirmed.remainingMinutes = 90
        try expect("A retried log already in the snapshot is counted once",
                   TaskCompletionPresentation.task(confirmed, operations: [first], blocked: nil) == confirmed)
        for minutes in [30, 45, 15] {
            let secondPatch = log(minutes, on: shown)
            let total = 30 + minutes
            try expect("A new \(minutes)m entry sends \(total)m even before the first save returns",
                       secondPatch == ["loggedMinutes": .number(Double(total))]
                       && !TaskEditReconciliation.isLatestQueuedPatch(secondPatch, taskID: base.id, operations: [first]))
            let second = edit(secondPatch, base: shown)
            let data = try JSONEncoder().encode([first, second])
            let restored = try JSONDecoder().decode([PendingMutation].self, from: data)
            let reopened = TaskCompletionPresentation.task(base, operations: restored, blocked: nil)
            try expect("Relaunch restores \(total)m without adding cumulative logs twice",
                       reopened.loggedMinutes == total && reopened.remainingMinutes == 120 - total)
            let next = TaskEditReconciliation.advance(restored[1], after: restored[0], confirmed: confirmed)
            let afterSync = TaskCompletionPresentation.task(confirmed, operations: [next], blocked: nil)
            try expect("After the first acknowledgment the \(total)m edit can sync without review",
                       readyToSend(next, after: confirmed) && afterSync.loggedMinutes == total
                       && afterSync.remainingMinutes == 120 - total)
        }

        var newer = confirmed
        newer.loggedMinutes = 45
        newer.remainingMinutes = 75
        try expect("An older queued log cannot undo newer work",
                   TaskCompletionPresentation.task(newer, operations: [first], blocked: nil) == newer)
        let shorter = edit(["estimateMinutes": .number(60)], base: shown)
        let revised = TaskCompletionPresentation.task(base, operations: [first, shorter], blocked: nil)
        var finished = TaskTimeDraft(revised)
        finished.worked = "30"
        try expect("A pending estimate and log agree on when more time or completion is needed",
                   revised.estimateMinutes == 60 && revised.remainingMinutes == 30
                   && !finished.valid(for: "ready") && finished.valid(for: "done"))
        var parked = first
        parked.needsTaskReview = true
        try expect("A paused log cannot replace the server values",
                   TaskCompletionPresentation.task(base, operations: [parked], blocked: nil) == base
                   && TaskCompletionPresentation.task(base, operations: [first], blocked: first) == base)
    }
    static func verifyQueuedDurations() throws {
        var base = task()
        base.estimateMinutes = 120
        base.remainingMinutes = 120
        base.estimateProvisional = false
        base.splitPreference = .automatic

        // Both saves use the same snapshot while the first request is in flight.
        var draft = TaskTimeDraft(base)
        draft.selectedEstimate = 180
        let first = edit(draft.changes, base: base)
        draft.selectedEstimate = 240
        let second = edit(draft.changes, base: base)
        var confirmed = base
        confirmed.updatedAt = "2026-10-15T09:04:00Z"
        confirmed.estimateMinutes = 180
        confirmed.remainingMinutes = 180
        let next = TaskEditReconciliation.advance(second, after: first, confirmed: confirmed)
        try expect("Queued 2h to 3h to 4h edits advance the calculated remainder",
                   next.baseTask?.remainingMinutes == 180 && readyToSend(next, after: confirmed))
        try expect("The queued edit keeps its request ID and sends only the new total",
                   next.id == second.id && TaskEditReconciliation.patch(next) == ["estimateMinutes": .number(240)])

        var work = TaskTimeDraft(base)
        work.worked = "30"
        let log = edit(work.changes, base: base)
        var logged = base
        logged.updatedAt = confirmed.updatedAt
        logged.loggedMinutes = 30
        logged.remainingMinutes = 90
        let afterLog = TaskEditReconciliation.advance(second, after: log, confirmed: logged)
        try expect("An estimate queued behind a work log keeps the logged minutes and new remainder",
                   afterLog.baseTask?.loggedMinutes == 30 && afterLog.baseTask?.remainingMinutes == 90
                   && readyToSend(afterLog, after: logged))
        let firstAfterLog = TaskEditReconciliation.advance(first, after: log, confirmed: logged)
        var revised = logged
        revised.updatedAt = "2026-10-15T09:05:00Z"
        revised.estimateMinutes = 180
        revised.remainingMinutes = 150
        let third = TaskEditReconciliation.advance(afterLog, after: firstAfterLog, confirmed: revised)
        try expect("A third queued edit carries the earlier work log through a second acknowledgment",
                   third.baseTask?.remainingMinutes == 150 && readyToSend(third, after: revised))

        var provisional = base
        provisional.estimateProvisional = true
        var shorter = confirmed
        shorter.estimateMinutes = 60
        shorter.remainingMinutes = 60
        shorter.splittable = false
        let shortened = TaskEditReconciliation.advance(edit(draft.changes, base: provisional),
            after: edit(["estimateMinutes": .number(60)], base: provisional), confirmed: shorter)
        try expect("Confirming an estimate across the automatic split threshold advances both flags",
                   readyToSend(shortened, after: shorter))

        var remote = confirmed
        remote.remainingMinutes = 150
        let differentLeft = TaskEditReconciliation.advance(second, after: first, confirmed: remote)
        try expect("Unexpected remaining time still requires review",
                   isReview(TaskEditReconciliation.resolve(differentLeft, latest: remote)))
        remote.loggedMinutes = 30
        let differentLog = TaskEditReconciliation.advance(second, after: first, confirmed: remote)
        try expect("Another device's work log cannot be attributed to our estimate",
                   isReview(TaskEditReconciliation.resolve(differentLog, latest: remote)))
        remote = confirmed
        remote.splitPreference = .single
        remote.splittable = false
        let differentSplit = TaskEditReconciliation.advance(second, after: first, confirmed: remote)
        try expect("A remote split preference stays protected after an estimate edit",
                   isReview(TaskEditReconciliation.resolve(differentSplit, latest: remote)))

        var otherBase = base
        otherBase.remainingMinutes = 105
        let pendingSplit = edit(["splitPreference": .string("single")], base: otherBase)
        let unrelated = TaskEditReconciliation.advance(pendingSplit, after: first, confirmed: confirmed)
        try expect("A different starting remainder cannot be replaced by our calculated one",
                   unrelated.baseTask?.remainingMinutes == 105
                   && isReview(TaskEditReconciliation.resolve(unrelated, latest: confirmed)))
    }
    static func main() throws {
        let base = task()
        var draft = base
        draft.splitPreference = base.savedSplitPreference
        try expect("Opening a legacy task is read only", draft.edits(since: base).isEmpty)
        draft.title += "   "
        try expect("Trailing spaces do not create a save", draft.edits(since: base).isEmpty)
        draft.title = "  First revision  "
        let titlePatch = draft.edits(since: base)
        try expect("Autosave sends just the normalized title", titlePatch == ["title": .string("First revision")])
        let firstSave = TaskEditReconciliation.applying(titlePatch, to: base)
        try expect("An acknowledgment does not disturb ongoing typing", draft.edits(since: firstSave).isEmpty && draft.title.hasSuffix("  "))
        var incoming = base
        incoming.updatedAt = "2026-10-15T09:00:02Z"
        incoming.notes = "From the other device"
        incoming.estimateMinutes = 97
        incoming.steps = [.init(id: "a", title: "Shared step", done: true)]
        let idle = TaskEditReconciliation.refreshedDraft(base, saved: base, latest: incoming)
        try expect("A live update to a clean editor does not echo a new save", idle?.edits(since: incoming).isEmpty == true)
        try expect("Incoming details include the exact duration and checklist", idle?.estimateMinutes == 97 && idle?.steps.first?.done == true)
        try expect("An incoming estimate preserves a work log in progress",
                   TaskEditReconciliation.refreshedDraft(base, saved: base, latest: incoming, editingTime: true) == nil)
        var workLog = TaskTimeDraft(base)
        workLog.worked = "10"
        let afterLog = TaskEditReconciliation.applying(workLog.changes.merging(titlePatch) { _, edit in edit }, to: base)
        try expect("Autosaving a name and work together deducts minutes exactly once",
                   afterLog.title == firstSave.title && afterLog.loggedMinutes == 10 && afterLog.remainingMinutes == 20)
        try expect("Reapplying the cumulative work log is idempotent",
                   TaskEditReconciliation.applying(workLog.changes, to: afterLog) == afterLog)
        var remoteNotes = base
        remoteNotes.notes = "New details"
        try expect("Unrelated remote notes appear while entering work",
                   TaskEditReconciliation.refreshedDraft(base, saved: base, latest: remoteNotes, editingTime: true)?.notes == remoteNotes.notes)
        let combined = TaskEditReconciliation.refreshedDraft(draft, saved: base, latest: incoming)
        try expect("Incoming notes preserve text still being typed", combined?.title == draft.title && combined?.notes == incoming.notes)
        try expect("A local edit after refresh only patches the typed field", combined?.edits(since: incoming) == titlePatch && combined?.updatedAt == incoming.updatedAt)
        var typing = draft
        typing.title = ""
        try expect("An invalid local draft survives a remote change", TaskEditReconciliation.refreshedDraft(typing, saved: base, latest: incoming)?.title == "")
        typing = base
        typing.notes += " "
        incoming.notes = base.notes
        try expect("Space before the next word survives unrelated updates", TaskEditReconciliation.refreshedDraft(typing, saved: base, latest: incoming)?.notes == typing.notes)
        typing = base
        typing.remainingMinutes = 12
        try expect("Remote estimates protect an unfinished duration edit", TaskEditReconciliation.refreshedDraft(typing, saved: base, latest: incoming) == nil)
        incoming.title = "Remote title"
        try expect("Competing titles keep the original conflict baseline", TaskEditReconciliation.refreshedDraft(draft, saved: base, latest: incoming) == nil)
        incoming.title = firstSave.title
        try expect("The same title on both devices retains the local cursor text", TaskEditReconciliation.refreshedDraft(draft, saved: base, latest: incoming)?.title == draft.title)
        incoming.deletedAt = incoming.updatedAt
        try expect("A deleted task cannot replace the draft", TaskEditReconciliation.refreshedDraft(draft, saved: base, latest: incoming) == nil)
        draft.title = base.title
        let undoPatch = draft.edits(since: firstSave)
        try expect("Restoring the opening title is a real second edit", undoPatch == ["title": .string(base.title)])
        let titleEdit = edit(titlePatch, base: base)
        let undoEdit = edit(undoPatch, base: firstSave)
        var acknowledged = firstSave
        acknowledged.updatedAt = "2026-10-15T09:00:01Z"
        let undo = TaskEditReconciliation.advance(undoEdit, after: titleEdit, confirmed: acknowledged)
        if case .object(let fields) = undo.body["task"] {
            try expect("An in-flight reversal uses the first acknowledgment", fields["expectedUpdatedAt"] == .string(acknowledged.updatedAt))
        } else { throw Failure(message: "Missing reversal") }
        let deletion = PendingMutation(endpoint: "api/native/workspace",
            body: ["action": .string("delete_task"), "id": .string(base.id), "expectedUpdatedAt": .string(base.updatedAt)],
            title: firstSave.title, baseTask: firstSave)
        let advancedDelete = TaskEditReconciliation.advance(deletion, after: titleEdit, confirmed: acknowledged)
        try expect("Deleting after autosave uses the confirmed version", advancedDelete.body["expectedUpdatedAt"] == .string(acknowledged.updatedAt))
        var remote = acknowledged
        remote.notes = "Edited elsewhere"
        try expect("Deleting never advances past unseen edits", TaskEditReconciliation.advance(deletion, after: titleEdit, confirmed: remote).body == deletion.body)

        draft = firstSave
        draft.notes = "Added notes"
        draft.steps = [FTStep(id: "step", title: "Check this", done: true)]
        draft.priority = .high
        draft.projectId = "project"
        draft.notBefore = "2026-11-01"
        draft.dueDate = "2026-11-10"
        draft.blockers = ["other"]
        draft.estimateMinutes = 75
        draft.remainingMinutes = 17
        draft.allowsSplitting = true
        let details = edit(draft.edits(since: firstSave), base: firstSave)
        let pending = try JSONDecoder().decode([PendingMutation].self, from: JSONEncoder().encode([titleEdit, details]))
        let projected = TaskCompletionPresentation.task(base, operations: pending, blocked: nil)
        try expect("Offline reopening restores all queued task details", projected.editableFields == draft.editableFields)
        try expect("Original input and server timestamp survive offline edits", projected.source == base.source && projected.updatedAt == base.updatedAt)
        draft.projectId = nil
        draft.dueDate = nil
        draft.notBefore = nil
        let clear = draft.edits(since: projected)
        try expect("Clearing a project and dates sends explicit nulls", clear == ["projectId": .null, "dueDate": .null, "notBefore": .null])
        try expect("Cleared values stay cleared when reopening offline", TaskEditReconciliation.applying(clear, to: projected).editableFields == draft.editableFields)

        let patch: [String: JSONValue] = ["title": .string("Edited title"), "notes": .string(base.notes), "projectId": .null, "expectedUpdatedAt": .string(base.updatedAt)]
        try expect("Editor sends only changed fields", TaskEditReconciliation.changedFields(patch, from: base) == ["title": .string("Edited title")])
        var latest = base; latest.notes = "Notes from another device"; latest.updatedAt = "2026-10-15T09:01:00Z"
        let operation = edit(["title": .string("Edited title")], base: base)
        if case .retry(let retry) = TaskEditReconciliation.resolve(operation, latest: latest) {
            try expect("Nonoverlapping edit is safely rebased", TaskEditReconciliation.patch(retry) == ["title": .string("Edited title")])
            try expect("Retry preserves request ID and creation date", retry.id == operation.id && retry.createdAt == operation.createdAt)
            guard case .object(let body) = retry.body["task"] else { throw Failure(message: "Missing task patch") }
            try expect("Retry checks exact reviewed server version", body["expectedUpdatedAt"] == .string(latest.updatedAt))
            try expect("Rebase preserves remote notes", retry.baseTask?.notes == latest.notes)
        } else { throw Failure(message: "Nonoverlapping edit incorrectly blocked") }
        latest.title = "Conflicting remote title"
        try expect("Same-field conflict remains protected", isReview(TaskEditReconciliation.resolve(operation, latest: latest)))
        latest.title = "Edited title"
        if case .alreadyApplied = TaskEditReconciliation.resolve(operation, latest: latest) { try expect("Already applied edit clears without resending", true) }
        else { throw Failure(message: "Already applied edit not recognized") }
        let legacy = edit(["status": .string("done")], base: nil)
        latest = base; latest.status = "done"; latest.completedAt = "2026-10-15T09:01:00Z"
        if case .alreadyApplied = TaskEditReconciliation.resolve(legacy, latest: latest) { try expect("Legacy duplicate completion can safely drain", true) }
        else { throw Failure(message: "Legacy completion not recognized") }
        latest = base; latest.notes = "Changed remotely"
        try expect("Unknown legacy baseline requires explicit review", isReview(TaskEditReconciliation.resolve(legacy, latest: latest)))
        latest.deletedAt = "2026-10-15T09:01:00Z"
        try expect("A deleted task cannot be silently changed", isReview(TaskEditReconciliation.resolve(operation, latest: latest)))
        latest = base; latest.status = "archived"
        try expect("An archived task cannot be silently changed", isReview(TaskEditReconciliation.resolve(operation, latest: latest)))
        latest = base; latest.status = "done"
        try expect("Remote completion protects an unrelated stale edit", isReview(TaskEditReconciliation.resolve(operation, latest: latest)))
        latest = base; latest.id = "different"
        try expect("A different task is never rebased", isReview(TaskEditReconciliation.resolve(operation, latest: latest)))
        let oldData = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(PendingMutation.self, from: oldData)
        try expect("Old outbox without a baseline decodes", decoded.baseTask == nil && decoded.id == legacy.id && decoded.needsTaskReview == nil)
        let newDecoded = try JSONDecoder().decode(PendingMutation.self, from: JSONEncoder().encode(operation))
        try expect("New outbox persists its baseline", newDecoded.baseTask == base)
        latest = base; latest.projectId = "remote-project"; latest.updatedAt = "2026-10-15T09:02:00Z"
        let assign = edit(["projectId": .string("saved-project")], base: base)
        try expect("Competing project assignment requires review", isReview(TaskEditReconciliation.resolve(assign, latest: latest)))
        let notes = edit(["notes": .string("New notes")], base: base)
        if case .retry(let retry) = TaskEditReconciliation.resolve(notes, latest: latest) { try expect("Unrelated project assignment is preserved", retry.baseTask?.projectId == "remote-project") }
        else { throw Failure(message: "Unrelated project assignment blocked notes") }
        var confirmed = base; confirmed.notes = "First local edit"; confirmed.title = "Unrelated remote title"; confirmed.updatedAt = "2026-10-15T09:03:00Z"
        let first = edit(["notes": .string("First local edit")], base: base)
        let second = edit(["notes": .string("Second local edit")], base: base)
        let advanced = TaskEditReconciliation.advance(second, after: first, confirmed: confirmed)
        try expect("Own acknowledged edit advances later local baseline", advanced.baseTask?.notes == "First local edit")
        try expect("Advancing local baseline does not adopt unrelated remote fields", advanced.baseTask?.title == base.title)
        if case .object(let patch) = advanced.body["task"] {
            try expect("The next safe edit sends the acknowledged version on its first attempt", patch["expectedUpdatedAt"] == .string(confirmed.updatedAt))
        } else { throw Failure(message: "Missing queued task patch") }
        if case .retry = TaskEditReconciliation.resolve(advanced, latest: confirmed) { try expect("Rapid successive local changes do not falsely conflict", true) }
        else { throw Failure(message: "Own sequential edit blocked") }
        let competingTitle = edit(["title": .string("My new title")], base: base)
        let protectedTitle = TaskEditReconciliation.advance(competingTitle, after: first, confirmed: confirmed)
        try expect("Unrelated same-field remote change stays protected after acknowledgment", isReview(TaskEditReconciliation.resolve(protectedTitle, latest: confirmed)))
        let unchangedLegacy = TaskEditReconciliation.advance(legacy, after: first, confirmed: confirmed)
        try expect("Advancement never invents a legacy baseline", unchangedLegacy.baseTask == nil && unchangedLegacy.body == legacy.body)
        latest = base
        latest.estimateMinutes = 10
        let split = edit(["splitPreference": .string("allow")], base: base)
        try expect("A remote duration change protects a dependent splitting edit", isReview(TaskEditReconciliation.resolve(split, latest: latest)))
        latest = base
        latest.loggedMinutes = 10
        latest.remainingMinutes = 20
        let total = edit(["estimateMinutes": .number(60)], base: base)
        try expect("Re-estimating cannot erase a newer work log", isReview(TaskEditReconciliation.resolve(total, latest: latest)))
        let logged = edit(["loggedMinutes": .number(10)], base: base)
        if case .alreadyApplied = TaskEditReconciliation.resolve(logged, latest: latest) {
            try expect("Retrying an acknowledged work log leaves its duration unchanged", true)
        } else { throw Failure(message: "Recognize an acknowledged work log") }
        latest = base
        latest.estimateMinutes = 60
        latest.remainingMinutes = 60
        try expect("Logging against a different total requires review", isReview(TaskEditReconciliation.resolve(logged, latest: latest)))
        try verifyQueuedDurations()
        try verifyPendingWorkLogs()

        var parked = operation
        parked.needsTaskReview = true
        let capture = PendingMutation(endpoint: "api/native/inbox", body: ["source": .string("Capture")], title: "Capture")
        let queued = try JSONDecoder().decode([PendingMutation].self, from: JSONEncoder().encode([parked, second, capture]))
        try expect("Parked edit survives outbox reload and holds only its own task", queued.taskIDsNeedingReview == [base.id])
        try expect("Unrelated captures remain sendable past a saved conflict", queued.nextSendableMutation?.id == capture.id)
        try expect("Later edits to the conflicted task wait in order", Array(queued.prefix(2)).nextSendableMutation == nil)

        var rejected = PendingMutation(endpoint: "api/native/inbox", body: ["source": .string("First")], title: "First")
        rejected.captureRejection = "Please correct this request."
        let reloaded = try JSONDecoder().decode([PendingMutation].self, from: JSONEncoder().encode([rejected, capture]))
        try expect("The rejected request survives a restart", reloaded.first?.captureRejection == rejected.captureRejection)
        try expect("New captures can sync past rejected requests", reloaded.nextSendableMutation?.id == capture.id)
        try expect("Rejected requests wait for explicit edits", [rejected].nextSendableMutation == nil)

        var otherTask = second
        otherTask.body["id"] = .string("other-task")
        try expect("Independent task edits also remain sendable", [queued[0], queued[1], otherTask].nextSendableMutation?.id == otherTask.id)
        print("\(checks) task reconciliation checks passed")
    }
}
