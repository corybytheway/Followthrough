<!-- Created by Cory McCabe -->

# Followthrough membership and trial

Public trials, enforcement and production checkout are off. Planner version 246 supports membership testing for accounts with a verified Apple sandbox installation. An enrolled account uses its test plan across iPhone, Mac, the web planner and background services. Its tasks, calendars and forwarding rules remain real. Supabase keeps [test trial dates and usage](../supabase/migrations/20261230062147_testflight_memberships.sql) separate from [production purchases](app-store-purchases.md), trials, quotas and Lifetime inventory.

**Free includes seven AI captures per week** after the 30-day Pro trial. Each successful AI prompt counts once, even when it creates several tasks. The allowance resets Monday at midnight in the saved workspace time zone. After seven prompts, basic capture still saves the user's text. Do This For Me allows one distinct task per day. Retrying the same task is free.

**Pro includes unlimited AI task captures** during the trial, monthly, annual and Lifetime access, and billing grace. There is no daily or weekly cutoff. Pro also includes unlimited [Do This For Me handoffs](../lib/membership-policy.ts). The receiving assistant may apply its own limits.

The [usage counter](../lib/ai-usage.ts) records one Pro request per prompt sent for interpretation, regardless of how many tasks it produces. It stores the count by owner and UTC day in `ai_usage.pro_capture_requests`. Provider failures count as attempts. A counter failure never blocks Pro capture. The existing `requests` column retains the separate 100-request daily budget for beta access, Free requests, email processing and background suggestions. A Pro capture leaves that budget and the weekly Free allowance untouched.

Supabase returns the weekly limit and usage together. The app and web planner show that allowance on Free. Keep the trial details short.

**Billing copy.** Followthrough grants the 30 days directly when the first capture succeeds. There is no App Store subscription attached to that grant. Display its end date without claiming a cancellation or a billing outcome. If an App Store introductory offer is added, use Apple's [verified renewal information](https://developer.apple.com/documentation/storekit/product/subscriptioninfo/status-swift.struct/renewalinfo) and [willAutoRenew](https://developer.apple.com/documentation/storekit/product/subscriptioninfo/renewalinfo/willautorenew) to describe renewal status. An access end date alone cannot establish that auto-renewal is off.

## How access works

The existing server authenticates each request and identifies the workspace owner. Apple, Google and ChatGPT sign-ins linked to that owner share a membership. The last sign-in deletion removes membership, purchase and usage records. Deleting one linked sign-in leaves the membership intact.

| Server status | Access | Transition |
| --- | --- | --- |
| eligible | Ready to start | First successful new task capture after rollout starts the trial |
| trial | Pro | Exactly 720 hours after that capture, access returns to Free unless a purchase covers it |
| free | Free | Seven AI captures per week and one distinct Do This For Me handoff per day |
| paid | Pro | Monthly or annual coverage through expiry, or lifetime until revoked |
| grace | Pro | Ends at the recorded grace deadline unless renewed |

Expiry uses the database clock. Free usage windows follow the saved workspace time zone. Trial and paid activity never spend the Free allowance. Existing tasks, projects, calendars, forwarding settings, handoffs and widgets stay intact. A prior purchase prevents a new trial after lapse. A purchase during the trial leaves the original trial end fixed.

## What customers see

- On iPhone and Mac, open Settings → Membership. The screen shows the end date in local time, days remaining and a countdown on the last day. Today has a dismissible reminder in the last three days and a separate notice after the server confirms Free. Dismissing one leaves the other available.
- Web settings show the plan, trial date and Free counters. The hosted site puts Membership in the Account tab. When billing status is unavailable, the app asks to check again and keeps the workspace intact.
- The email webhook verifies the signature and sender first. On Free it acknowledges delivery without retrieving message contents, creating tasks, sending confirmations or queuing messages for replay. The incoming address and allowed senders remain saved. Users should turn off automatic forwarding in their email provider until they have Pro again. A failed membership lookup returns a retryable error. [Forwarding to tasks@followthrough.link](email-forwarding.md) is available to enrolled accounts during an active trial, paid membership or grace period.
- The Lock Screen widget changes to Open Today and hides task and project names. Control Center opens standard in-app capture on iOS 18.2 or later. Earlier supported iOS versions show instructions to open the app. The Home Screen widget, Mac menu bar and Watch keep their regular views. Device-level widget updates depend on WidgetKit scheduling.
- Free users keep existing tasks, projects and calendars. Smart suggestions pause without resetting feedback. Basic capture remains available when weekly AI usage runs out. Calendar sync continues on Free and skips automatic AI checklist generation.

## Server contract

- [The workspace store](../lib/store.ts) writes a server timestamp in the same D1 update as the first task. A manual task, a single capture or a batch that adds tasks qualifies. Existing tasks, failed writes, retries, edits and email updates that add no tasks do not qualify. The worker submits the stored timestamp to Supabase only after the save succeeds. Subsequent workspace syncs retry the same value. No historical capture scan is needed.
- [The membership client](../lib/membership.ts) exposes only access, dates, plan, feature flags and Free usage through existing web and native workspace snapshots. An absent membership field means rollout is off. A null membership means access could not be resolved. Keep the workspace usable and retry sync. Never display a downgrade or accept a purchase solely on that basis. Clients must refresh on foreground and at expiry even if the workspace revision has not changed.
- [The migration](../supabase/migrations/20261229215538_followthrough_memberships.sql) limits the two RPCs to the server. The server must supply the authenticated owner, saved time zone and persisted first-capture timestamp. The app never supplies an access decision. Keep the Supabase server key out of clients.
- The weekly counter uses local calendar weeks, including weeks that cross a month or daylight-saving change. The metering RPC checks access and updates usage under the same per-owner lock. Its retry key is a 64-character lowercase hexadecimal digest of a stable capture group or handoff task identifier. A retry within the same window reuses the allowance. The [access checks](../lib/membership-policy.ts) run before retrieving a forwarded email or generating AI drafts. A validated group of AI drafts counts once, even when it contains several tasks. A provider failure falls back to basic capture without spending an AI use. Usage is recorded before the workspace save, so a subsequent storage failure can still count a generated draft. A handoff counts once its brief is ready, even if the receiving app is never opened.
- The [Apple verifier](../supabase/functions/app-store/apple.ts) associates a signed transaction with one owner using the account UUID. The database projects verified production purchases, renewals, grace and revocations into membership. Sandbox has its own inventory and never grants production access. The trial clock remains independent of billing.

## Release and verification

**Public rollout remains disabled.** Planner v246 uses `Sandbox`, `FT_MEMBERSHIP_ENABLED=false` and `FT_TESTFLIGHT_MEMBERSHIPS=true`. TestFlight 55 uses that configuration. Do not switch it to Dual before distributing updated clients. Dual requires a server-verified installation for each native session.

The hosted planner has its own migration history. Its migration `0015_testflight_memberships` combines the local [Pro counter](../drizzle/0011_pro_ai_captures.sql) and [beta enrollment](../drizzle/0012_testflight_memberships.sql) changes. Existing counters are preserved and Pro requests start at zero. The production membership, [weekly allowance](../supabase/migrations/20261229235602_weekly_ai_captures.sql), Apple billing and test membership migrations are applied. Do not replay these against the hosted project.

### Staged changes

The hosted planner and relay have separate source histories. Apply these patches to verified copies of the indicated versions. Reconcile any newer upstream changes before deploying.

| Patch | Base | Scope |
| --- | --- | --- |
| [Website policies](patches/website-policies-v246.patch) | Planner 246, `6402565025cf38560dccd578de341795931abbfe` | Terms and Privacy pages, support links and the entry to native review sign-in. Apply together with the planner patch. |
| [Hosted planner](patches/release-planner-v246.patch) | Same planner 246 | Account deletion, native review sign-in, Lifetime recovery, verified store on sessions, D1 migration and tests. |
| [Actions relay](patches/release-relay-v44.patch) | Relay 44, `4246a28884ceb422da56a23d37a0685329709eaa` | Allow authenticated JSON POST to the deletion endpoint and pass the validated store header. |

1. Check each patch with `git apply --check` on its own repository. The website and planner patches touch distinct files. Use the hosted planner for deployment. It includes the existing account provider, Sign in with Apple revocation and Supabase account deletion paths. The GitHub planner uses the earlier beta identity model.
2. Keep the existing production and test membership migrations. Apply the Supabase migrations for deleted Lifetime receipts and isolated native review identities before the new verifier. Configure the two review digests as planner secrets. The new D1 fields are nullable `verified_store` and `store_expires` on D1 native sessions. Apply the hosted planner’s `0018_release_controls` once before deploying its worker. GitHub uses [0015_release_controls](../drizzle/0015_release_controls.sql) for its separate D1 history. Never run both on the same database.
3. Deploy the [Apple verifier](../supabase/functions/app-store/handler.ts), actions relay and planner with the current beta flags unchanged. Preserve the two notification URLs. Keep the signed verification endpoints private to the planner. Never copy a server key into native apps.
4. Distribute updated TestFlight builds to both platforms. Confirm the relay forwards `X-Followthrough-Store` and the planner rejects unverified or mismatched environments. Older clients omit that header. Keep Sandbox mode until those clients have been replaced.
5. Validate Dual on an isolated deployment first. Use disposable accounts and no-charge Apple tests. Confirm two sessions on the same account can use opposite stores without sharing trial start dates, usage, receipts or Lifetime inventory. Swap which device runs the beta. Confirm the first save in a sandbox can never start a production trial.
6. Complete the [App Store checklist](app-store-submission-draft.md#build-selection-and-release-order) and [purchase checks](app-store-purchases.md#sandbox-walkthrough) before enabling production. Public launch requires separate authorization.

| Intended behavior | FT_APP_STORE_ENVIRONMENT | FT_MEMBERSHIP_ENABLED | FT_TESTFLIGHT_MEMBERSHIPS |
| --- | --- | --- | --- |
| Current beta, builds 55 and 56 | Sandbox | false | true |
| New clients in a closed beta, production checkout blocked | Dual | false | true |
| Public sales with continued TestFlight testing, after approval | Dual | true | true |
| Public sales only | Production | true | false |
| Suspend both | empty | false | false |

In Dual mode, native membership follows the store verified for that session. The website and forwarded emails lack a signed device context. Before launch they follow a verified tester’s sandbox plan. Once public memberships are enabled, those services use production access. TestFlight purchases never grant production email forwarding. Session proof expires no later than the session itself. A rejected proof triggers one server-requested refresh on updated clients.

The planner saves separate markers under `firstSandboxCaptureAt` and `firstTrialCaptureAt`. Turning access off never restarts a trial. If a rollout must be stopped, preserve billing records, notifications and app data. Reverting to the prelaunch settings would also remove public access for paying users, so account for them before changing live flags.

### Verification

Run `node --import tsx --test tests/*.test.ts` and `npx tsc --noEmit` in both planners, and `node --test tests/*.test.mjs` in the relay. Use a disposable migrated database for the [membership](../tests/supabase/membership.sql), [billing](../tests/supabase/app-store.sql) and [TestFlight](../tests/supabase/testflight.sql) SQL suites. Run the [local fixture](../native/Scripts/serve-privacy-fixture.py) on loopback for `FollowthroughUITests/testAccountPrivacy`. It simulates a failed deletion followed by success. Never point that test at a real account.

[Apple’s account deletion guidance](https://developer.apple.com/help/app-review/guideline-reference/5-1-1-account-deletion) informs the Settings flow. Verify deletion with a separate new test account, including Apple authorization revocation, linked sign-ins, local drafts, calendar cleanup and invalidation on other devices. The original service workspace is protected because it supplies shared configuration. Move any customer data or shared credentials off that identity before treating it as a deletable personal account.
