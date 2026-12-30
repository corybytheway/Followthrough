<!-- Created by Cory McCabe -->

# Email forwarding

Everyone forwards to **tasks@followthrough.link**. The verified sending address identifies the workspace. One workspace can approve several senders, but each sender can belong to only one workspace. A paused membership keeps its senders reserved.

## Setup

1. On an enrolled account, open [Email forwarding](https://followthrough.link/settings/forwarding) or go to Settings → Capture on the web. Use the account that has Pro or an active 30-day trial. Eligible users start the trial by capturing their first task.
2. Choose a verified Apple or Google sign-in email, or enter the address you send from. If you use Hide My Email, verify the mailbox you actually use. Enter the six-digit code within ten minutes.
3. Use **Forward** from the approved sender. Put tasks@followthrough.link in To or Cc. Automatic redirects that retain the original author and blind copies can be rejected. Followthrough sends a confirmation to the approved sender when it creates tasks.
4. Check the task and confirmation. To move a sender to another account, first remove it from the original account, then verify it on the destination account. Removal remains available on Free.

On iPhone and Mac, open Settings → Email forwarding in a build containing the new screen. Existing beta builds can use the web page and sync the resulting tasks. The original account uses the same verification flow as everyone else.

## Operation

- The [server](../lib/email-forwarding.ts) checks the authenticated workspace and the membership service. Active trial, paid plans including Lifetime, and grace qualify. Public activation and TestFlight enrollment remain separate. A missing enrollment doesn’t grant forwarding.
- The hosted planner can use verified identity records. The ChatGPT-only checkout requires codes for every sender. The initial limit is five approved senders per account. Codes have a 60-second cooldown, five guesses and daily limits of five requests per destination and ten per account. Only keyed digests are stored. Requests older than a day are cleaned up on the next code request. Account deletion removes the workspace’s challenges.
- [Resend receives mail for the domain](https://resend.com/docs/dashboard/receiving/introduction). The original encrypted service connection supplies the API key and signing secret. The operator-only configure-provider action rotates credentials without changing approved senders. Removing the service connection would interrupt all forwarding. Previously issued private addresses remain valid for their original accounts. No new private addresses are created.
- The [webhook](../app/api/email/capture/route.ts) checks the signed event and matches the sender to one owner. It checks access before fetching the body. Delivery requires a matching From, passing DMARC, and a visible To or Cc for the shared address. Older messages are rejected after a sender is reassigned. Ambiguous sender ownership stops delivery until the duplicate is removed. Free keeps setup and ignores new messages without replay. Billing lookup failures are retryable.
- Planner 246 uses the existing relay 44. The [native relay patch](patches/email-forwarding-relay.patch) allows authenticated GET and POST. The shared sender migration adds a unique primary key on the normalized sender. Hosted Sites uses migration 0017 and the separate GitHub migration history uses 0014. Legacy approvals remain in place until removed.

## Verification

Automated tests cover concurrent claims, reassignment, stale deliveries, spoofing, hidden recipients, expired codes, removal, trial expiry, grace, reactivation, unenrolled accounts, webhook authentication and legacy aliases. Simulator tests use a synthetic account. The built server and local database were checked for web and native agreement.

Before public release, verify a real email and confirmation with an enrolled non-owner account. Confirm that the same task syncs to iPhone and Mac. Confirm that Free pauses forwarding and Pro reactivates the sender. Use a harmless test message.
