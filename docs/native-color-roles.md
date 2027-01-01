<!-- Created by Cory McCabe -->

# Native color roles

Use the shared [SwiftUI colors](../native/Shared/BrandColors.swift) for iOS and macOS. A control’s purpose determines its color. Keep the surrounding surface and explanatory content quiet so the action is easy to find.

| Intent | SwiftUI color | Example |
| --- | --- | --- |
| Primary action | `followActionFill` with `followActionLabel` | Subscribe, Purchase, Add to plan |
| Handoff | `followHandoffFill` with `followHandoffLabel` | Do this for me and its open button use purple on iPhone and mint on Mac |
| Calendar check | `followCalendarCheckFill` with `followCalendarCheckLabel`, or `followCalendarCheck` alone | Mint circles and green checks on iPhone, blue selections on Mac |
| Link | `followLink` | Copy address, Restore Purchases, View all tasks |
| Link on a navy surface | `followLinkOnNavy` | See Pro inside capture |
| On/off switches | `followSwitchOn` | Followthrough mint when on on iPhone and Mac |
| Selection | `followSelection` and `followSelectionSurface` | Current plan, active tab, selected sidebar item |
| Supporting content | `followSupporting` | Benefit icon, renewal terms, usage counts |
| Information | `followNoticeSurface` | Neutral trial countdown reminder |
| Trial ended | `followTrialEndedSurface` | Soft blue on iPhone, neutral on Mac, with the same blue detail link |
| Annual savings | `AnnualSavingsBadge` with white on `followSavingsFill` | Save 28% at US preview prices |
| Status text | `followWarning` and `followError` | High priority, overdue, validation or sync error |
| Workdays | `workDaySelectedFill` and `workDaySelectedText` | Selected weekdays use a pale blue background |
| Brand | `followMint` on `followNavy` | Membership mark, countdown progress on `followProgressTrack` |

Use a neutral treatment for secondary actions like Stay on Free. A static icon does not get a link tint. Keep a selected indicator, border or check mark in addition to color. System destructive and disabled states, project colors and priorities retain their meaning. Capture success and completed tasks can use mint with an explicit confirmation symbol.

### Examples across the app

- Use mint with navy for Save project, Verify sender, photo review, sharing and checkout. Reserve purple with white text for the iPhone handoff flow. Use the neutral disabled state when the action is unavailable.
- The sidebar, workdays and active filters use blue. Search matches use a light blue highlight. Task completion keeps a mint checkmark. Keep project swatches and labels tied to the user’s choices.
- Both offer layouts use the same annual savings capsule above the card. On narrow iPhones the capsule sits inline. The live amount comes from the StoreKit monthly and annual prices. Hide the badge when the price comparison is unavailable or there is no saving. Its fixed blue keeps white text readable in either appearance.
- Preserve neutral SF Symbols for explanatory rows, the gray preview menu and blue text for navigation. Use the lighter link color on navy, including the insertion point in the capture field.

## Review

1. Compare the selected plan and unselected plans in both appearances. Verify the blue outline moves along with the radio button while savings stay in place.
2. Compare the primary and secondary actions on iPhone and Mac. Check linked text against both light surfaces and the navy capture card.
3. Confirm the remaining trial time is readable in text. The progress track is fixed slate on navy so it remains visible in both appearances.
4. Verify the selected project filter, calendar checks, workdays and search highlights. Check that the custom project colors are unchanged.
5. Check that trial expiration looks informational. Confirm the blue link remains prominent and the notice does not imply a successful purchase.

Calculated from the design colors, navy on mint is 10.06:1. White on handoff purple and blue links on white are both 5.77:1. Blue on the neutral light and dark notice surfaces is 4.79:1 and 5.09:1 respectively. On the iPhone trial-ended notice, the same links reach 4.84:1 in light mode and 5.59:1 in dark mode. The track has 3.06:1 contrast with the navy card and 3.28:1 with the mint fill. These values describe solid colors. System materials, focus rings and disabled states need visual checks in context.
