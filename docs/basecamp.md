<!-- Created by Cory McCabe -->
# Send to Basecamp

Open a saved, active task on iPhone, Mac or the web and choose **Send to Basecamp**. Connect once using the same Followthrough account in the browser and app. After granting access, return to Followthrough and choose **Refresh connection** if needed.

- **New card** sends the title, notes, due date and suggested steps as checkable Basecamp subtasks. Checked steps stay checked. In the original workspace, Followthrough finds the enabled **iOS App** Card Table and sends to **Triage**. If Triage is missing it stops before creating a card. If several tables match, select the correct account and project before reviewing.
- **Existing card** accepts the full link from an open card's menu. It fills blank notes and a missing due date, and adds steps with new titles. It preserves the team's title, nonempty notes, deadline, existing steps, assignees and column. A card with no missing details can still be linked for completion.
- **Review card** shows the destination and exactly what will be added. Original input is opt-in and can only go into an empty card description. Review it for personal information before sharing. Subsequent edits in Followthrough require a new review to add missing details.

## Completion

When anyone moves a linked [card into a done column](https://github.com/basecamp/bc-api/blob/master/sections/my_assignments.md#act-on-assignments), Basecamp reports the card as completed. The private server timer checks this flag and uses Followthrough's normal completion action. Checking off all subtasks, archiving a card or losing access does not qualify. Unfinished prerequisites delay completion. **Check completion** requests an immediate check.

The timer runs once a minute and checks up to 12 due links per pass, oldest due first. Larger queues, provider errors and rate limits can delay checks. A card moved back out of Done between checks can go unnoticed. After completion, the link stops checking. Reopening either side leaves the other side alone. Completing a task in Followthrough never moves a Basecamp card.

**Unlink card** stops checks for one task. **Disconnect Basecamp** removes the user's local links and encrypted authorization. Both leave Basecamp cards intact. If creation times out, check the destination before clearing the link. If the card exists, use its URL to fill in missing details. An interrupted subtask send can be resumed from **Review missing details**.

## Activation

1. [Register Followthrough with 37signals](https://launchpad.37signals.com/integrations) for Basecamp. Use `https://followthrough.link/api/basecamp/callback` as the exact OAuth redirect URI. For a separate environment use its canonical `CALENDAR_APP_ORIGIN` followed by `/api/basecamp/callback`.
2. Publish the backend and web client with the packaged Basecamp migrations. Retain the existing `CALENDAR_ENCRYPTION_KEY`. Confirm the [private scheduler](../scripts/calendar-scheduler.gs) calls `POST /api/calendars/background` every minute. The Basecamp check runs even without a connected calendar. No webhook setup is needed.
3. Sign in to [Basecamp settings](https://followthrough.link/settings/basecamp) as the original Followthrough workspace owner. Enter the two registration values directly in the private form and approve access on 37signals. This registration is encrypted for this workspace alone. Disconnecting removes it. A site-wide deployment can instead provide `BASECAMP_CLIENT_ID` and `BASECAMP_CLIENT_SECRET` as runtime secrets. Keep credentials out of source, chat and native builds. **Check board access** only reads account and Card Table details.
4. Release the iPhone and Mac builds after the backend is available. They use the existing authenticated native handoff route.
5. Verify with a private test Card Table. Send a new task with a date and two steps. Link a second task to an existing card with team notes and a matching step. Confirm the notes survive and the step appears once. Move the new card to Done and wait for a background pass before refreshing Followthrough. Confirm only the linked task completes.

The integration supports [Card Table cards](https://github.com/basecamp/bc-api/blob/master/sections/card_table_cards.md) and their [subtasks](https://github.com/basecamp/bc-api/blob/master/sections/subtasks.md). Basecamp To-dos are a separate tool. Local tests use simulated provider responses and do not require live credentials.
