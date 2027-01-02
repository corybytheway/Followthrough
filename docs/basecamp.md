<!-- Created by Cory McCabe -->
# Send to Basecamp

Connect once under **Settings → Basecamp**. If you see **Set up Basecamp**, use the same Followthrough account in your browser. Return to the app after approving access.

Open a saved, active task and choose **Send to Basecamp**. Check the task, due date, account, project, Card Table, notes and subtasks on one screen. Single destinations appear as text. If there are several options, select the account and board. The original workspace uses **iOS App → Triage**. A missing Triage column blocks creation.

**Include original input** starts off. Turn it on to see the extra text your team will receive. Choose **Create** to send a new card with the displayed details. Checked subtasks stay checked. The sheet closes and **Open in Basecamp** takes you to the linked card. Later changes to your notes, title and deadline stay in Followthrough.

## Completion

While the task and card are open, check or uncheck a linked step in either app. The next background check copies the change to the other app. Your team sees the change in Basecamp. Each step syncs independently, so you and a teammate can update different steps between checks.

Followthrough remembers the two IDs and the last shared checkmark for each step it sends. Renaming or reordering steps keeps the link intact. Older links without paired IDs and subtasks already on the card are skipped. A link with paired IDs but no previous checkmark starts with the current Basecamp value.

When anyone moves a linked [card into a done column](https://github.com/basecamp/bc-api/blob/master/sections/my_assignments.md#act-on-assignments), Basecamp reports the card as completed. The private server timer checks this flag and uses Followthrough's normal completion action. Checking off all subtasks, archiving a card or losing access does not qualify. Unfinished prerequisites delay completion.

The timer runs once a minute and checks up to 12 due links per pass, oldest due first. Larger queues, provider errors and rate limits can delay checks. A card moved back out of Done between checks can go unnoticed.

Completing a task in Followthrough never moves its Basecamp card. If you edited a checkmark just before finishing, Followthrough sends that change to the open card before it stops checking. When Basecamp reports Done with a partial checklist, a temporary error fetching the rest delays completion until the next successful check. Reopening either side leaves the other side alone.

If a reply gets lost, Followthrough checks whether the change reached Basecamp before it applies your latest edit. If Basecamp rejects an update, only that subtask’s outgoing change pauses. Other steps and card completion can still sync. After restoring access, reconnect Basecamp or use **Check board access** for the affected board.

## Recovery

- If access expires, choose **Settings → Basecamp → Reconnect Basecamp** and sign in with the same account. Your links stay in place and paused checks resume. **Disconnect Basecamp** removes the connection and all links from Followthrough. Cards stay in Basecamp.
- If a Card Table moves to another project, choose **Try again** and review the new destination before creating the card. Changing the project or board turns off **Include original input**.
- If creation times out, look in Basecamp first. A failed retry can still mean the first request succeeded. Only clear a pending send if there is no card.
- **Retry subtasks** continues the approved checklist. Later edits stay private. Followthrough uses the Basecamp subtask ID or [the original request key](https://github.com/basecamp/bc-api#retrying-creates-safely) to recover a checkmark. If it cannot verify the last request, finish any missing subtasks in Basecamp. Completion sync still works.
- Followthrough encrypts the approved checklist with the existing credential key. It clears the copy and progress when sending succeeds or you disconnect. The next background pass also clears them for completed, archived or deleted tasks, even when access to the card is paused.

## Activation

1. [Register Followthrough with 37signals](https://launchpad.37signals.com/integrations) for Basecamp. Use `https://followthrough.link/api/basecamp/callback` as the exact OAuth redirect URI. For a separate environment use its canonical `CALENDAR_APP_ORIGIN` followed by `/api/basecamp/callback`.
2. Apply migrations [0016](../drizzle/0016_basecamp.sql), [0017](../drizzle/0017_basecamp_step_recovery.sql) and [0018](../drizzle/0018_basecamp_step_map.sql) in order before publishing the backend and web client. Retain the existing `CALENDAR_ENCRYPTION_KEY`. Confirm the [private scheduler](../scripts/calendar-scheduler.gs) calls `POST /api/calendars/background` every minute. The Basecamp check runs even without a connected calendar. No webhook setup is needed.
3. Sign in to [Basecamp settings](https://followthrough.link/settings/basecamp) as the original Followthrough workspace owner. Enter the two registration values directly in the private form and approve access on 37signals. This registration is encrypted for this workspace alone. Disconnecting removes it. A site-wide deployment can instead provide `BASECAMP_CLIENT_ID` and `BASECAMP_CLIENT_SECRET` as runtime secrets. Keep credentials out of source, chat and native builds. **Check board access** reads account and Card Table details and resumes paused checks for the verified board.
4. Release the iPhone and Mac builds after the backend is available. They use the existing authenticated native handoff route. Update any earlier preview builds so they send the selected project ID along with the board ID.
5. Verify with a private test Card Table. Send a new task with a date and two steps. Confirm the sheet closes, **Open in Basecamp** persists when you reopen the task and the optional input is absent by default. Move the new card to Done and wait for a background pass before refreshing Followthrough. Confirm only the linked task completes.

The integration supports [Card Table cards](https://github.com/basecamp/bc-api/blob/master/sections/card_table_cards.md) and their [subtasks](https://github.com/basecamp/bc-api/blob/master/sections/subtasks.md). Basecamp To-dos are a separate tool. Local tests use simulated provider responses and do not require live credentials.
