# Task estimates and progress across sessions

Created by Cory McCabe

## Decision

**Changing an unstarted task from 2 hours to 1 hour leaves 1 hour to schedule.** One save updates the task and its calendar plan together. Correcting an estimate never counts as doing work.

The editor has one duration field, **Estimated total**. Before anyone logs work, **Time remaining** would repeat the estimate. After work starts, the editor shows a summary such as **30m logged · 30m left**. The task list and scheduler use the time left.

To record progress, choose **Log work**. Enter the minutes worked or use the suggested session length. Leave **Minutes left** empty for automatic calculation, or enter a new forecast. Review the summary and save. Checking off a step records what got done. Only completing the task tells Followthrough the outcome is finished.

## What an edit means

An estimate alone could drive the calendar if it always meant “time needed from now.” That would lose the distinction between a smaller task and a partly finished one. Keep the total and the work logged. Calculate **time left = estimated total − minutes logged**.

| Starting point           | User action                            | Expected result                                                                                  |
| ------------------------ | -------------------------------------- | ------------------------------------------------------------------------------------------------ |
| 2h total, no work logged | Change total to 1h                     | 1h left. Release the extra hour.                                                                 |
| 2h total, 30m logged     | Change total to 1h                     | Keep the 30m logged. Schedule 30m.                                                               |
| 2h total, 30m logged     | Set time left to 1h while logging work | Set the total to 1h 30m. Schedule 1h.                                                            |
| 2h total, 30m logged     | Raise total to 3h                      | Schedule 2h 30m.                                                                                 |
| 2h total, 1h 45m logged  | Change total to 1h                     | Ask whether the task is done or how much longer it needs. Keep the existing plan until answered. |

If an edit or log would leave zero or negative time, offer **Complete task** or **How much longer?** The second option adds the time still needed to the logged work to get the revised total. A task can also be completed early.

## Why a session count cannot drive the calendar

The two sessions in this example are **105 minutes and 15 minutes**. A count of “1 of 2 done” could leave either 15 or 105 minutes to schedule. A count works for fixed, equal chunks that are always finished in full. Followthrough can resize, move or replace a session whenever availability changes.

| What happens on the 2h task                   | What Followthrough should do                               |
| --------------------------------------------- | ---------------------------------------------------------- |
| Finish the 105m session                       | Choose **Use 1h 45m session** and save. Reserve 15m.       |
| Work 40m of that session                      | Let the person change the log to 40m. Reserve 80m.         |
| Skip a session or let it expire               | Keep all 120m available to reschedule.                     |
| A meeting changes the plan to 45m + 45m + 30m | Update the calendar numbering. Keep the same 120m of work. |

Keep calendar numbers such as **(1/2)** for orientation. For meaningful chunks like drafting and reviewing, use named checklist steps. Their completion survives a replan and says what was accomplished without guessing how long the next step will take.

## Original issue

The [web editor](../components/followthrough-app.tsx) and [native editor](../native/App/TaskEditor.swift) send only changed fields. Previously, [task validation](../lib/validation.ts) copied the estimate into remaining time only at creation. The [store](../lib/store.ts) then saved a new [plan](../lib/scheduler.ts) based on the old remaining minutes.

I reproduced this in a local Chicago test workspace. Planning began at 11:45 a.m. with a two-hour session limit, no breaks, a busy period from 1:30 to 7 p.m. and a 7:30 p.m. workday end.

- An estimate-only edit saved **60 estimated, 120 remaining**. Automatic splitting switched off at 60 minutes, so the planner moved a single two-hour block to the next day. Explicitly allowing splits kept both original blocks.
- After logging 30 minutes, the same edit saved **60 estimated, 90 remaining**. Sending both fields as 60 on an unstarted task fixed the reservation but triggered the [suggestion engine’s progress timestamp](../lib/suggestion-engine.ts).
- Changing availability turned two blocks into three and reused the first block ID for a different duration. [Calendar numbering](../lib/calendar-event-title.ts) reflects the current plan. The [task model](../lib/model.ts) has no record of completed blocks.

## Saving and compatibility

1. **Calculate durations on the server.** The editors save cumulative `loggedMinutes`. The existing [`log_progress` action](../lib/actions.ts) adds a duration to that same count. The server derives `remainingMinutes` and preserves split preferences. [Add time](../lib/task-duration.ts) still increases the total and remaining time equally.
2. **Leave older tasks in place.** There is no migration. When the two saved durations agree, an estimate edit moves both together. When a difference cannot be explained by confirmed logs, the [editor](../components/task-time-fields.tsx) asks how much is left on an estimate change. An explicit answer can keep the old number. Followthrough never turns a historical difference into a work log.
3. **Keep progress intentional.** A retry uses the original request ID. Changes to logged work, estimated total, time left or splitting are checked together for conflicts. Only new work logs and newly completed checklist steps reset inactivity. Finishing with no time left requires a new forecast before reopening.

## Verification scope

The [progress tests](../tests/task-progress.test.ts) cover the examples above. [Workspace checks](../tests/workspace-sync.test.ts) exercise retries and conflicting edits. Swift checks cover [editor calculations](../native/Scripts/verify-task-duration.swift) and [offline reconciliation](../native/Scripts/verify-task-reconciliation.swift).

Local verification used synthetic data, a headless browser and unsigned Mac and iOS Simulator builds. Release the server change before distributing updated native clients so their work logs can be saved.
