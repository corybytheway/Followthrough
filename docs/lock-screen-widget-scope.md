# Followthrough Lock Screen widget scope

Author: Cory McCabe

This task defines the first release scope for two Followthrough surfaces on iPhone and iPad. Design and implementation are separate work. The minimum versions are iOS 18 and iPadOS 18, matching the [native app targets](../native/Scripts/generate-project.py).

| Entry | Type | Placement |
| --- | --- | --- |
| **Up Next** | Rectangular WidgetKit accessory (`accessoryRectangular`) | Lock Screen widget gallery on iPhone and iPad |
| **Open Task Editor** | WidgetKit control button | Control Center on iPhone and iPad, plus direct Lock Screen placement wherever the system offers it |

The user adds each entry through the corresponding system gallery. Apple supports rectangular Lock Screen widgets and system controls on both device families. [Rectangular widgets](https://developer.apple.com/documentation/widgetkit/widgetfamily/accessoryrectangular) · [Controls](https://developer.apple.com/documentation/widgetkit/controls-collection)

## Up Next

Show the next task from the last synced workspace in the same format as the Apple Watch complication, for example “TF: Review forecast.” Use the project’s short name when available and its full name otherwise. Show the task title alone for tasks without a project. Use smaller type and allow up to three lines. Mark the entire task line as private so iOS can hide it according to the user’s widget privacy settings. When the system hides private content, use the generic status “Next task available.” Show “No next task” when the plan is empty and “Open Followthrough” when there is no usable snapshot. A tap opens the next task in Followthrough after any required device authentication. If the task is unavailable by then, or there is no usable snapshot, open the app’s main view.

Use the cached preview and task link as starting points. The existing “Your next move” widget supports small and medium layouts and reads the shared preview. The app already handles task links. [Existing widget](../native/Widgets/FollowthroughWidget.swift) · [App routing](../native/App/WorkspaceStore.swift)

## Capture Task

For text entry over the current app, add Apple’s **Run Shortcut** control to Control Center or the Lock Screen. Tap **Choose** and select **Followthrough → Capture task**, or choose the same saved shortcut used for Back Tap. On an existing setup, replace the Followthrough control in each location. Remove any **Go to Home Screen** action from older saved shortcuts. [Control Center setup](https://support.apple.com/guide/shortcuts/run-shortcuts-from-control-center-apd06a9201d4/ios)

Shortcuts asks for the required text before running the action. A workflow that supplies text skips the prompt. Followthrough saves through the existing queue without opening a scene. On iOS 26 and later, a single confirmed task can display its saved details above the current app. **Dismiss** leaves it saved and **Open** goes straight to its details. A batch shows the saved task titles. Voice-only sessions on iOS 27 and later retain spoken results. An offline save still reports that it is waiting to sync.

Keep all task text, including notes and the original input, on the same opaque navy card. Shortcuts draws the outer sheet and action row. The preview grows with Dynamic Type. When the columns no longer fit, the fields stack and Shortcuts scrolls longer content.

During a dismissal gesture on iOS 26.4 and 27.2 simulators, Shortcuts can crop a custom view from the bottom right as it scales the sheet. The view still receives its original size. A separate app with a plain SwiftUI stack and a rounded background reproduces the same crop with `requestConfirmation`. Check a second pull after scrolling to the end as well as a quick flick. Record the drag and release separately because the card can look intact again as soon as the gesture ends.

The separate **Open Task Editor** control keeps the original WidgetKit control identifier. It opens Followthrough and waits for the signed-in scene, preserving drafts and the current page. WidgetKit buttons cannot collect a missing parameter like Shortcuts can. [WidgetKit interaction model](https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities)

The old long-press prompt, delegate, receipt delivery and settings are commented out in [the control](../native/Shared/ControlCaptureIntent.swift), [shortcut and delegate code](../native/Shared/CaptureIntent.swift), [app](../native/App/FollowthroughApp.swift), [store](../native/App/WorkspaceStore.swift), and [settings](../native/App/SettingsView.swift). The notification extension and its supporting types remain in the project for restoration.

## Deferred

Circular and inline accessories, Live Activities, and new Mac and Apple Watch surfaces.

## Acceptance checks for implementation

- On a physical iPhone and iPad, add both entries from their respective galleries. Confirm direct Lock Screen control placement on supported configurations and launch from Control Center with the device already unlocked.
- Verify that Up Next shows the task name and opens the correct task after unlocking. Check the empty workspace, no usable snapshot, offline snapshot, and a task removed since the last sync. When iOS hides private widget content, check that the display and VoiceOver use generic status.
- Run **Capture task** from Control Center and the Lock Screen via **Run Shortcut**, then from Shortcuts and Back Tap. Start in another app with Followthrough suspended and terminated. Confirm that the text field appears with the keyboard, the host app stays in front, Cancel sends nothing and Done saves once. Verify there is no Home Screen action or notification. On iOS 26 and later, check that **Dismiss** keeps the task and returns to the current app. Repeat with **Open** and verify the corresponding task appears without a second save or an extra prompt.
- Repeat the saved preview check at the smallest and largest Dynamic Type sizes. On the Duo cover screen, check that the preview fills the sheet, the project and dates wrap at word boundaries, and you can scroll to the original input with **Dismiss** and **Open** still available.
- On both Duo screens, slowly drag a short preview and a preview with notes and steps upward, then release without dismissing. Check that the sheet stays rounded, the trailing column and last line remain readable, and the title returns to its starting position. Flick up to dismiss and check that the current app stays in front. Repeat in light and dark mode.
- Verify **Open Task Editor** separately with Followthrough open, in the background and terminated. Check focus after unlock, dismissal back to task details and that canceling authentication submits nothing.
- In a test workspace, verify draft preservation, cancellation, a single save and reopening after the success receipt. Check that capture still works with notifications disabled.
