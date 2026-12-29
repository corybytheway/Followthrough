# Followthrough Lock Screen widget scope

Author: Cory McCabe

This task defines the first release scope for two Followthrough surfaces on iPhone and iPad. Design and implementation are separate work. The minimum versions are iOS 18 and iPadOS 18, matching the [native app targets](../native/Scripts/generate-project.py).

| Entry | Type | Placement |
| --- | --- | --- |
| **Up Next** | Rectangular WidgetKit accessory (`accessoryRectangular`) | Lock Screen widget gallery on iPhone and iPad |
| **Capture Task** | WidgetKit control button | Control Center on iPhone and iPad, plus direct Lock Screen placement wherever the system offers it |

The user adds each entry through the corresponding system gallery. Apple supports rectangular Lock Screen widgets and system controls on both device families. [Rectangular widgets](https://developer.apple.com/documentation/widgetkit/widgetfamily/accessoryrectangular) · [Controls](https://developer.apple.com/documentation/widgetkit/controls-collection)

## Up Next

Show the next task from the last synced workspace in the same format as the Apple Watch complication, for example “TF: Review forecast.” Use the project’s short name when available and its full name otherwise. Show the task title alone for tasks without a project. Use smaller type and allow up to three lines. Mark the entire task line as private so iOS can hide it according to the user’s widget privacy settings. When the system hides private content, use the generic status “Next task available.” Show “No next task” when the plan is empty and “Open Followthrough” when there is no usable snapshot. A tap opens the next task in Followthrough after any required device authentication. If the task is unavailable by then, or there is no usable snapshot, open the app’s main view.

Use the cached preview and task link as starting points. The existing “Your next move” widget supports small and medium layouts and reads the shared preview. The app already handles task links. [Existing widget](../native/Widgets/FollowthroughWidget.swift) · [App routing](../native/App/WorkspaceStore.swift)

## Capture Task

The **Capture Task** control opens Followthrough with the same editor and keyboard as the New task button. Unlock the device if required. No capture notification permission or extra shortcut is needed. A pending launch waits for sign-in. Opening capture preserves the current page and any unfinished draft. Only submitting the editor adds a task.

The built-in **Capture a task** shortcut opens this editor when its input is blank. For Back Tap, assign a shortcut containing this action with the text field empty. Remove any **Go to Home Screen** action from previously customized copies. Workflows that pass typed or dictated text still save it directly in the background.

The old long-press prompt, delegate, receipt delivery and settings are commented out in [the control](../native/Shared/ControlCaptureIntent.swift), [shortcut and delegate code](../native/Shared/CaptureIntent.swift), [app](../native/App/FollowthroughApp.swift), [store](../native/App/WorkspaceStore.swift), and [settings](../native/App/SettingsView.swift). The notification extension and its supporting types remain in the project for restoration.

## Deferred

Circular and inline accessories, Live Activities, and new Mac and Apple Watch surfaces.

## Acceptance checks for implementation

- On a physical iPhone and iPad, add both entries from their respective galleries. Confirm direct Lock Screen control placement on supported configurations and launch from Control Center with the device already unlocked.
- Verify that Up Next shows the task name and opens the correct task after unlocking. Check the empty workspace, no usable snapshot, offline snapshot, and a task removed since the last sync. When iOS hides private widget content, check that the display and VoiceOver use generic status.
- Launch **Capture Task** from Control Center and the Lock Screen with Followthrough open, in the background and terminated. Check the keyboard and editable field after unlock. Cancel authentication and confirm no task is submitted.
- Repeat with **Capture a task** from Shortcuts and the same shortcut assigned to Back Tap. Start from another app and check for a direct transition without a Home Screen action, notification prompt or banner. Check that a supplied text value still saves once in the background.
- In a test workspace, verify draft preservation, cancellation, a single save and reopening after the success receipt. Check that capture still works with notifications disabled.
