// Created by Cory McCabe
import AppIntents
import Foundation
#if os(iOS)
import SwiftUI
#endif

struct CaptureTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture a task"
    static let description = IntentDescription("Type or dictate a task where you are, or pass task text from a shortcut.")
    static let openAppWhenRun = false
    @available(iOS 26.0, macOS 26.0, watchOS 26.0, *)
    static var supportedModes: IntentModes { .background }
    @Parameter(title: "What do you need to do?", requestValueDialog: "What do you need to do?") var request: String
    init() {}
    init(request: String) { self.request = request }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if os(watchOS)
        try await WatchCaptureRelay.shared.capture(request)
        return .result(dialog: "Saved on your Watch. It will sync through your iPhone.")
        #else
        let ids = try await WorkspaceStore.shared.captureFromShortcut(request)
        let dialog: IntentDialog
        if let ids {
            dialog = ids.count == 1 ? "1 task added to Followthrough." : "\(ids.count) tasks added to Followthrough."
        } else {
            dialog = "Saved on this device; waiting to sync with Followthrough."
        }
        #if os(iOS)
        if #available(iOS 26.0, *) {
            return previewResult(ids: ids, dialog: dialog)
        }
        #endif
        return .result(dialog: dialog)
        #endif
    }

    #if os(iOS)
    @available(iOS 26.0, *)
    private func previewResult(ids: [String]?, dialog: IntentDialog) -> some IntentResult & ProvidesDialog & ShowsSnippetIntent {
        guard let ids else { return .result(dialog: dialog, snippetIntent: EmptySnippetIntent()) }
        if #available(iOS 27.0, *), systemContext.isVoiceOnly {
            return .result(dialog: dialog, snippetIntent: EmptySnippetIntent())
        }
        var result = IntentResultContainer.result(dialog: dialog, snippetIntent: SavedTasksSnippet(ids: ids))
        if #available(iOS 27.0, *) { result.dialog = nil }
        return result
    }
    #endif
}

struct FollowthroughShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CaptureTaskIntent(), phrases: ["Capture a task in \(.applicationName)", "Add a task to \(.applicationName)"], shortTitle: "Capture task", systemImageName: "plus.circle.fill")
    }
}

#if os(iOS)
// Re-rendering the result or tapping Open Task must never submit another capture.
@available(iOS 26.0, *)
struct SavedTasksSnippet: SnippetIntent {
    static let title: LocalizedStringResource = "Saved tasks"
    static let isDiscoverable = false
    @Parameter(title: "Task IDs") var taskIDs: [String]

    init() {}
    init(ids: [String]) { taskIDs = ids }

    @MainActor
    func perform() async throws -> some IntentResult & ShowsSnippetView {
        let store = WorkspaceStore.shared
        store.start()
        let workspace = store.workspace
        let tasks = taskIDs.prefix(3).compactMap { id in
            workspace?.tasks.first { $0.id == id && $0.deletedAt == nil }
        }
        return .result {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(.followthroughMark)
                        .font(.title3)
                        .accessibilityHidden(true)
                    if taskIDs.count == 1 {
                        Text("Saved")
                    } else {
                        Text("\(taskIDs.count) saved")
                    }
                    Spacer(minLength: 4)
                    if taskIDs.count == 1, let task = tasks.first {
                        Button(intent: OpenCapturedTaskIntent(id: task.id)) {
                            HStack(spacing: 5) {
                                Text("Open Task")
                                Image(systemName: "arrow.up.right").font(.caption.bold())
                            }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.followMint.opacity(0.14), in: Capsule())
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("openSavedShortcutTask")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.followMint)

                if let workspace, let task = tasks.first, taskIDs.count == 1 {
                    SavedTaskDetails(task: task, project: workspace.project(task.projectId),
                                     timeZone: workspace.settings.timeZone)
                } else {
                    ForEach(tasks) { task in
                        Button(intent: OpenCapturedTaskIntent(id: task.id)) {
                            HStack(spacing: 10) {
                                Text(task.title)
                                    .font(.headline).lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.right").foregroundStyle(Color.followMint)
                            }
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Open Task")
                    }
                    if taskIDs.count > 3 {
                        Text("+\(taskIDs.count - 3) more in Followthrough").font(.footnote)
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 18)
            // Shortcuts can propose a wider canvas than the visible glass panel.
            // Keep the content centered inside the narrowest phone presentation.
            .frame(maxWidth: 304, alignment: .leading)
            .background(Color.followNavy, in: .rect(cornerRadius: 20))
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .frame(maxWidth: .infinity)
        }
    }
}

@available(iOS 26.0, *)
private struct SavedTaskDetails: View {
    let task: FTTask
    let project: FTProject?
    let timeZone: String

    var body: some View {
        Text(task.displayTitle(project: project, scopedProjectID: task.projectId))
            .font(.headline).lineLimit(3).fixedSize(horizontal: false, vertical: true)
        if let project {
            Text(project.name)
                .font(.subheadline).lineLimit(1).foregroundStyle(.white.opacity(0.85))
        }
        HStack(spacing: 14) {
            Label(FTTask.duration(task.estimateMinutes), systemImage: "clock")
            if let deadline = TaskDeadline(day: task.dueDate, relativeTo: .now,
                                           timeZone: TimeZone(identifier: timeZone) ?? .current) {
                Label {
                    if deadline.dayOffset == 0 {
                        Text("Due today")
                    } else if deadline.dayOffset == 1 {
                        Text("Due tomorrow")
                    } else {
                        Text("Due \(deadline.date, format: format(for: deadline))")
                    }
                } icon: { Image(systemName: "calendar") }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.white.opacity(0.9))
    }

    private func format(for deadline: TaskDeadline) -> Date.FormatStyle {
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        if deadline.includesYear { style = style.year() }
        style.timeZone = deadline.timeZone
        return style
    }
}

@available(iOS 26.0, *)
struct OpenCapturedTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Open saved task"
    static let isDiscoverable = false
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Task ID") var taskID: String

    init() {}
    init(id: String) { taskID = id }

    @MainActor
    func perform() async throws -> some IntentResult {
        WorkspaceStore.shared.openShortcutTask(id: taskID)
        return .result()
    }
}

/* Previous notification capture delegate, including the long-press reply.
import OSLog
import UIKit
import UserNotifications

final class FollowthroughIOSAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([ControlCaptureNotifications.category])
        return true
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let request = notification.request
        if request.content.categoryIdentifier == ControlCaptureNotifications.categoryID ||
            ControlCaptureNotifications.isReceipt(request) {
            return [.banner, .list]
        }
        return []
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let content = response.notification.request.content
        if let target = ControlCaptureNotifications.receiptTarget(in: content) {
            if response.actionIdentifier == ControlCaptureNotifications.openTaskID ||
                response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                WorkspaceStore.shared.openControlCaptureReceipt(target)
            }
            return
        }
        guard content.categoryIdentifier == ControlCaptureNotifications.categoryID else { return }

        let logger = ControlCaptureNotifications.logger
        let receipt: UNMutableNotificationContent
        if response.actionIdentifier == ControlCaptureNotifications.replyID,
           let reply = response as? UNTextInputNotificationResponse {
            logger.notice("Control capture reply received")
            do {
                try await WorkspaceStore.shared.captureFromControl(reply.userText)
                return
            } catch {
                logger.error("Control capture reply failed: \((error as? APIError)?.status ?? 0, privacy: .public)")
                receipt = UNMutableNotificationContent()
                receipt.title = String(localized: "Capture needs attention")
                receipt.body = String(localized: "Open Followthrough to check the capture.")
            }
        } else if let action = ControlCaptureTaskAction(rawValue: response.actionIdentifier),
                  let target = ControlCaptureNotifications.target(in: content),
                  let requestID = content.userInfo[ControlCaptureNotifications.requestKey] as? String,
                  UUID(uuidString: requestID) != nil {
            receipt = await taskActionReceipt(action, target: target, requestID: requestID)
        } else {
            return
        }
        do {
            try await center.add(UNNotificationRequest(
                identifier: ControlCaptureNotifications.receiptID, content: receipt, trigger: nil
            ))
        } catch {
            logger.error("Control capture receipt failed: \((error as NSError).code, privacy: .public)")
        }
    }

    private func taskActionReceipt(
        _ action: ControlCaptureTaskAction, target: ControlCaptureTarget, requestID: String
    ) async -> UNMutableNotificationContent {
        let logger = ControlCaptureNotifications.logger
        let receipt = UNMutableNotificationContent()
        do {
            let synced = try await WorkspaceStore.shared.applyControlCaptureAction(action, target: target, requestID: requestID)
            logger.notice("Up Next action handled, synced: \(synced, privacy: .public)")
            if synced {
                receipt.title = action == .complete ? String(localized: "Task marked complete") : String(localized: "Task postponed")
            } else {
                receipt.title = String(localized: "Task change saved on this device")
                receipt.body = String(localized: "Waiting to sync with Followthrough.")
            }
        } catch {
            logger.notice("Up Next action could not be applied")
            receipt.title = String(localized: "Couldn’t update Up Next")
            receipt.body = String(localized: "Tap Capture Task again to refresh the preview.")
        }
        return receipt
    }
}

*/

// Preserve the identifier and request parameter of previously saved shortcuts.
struct TalkOrTypeTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk or type a task"
    static let description = CaptureTaskIntent.description
    static let isDiscoverable = false
    static let openAppWhenRun = false
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }
    @Parameter(title: "What do you need to do?", requestValueDialog: "What do you need to do?") var request: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CaptureTaskIntent(request: request).perform()
    }
}
#endif
