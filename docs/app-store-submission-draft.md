<!-- Created by Cory McCabe -->

# Followthrough 1.0 · App Store submission draft

For the [iOS version](https://appstoreconnect.apple.com/apps/6823012880/distribution/ios/version/inflight) and [Mac version](https://appstoreconnect.apple.com/apps/6823012880/distribution/macos/version/inflight). English (U.S.) copy. No forms have been submitted.

**Hold public release.** Choose manual release on both platforms before sending either version for review. The current records use automatic release. Keep production memberships off. The key open items are testing reviewer access on both devices, real-device purchase testing and final build selection. See the [AI disclosure decision](#ai-disclosure-and-permission) for the review risk.

## Store listing

| Field | Draft for both platforms |
| --- | --- |
| Name | Followthrough: Automatic Tasks |
| Subtitle | The app you don't have to open |
| Category | Productivity, with Lifestyle as the secondary category |
| Support URL | https://followthrough.link/support |
| Privacy Policy URL | https://followthrough.link/privacy |
| Terms of Use | https://followthrough.link/terms |
| App license | Apple standard EULA |
| Copyright | 2026 Ethos Apps, LLC |
| Marketing URL | Leave blank until a public product page is confirmed |
| Download price | Free |
| Availability | All countries or regions where eligible, including future regions if distribution requirements are met |
| Release method | Manually release each version |

Keep the existing name and subtitle. Confirm that Ethos Apps, LLC owns the rights and that 2026 is the year it acquired them. Apple adds the copyright symbol. Use the [platform version field rules](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/) when pasting.

### iPhone and iPad description

```text
“Send the estimate Friday, book the studio and find an hour to review the cut.”

Put it all in one thought. Followthrough turns it into separate tasks, estimates the time each one needs and finds room on your calendar. If a meeting runs long, you can see what still fits and what needs to move.

Capture a thought while it’s fresh
• Type several tasks at once or share a screenshot from another app.
• Review suggested steps, priorities and deadlines.
• Check what’s next on Apple Watch or from a widget.

Make a plan you can change
• Choose your work hours and connect your calendars.
• Break longer projects into sessions that fit around meetings.
• See when a deadline is at risk and adjust the plan.

Hand off a task
Do This For Me prepares a brief with the task and the context you choose. Review it before sending it to a supported assistant. Some assistants require a separate account.

Your first saved task starts 30 days of Pro. The trial ends automatically. Free keeps your tasks, projects, calendars and basic planning, with seven AI captures per week and one Do This For Me handoff per day. A single AI capture can create several tasks.

Pro includes unlimited AI captures and handoffs, email forwarding, smart suggestions, Lock Screen task details and quick capture from Control Center. One membership works on iPhone and Mac when you use the same Followthrough account.

Monthly and annual subscriptions renew automatically until canceled in your Apple Account. Lifetime is a one-time purchase when available.

Privacy Policy — https://followthrough.link/privacy
Terms of Use — https://followthrough.link/terms
Apple standard EULA — https://www.apple.com/legal/internet-services/itunes/dev/stdeula/
```

**iOS keywords**

```text
planner,calendar,schedule,time blocking,todo,checklist,organizer,deadlines,widget,watch,focus
```

**iOS promotional text**

```text
Share a screenshot, capture several tasks in one thought and see when they fit around your meetings. Your first saved task starts 30 days of Pro.
```

### Mac description

```text
A client moves a deadline up a day. You still have two meetings and a proposal to finish. Followthrough shows you where the work can fit and which deadlines need attention.

Capture without losing your place
Open quick capture from the menu bar or with a keyboard shortcut. Type a rough list in one go. Followthrough can separate it into tasks and suggest steps, time estimates and deadlines.

Plan around the calendar you already use
Choose your work hours and connect your calendars. Followthrough finds open time, splits longer tasks into sessions and updates your plan when your schedule changes. Review the day, search your tasks or focus on a single project.

Give an assistant the details
Do This For Me prepares a brief for a supported assistant. Review what you’re sharing before you hand it off. Some assistants require a separate account.

Your first saved task starts 30 days of Pro. The trial ends automatically. Free keeps your tasks, projects, calendars and basic planning, with seven AI captures per week and one Do This For Me handoff per day. A single AI capture can create several tasks.

Pro includes unlimited AI captures and handoffs, smart suggestions and email forwarding. Forward a message from a verified address to tasks@followthrough.link to turn it into tasks. Use the same Followthrough account on Mac and iPhone to share your plan and membership.

Monthly and annual subscriptions renew automatically until canceled in your Apple Account. Lifetime is a one-time purchase when available.

Privacy Policy — https://followthrough.link/privacy
Terms of Use — https://followthrough.link/terms
Apple standard EULA — https://www.apple.com/legal/internet-services/itunes/dev/stdeula/
```

**Mac keywords**

```text
planner,calendar,schedule,time blocking,todo,checklist,organizer,deadlines,menu bar,shortcut,focus
```

**Mac promotional text**

```text
Capture a thought from your menu bar. See the next open hour, split a longer task across your week and catch a deadline at risk.
```

## Products and pricing

The app and its paid products have separate availability settings. Use the existing worldwide products. Confirm localized pricing and tax categories before review. Keep first-customer counts out of the listing and paywall.

| Followthrough Pro | U.S. price | App Store Connect |
| --- | --- | --- |
| Monthly | $6.99 monthly | [Subscription, level 1](https://appstoreconnect.apple.com/apps/6823012880/distribution/subscriptions/6853936016) |
| Annual | $59.99 annually | [Subscription, level 1](https://appstoreconnect.apple.com/apps/6823012880/distribution/subscriptions/6853934860) |
| Lifetime | $199 once | [Non-consumable](https://appstoreconnect.apple.com/apps/6823012880/distribution/iaps/6853936675) |

The 30 days come from Followthrough when an account saves its first new task. There is no Apple introductory offer to configure. Only a separate Apple purchase starts billing. The launch Lifetime product has 100 production spots shared by both platforms. Sandbox has its own inventory. Follow the [sellout and review procedure](app-store-purchases.md#the-first-100-lifetime-customers) and keep restores available.

When authorized, add the app version, [group](https://appstoreconnect.apple.com/apps/6823012880/distribution/subscription-groups/22780819), both subscriptions and Lifetime together in the first submission. Use the existing shared products and reference that submission in the other platform’s notes. Check that each product is ready and has an accurate review screenshot. [Apple’s first product submission instructions](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-in-app-purchase/) cover the required grouping.

## App Privacy answers to review

**Does the app or any partner collect data?** Yes. **Is data used for tracking?** Proposed No, pending the final SDK and provider check. The workspace data below is linked to the account. Select App Functionality throughout. Also select Product Personalization for the data that drives tailored schedules and suggestions. Apple’s [data type and purpose definitions](https://developer.apple.com/app-store/app-privacy-details/) cover both the app and third parties.

| Data type | Draft choice and purpose |
| --- | --- |
| Contact Info · Name, Email Address | Yes. Account profile when supplied by a sign-in provider, verified forwarding addresses and email confirmations. |
| Identifiers · User ID | Yes. Account, provider and membership identifiers, sign-in sessions and sync. |
| User Content · Emails or Text Messages | Yes. Forwarded subjects, senders, message content and derived tasks. Include voluntary forwarding. |
| User Content · Other User Content | Yes. Tasks, notes, projects, steps, input text, shared content, time estimates, schedule and calendar context. Add Product Personalization for planning and suggestions. |
| Purchases · Purchase History | Yes. Apple transaction and subscription state, entitlements, restores, refunds and Lifetime accounting. |
| Usage Data · Product Interaction | Yes. Capture and handoff counts, task completion, delays and suggestion feedback. Add Product Personalization for suggestions. Check Analytics if actually used for product analysis. |
| Other Data Types | Review calendar availability, scheduling preferences and time zone. Use where no more specific category applies. |
| Identifiers · Device ID | Check the final clients and logs for retained device-level IDs, including the device availability endpoint. A revocable session ID alone is insufficient evidence. |
| User Content · Photos or Videos, Audio Data | No if images and recordings stay on-device and only extracted text leaves it. Confirm this for the share extension, Watch dictation and all provider fallbacks. |
| Customer Support, Search History, Diagnostics | Check whether in-app requests, search strings or crash or performance data are sent and retained. Declare the applicable types if so. A mail link alone does not establish collection inside the app. |
| Other categories | Proposed No for phone, address book, precise or coarse location, health, fitness, financial info, sensitive categories, browsing, ads, surroundings and body data. Apple handles payment details. Check that no new SDK or provider changes these answers. |

Verify actual retention of calendar data, deleted-account transaction records, provider logs, backups and abuse-monitoring data. Review the final privacy report for the main apps and their extensions. Confirm any analytics, ad tracking, or cross-company linkage before certifying. Communicate any additional retained data in the public policy.

### AI disclosure and permission

**Decision for the first review.** Keep the OpenAI disclosure on the website’s Terms and Privacy pages. Leave the AI prompt and permission switch out of both apps. If App Review raises this issue, revisit a brief choice before the first AI request, including requests triggered by email forwarding or background processing.

**Known risk.** [App Review Guideline 5.1.2(i)](https://developer.apple.com/app-store/review/guidelines/#privacy) requires explicit permission before sharing personal data with third-party AI. Website links alone do not obtain that permission. Describe the actual data flow accurately in the privacy answers and any correspondence with Apple.

## Age rating questionnaire

Use the same answers for the shared record. These are proposed answers for the app’s features and supplied content. Review any new templates, generated content, embedded browsers or integrations against [Apple’s rating definitions](https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions/) before accepting Apple’s computed rating.

| Question group | Proposed answers |
| --- | --- |
| Parental controls and age assurance | No to both. |
| Capabilities | No unrestricted web access, broad user-generated content distribution, social media, direct user messaging or chat, shared location or advertising. Private tasks, external handoffs and forwarding your own emails are the intended flows. |
| Mature themes | None for profanity or crude humor, horror or fear, alcohol, tobacco or drug use or references. |
| Medical or wellness | No medical or treatment information, health guidance or wellness topics. Scheduling and productivity only. |
| Sexuality | None for mature or suggestive themes, sexual content, nudity or graphic depictions. |
| Violence | None for fantasy, cartoon, realistic or prolonged graphic or sadistic violence, guns or other weapons. |
| Chance-based activities | No gambling, simulated gambling, contests or loot boxes. |
| Audience | General audience. Leave Made for Kids off. Accept Apple’s result unless a higher minimum age applies under the final terms. |

## App Review contact and access

Use **Cory McCabe**, **hello@ethosapps.dev** if monitored for review, and a reachable phone number with country code. Confirm the number privately in App Store Connect. Sign-in is required. Supply credentials only in the private App Review fields.

Two native review accounts use fictional sample tasks. Use the primary account for ordinary review and the separate disposable account for deletion. Retrieve the matching credentials from the release Mac’s login keychain under **Followthrough App Review**. Keep them out of source, screenshots and TestFlight notes. Test the native browser callback from a fresh session on each platform before filling the private review fields. The plugin demo is separate.

### Reviewer notes to paste after access is verified

```text
Followthrough plans tasks around available time. Choose Connect your workspace, then App Review sign-in in the browser. Enter the credentials in App Review Information and choose Connect this device. Return to Followthrough.

In Today, enter “Draft the proposal Friday and schedule a 20-minute review tomorrow.” Choose Add to plan. Open Tasks to inspect the results. Calendar access is optional. On Mac you can also use the menu bar to capture a task.

Open Settings → Membership to inspect the plans. The first saved task starts a 30-day trial without an App Store charge. Monthly and Annual use Subscribe. Lifetime uses Purchase and is available to eligible accounts while inventory remains. Restore Purchases is on the same screen. Use the same Followthrough account on iPhone and Mac to check access across devices.

Free keeps existing tasks and projects, seven AI captures per week and one Do This For Me handoff per day. Pro includes unlimited AI captures and handoffs. To test forwarding during Pro or trial, open Settings → Email forwarding, verify a sender you control and forward a sample message to tasks@followthrough.link.

For account deletion, use the separate disposable account supplied for this test. Go to Settings → Your workspace → Delete Account. Cancel leaves the account intact. Typing DELETE enables permanent deletion. Deleting an account does not cancel an Apple subscription.
```

## Build selection and release order

| Platform | Currently attached to 1.0 | Last external test baseline | Select after QA |
| --- | --- | --- | --- |
| iOS | 10 | 55 | New signed build from the final release commit, 56 or the next available number |
| macOS | 15 | 55 | Matching signed build from the same commit, 56 or the next available number |

1. Test native review sign-in and account deletion. For Lifetime after deletion, use the original Apple Account and choose Restore Purchases in a new workspace. Check that the same spot is used and deleted data stays deleted. Verify Sign in with Apple revocation, linked sign-ins, saved connections, and any calendar cleanup failures using disposable accounts. See [Apple’s account deletion guidance](https://developer.apple.com/help/app-review/guideline-reference/5-1-1-account-deletion).
2. Validate the [staged deployment](membership.md#release-and-verification) before selecting either build. Keep the beta in Sandbox until old clients have been replaced. Confirm that App Review can use the sandbox with production checkout disabled. Verify that signed server notifications reach both endpoints.
3. On a physical iPhone and Mac, exercise a new trial, expiry, purchase, cancellation, renewal, pending payment, restore in both directions, revocation and refund. Confirm the Free limits, saved forwarding rules, paused email processing, Lock Screen fallback and Control Center capture after expiry. Test the last Lifetime slot under contention in an isolated environment.
4. Check support, policy and EULA links without a session. Confirm the live copy, contact number, copyright holder, content rights, privacy and age answers, developer agreements, banking, tax and regional trader requirements. Verify export compliance against the signed binaries and SDKs. The local Release apps declare no non-exempt encryption.
5. Check existing assets against the candidate. The current record has seven iPhone screenshots plus a preview, seven Duo, seven iPad, three Watch and eight Mac screenshots. Keep the existing artwork where accurate. Check for stale controls, prices, customer data and sample-workspace checkout.
6. Archive both platforms with the next available build number. Use the same commit for the extensions and Watch companion. Validate, upload and test the processed builds externally. Select the exact tested binaries for review. The local unsigned builds use the project default of 3. TestFlight 55 predates these changes. Neither is the final selection.
7. Change both release controls to manual before submission. Attach the products, confirm the review accounts and hold for authorization. After approval, release and production enablement remain separate decisions.
