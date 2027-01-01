<!-- Created by Cory McCabe -->

# Followthrough Pro purchases

[Ethos Apps, LLC](https://appstoreconnect.apple.com/apps/6823012880/distribution/info) has one iOS and macOS record, Apple ID `6823012880` and bundle ID `com.ethos.followthrough`. Both subscriptions are level 1 in [Followthrough Pro](https://appstoreconnect.apple.com/apps/6823012880/distribution/subscription-groups/22780819). The Paid Apps Agreement was active at setup. All three drafts have English (U.S.) names and descriptions, worldwide availability, price schedules, review screenshots and reviewer instructions. The [external group](https://appstoreconnect.apple.com/teams/68b7a740-692a-482d-a0cb-97670ca10345/apps/6823012880/testflight/groups/26395497-2eeb-41ce-bd56-2f19b8296955/builds) received iOS and macOS 1.0 (55) for TestFlight. Public submission is pending.

| Product | StoreKit product ID | U.S. price | Type |
| --- | --- | --- | --- |
| [Monthly](https://appstoreconnect.apple.com/apps/6823012880/distribution/subscriptions/6853936016) | `com.ethos.followthrough.pro.monthly` | $6.99 | Auto-renewing, 1 month |
| [Annual](https://appstoreconnect.apple.com/apps/6823012880/distribution/subscriptions/6853934860) | `com.ethos.followthrough.pro.annual` | $59.99 | Auto-renewing, 1 year paid upfront |
| [Lifetime](https://appstoreconnect.apple.com/apps/6823012880/distribution/iaps/6853936675) | `com.ethos.followthrough.pro.lifetime` | $199.00 | Non-consumable |

Use StoreKit’s localized display price. Select Annual by default. Keep the customer count off the paywall. The [30-day trial](membership.md) is a Followthrough grant on the first successful capture. Apple has no introductory trial configured for these products. There is no Stripe dependency.

## Live backend

The [migration](../supabase/migrations/20261230023502_app_store_purchases.sql) and [Edge Function](../supabase/functions/app-store/index.ts) are deployed in Ethos’s Followthrough project. Both [Apple notification URLs](https://developer.apple.com/help/app-store-connect/configure-in-app-purchase-settings/enter-server-urls-for-app-store-server-notifications) are saved.

| Environment | App Store Server Notifications V2 |
| --- | --- |
| Sandbox | `https://wuliejgcvpsgxfwrtzcw.supabase.co/functions/v1/app-store/notifications/sandbox` |
| Production | `https://wuliejgcvpsgxfwrtzcw.supabase.co/functions/v1/app-store/notifications/production` |

The function verifies the Apple-signed envelope, transaction and renewal information separately. [Apple’s server library](https://github.com/apple/app-store-server-library-node) validates the decoded data, environment and app identity. The [Edge verifier](../supabase/functions/app-store/verifier.ts) verifies the JWS signature and certificate chain at signing time using WebCrypto and pinned [Apple roots](https://www.apple.com/certificateauthority/). The deployed runtime lacks the Node X.509 methods used by Apple's default implementation. No online certificate-status or transaction-history request is made. [Apple can omit the numeric app ID in sandbox](https://developer.apple.com/documentation/appstoreservernotifications/data). Both environments require the matching bundle and environment. Production additionally requires the numeric ID on notifications.

Apple cannot supply a Supabase user token. The function authenticates callbacks by signature. The separate device verification path also requires a server secret. Only server roles can invoke checkout and receipt RPCs. Keep all server credentials off devices. The database stores transaction identifiers and dates without retaining raw signed payloads.

## Native checkout contract

The [planner route](../app/api/native/purchases/route.ts) accepts JSON by POST at `/api/native/purchases`. The [relay changes](patches/release-relay-v44.patch) retain bearer authentication and forward a known store header. The planner resolves the owner and session server-side. See [release settings](membership.md#release-and-verification) for the staged deployment sequence and the current beta settings.

The shared iOS and Mac client reads a verified `AppTransaction.shared` for the Followthrough bundle. It sends `signedAppTransaction` and `expectedEnvironment` with `action=testflight` for Sandbox or `action=installation` for Production. The private verifier checks Apple's signed app identity, expected environment and dates. Unknown stores and local Xcode receipts are ineligible. Public checkout still requires explicit activation.

In Dual mode the [session check](../lib/native-store.ts) binds the verified environment to the authenticated native session. A header can signal a mismatch after replacing a TestFlight install with the public app. The header alone cannot establish access. The client can renew an expired installation proof on a `store_required` error. Offers, holds and usage are scoped to that same store. Unfinished deliveries are independently verified with the matching Apple transaction verifier. Web and email have no native session and use production after public activation.

1. Send `{"action":"offer","expectedEnvironment":"Sandbox"}` for testing. Include the expected environment on every request. A mismatch fails before any reservation or purchase. Use the returned `appAccountToken` for every [StoreKit purchase](https://developer.apple.com/documentation/storekit/product/purchaseoption/appaccounttoken(_:)). Show Lifetime only for `available`. An active subscription, including grace, blocks Lifetime. Hide other purchase options when the account owns Lifetime. Never show a purchase button while payment is pending.
2. For Lifetime, create a random UUID v4 per attempt and persist it. Send `reserve` with `attemptId` only after the user taps Buy. A `reserved` hold lasts five minutes. Send `begin` with that same ID immediately before purchase. Only `ready` permits opening the Apple sheet. If the request times out, reconcile transaction updates before retrying.
3. Send `cancel` with the same ID only for an abandoned preflight or a confirmed StoreKit `userCancelled` outcome. [Pending purchases](https://developer.apple.com/documentation/storekit/product/purchaseresult) keep their spot. Never release a spot on a timeout, app exit or verification failure.
4. Send `verify` with `signedTransaction` containing the transaction JWS on purchase, restore, unfinished transactions and updates. Call `finish()` only after a successful acknowledgement of `recorded`, `duplicate` or `stale`. Refresh membership for access. Acknowledgement alone cannot grant Pro. Sandbox tests read `activePlan` on a fresh offer. Sandbox never changes production membership.
5. On `account_mismatch`, ask the customer to sign into the original account. On `review`, surface a support path and prevent another purchase. Retry transient failures. A restore missing the token can only use a previously bound original transaction.

## The first 100 Lifetime customers

Each environment has 100 numbered slots shared across both devices. Database locks serialize checkouts. A pending payment stays reserved until confirmed or explicitly cancelled. A verified payment permanently counts one slot per account. A refund revokes access and a refund reversal can restore it. Neither a refund nor account deletion puts the slot back on sale. Account deletion unlinks the owner and removes the purchase projection. A restricted receipt retains the store, original Apple transaction ID, slot and signed and revocation dates. It contains no task data, account token or owner ID.

**Lifetime after deletion.** On a new Followthrough account using the same Apple Account, choose Restore Purchases. Only this explicit flow can reclaim an unlinked sold spot. The verifier checks Apple’s signed app and purchase records, including matching [app transaction IDs](https://developer.apple.com/documentation/storekit/apptransaction/apptransactionid). The database refuses revoked purchases and transfers from active accounts. A successful restore reuses the original slot even at sellout. It never recovers the deleted workspace. For mismatches, confirm the Apple Account before escalating to support.

The cap controls Followthrough checkout and automatic grants. Apple can still deliver a paid transaction outside the expected sequence. If a spot is available, honor the signed payment and record the anomaly. If all 100 are committed, queue the payment for review. Never displace a pending customer or issue a 101st automatic grant. At sellout, hide Lifetime, remove the launch product from sale in App Store Connect and preserve restores. There is no automatic switch to a higher price.

Before launch, assign an operator to check pending payments and unresolved exceptions. These read-only queries belong in the private Supabase SQL editor.

```sql
select environment, state, count(*) as slots, min(changed_at) as oldest
from ft_billing.lifetime_slots group by environment, state order by 1, 2;

select environment, reason, count(*) as open_cases, min(received_at) as oldest
from ft_billing.apple_review where resolved_at is null group by environment, reason;
```

Reconcile against Apple’s transaction history before releasing an uncertain payment. Resolve any verified over-cap charge with the customer and Apple. Do not ask the customer to buy twice. Automatic server history recovery and [Apple test notification requests](https://developer.apple.com/documentation/appstoreserverapi/request-a-test-notification) would require a separately authorized In-App Purchase key. No private Apple key is needed for the signed delivery path.

## Sandbox walkthrough

The [StoreKit client](../native/App/StorePurchases.swift) and [checkout](../native/App/StoreKitCheckout.swift) are shared by iPhone and Mac. Install both TestFlight builds or use a development-signed build with the production bundle identifier and no local StoreKit configuration. The signed receipt selects the environment at runtime. No compile-time switch is required. Local StoreKit tests use a simulator fixture and do not exercise Apple's sandbox service.

1. Sign into the same Followthrough and Apple accounts on both devices. Open **Settings → Membership**. Confirm **App Store sandbox · Test purchases only**. If there is no active purchase, choose **See Pro plans**. Check all three localized prices while Lifetime is available and verify Annual is selected by default.
2. Choose a plan and tap **Subscribe** for Monthly or Annual, or **Purchase** for Lifetime. Confirm only a no-charge test and verify the product name and price on Apple's sheet. Verify the purchased plan and access date in Membership. [TestFlight subscriptions](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testing-subscriptions-and-in-app-purchases-in-testflight/) normally renew every 24 hours up to six times, including Annual. For special scenarios use a [Sandbox Apple Account](https://appstoreconnect.apple.com/access/users/sandbox) in Apple's [testing flow](https://developer.apple.com/documentation/storekit/testing-in-app-purchases-with-sandbox).
3. On Mac use that same sandbox account. **Refresh** checks the server plan. **Restore Purchases** explicitly syncs Apple entitlements. Check that both show the same plan, including after restarting the apps. Check for a single credited transaction even if the notification arrives before the device submits it.
4. Test Lifetime with a separate sandbox tester and Followthrough workspace without an active subscription. Cancel the Apple sheet first and confirm the spot returns. Complete a new test purchase and restore on the other device. Exactly one sandbox spot should be used. Check the queries above for any pending or review states. Production inventory and membership must stay unchanged.

## Before enabling purchases

- Run `node --import tsx --test tests/*.test.ts` and the [SQL suite](../tests/supabase/app-store.sql) against a disposable, freshly migrated PostgreSQL instance with Supabase roles. The SQL suite rolls back. In `supabase/functions/app-store`, run `deno test --no-config --lock=deno.lock --frozen --allow-run=openssl --allow-read --allow-write --allow-env apple_test.ts`. Its ephemeral trust root is confined to tests.
- Run [the Swift policy checks](../native/Scripts/verify-purchases.swift), then complete the sandbox walkthrough. Also test renewals, cancellation, grace, expiry, refunds, replay, pending approval, account switching and a last-slot race in an isolated database. Confirm both notification delivery orders, unchanged production inventory and unchanged Free usage.
- Recheck storefronts, pricing, reviewer sign-in and screenshots against the final build. After separate authorization, [submit the first products with a new app version](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-in-app-purchase/). Beta App Review does not submit products for public sale.
