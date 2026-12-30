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
    func perform() async throws -> some IntentResult & ProvidesDialog & OpensIntent {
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
            return await previewResult(ids: ids, dialog: dialog)
        }
        #endif
        return .result(dialog: dialog)
        #endif
    }

    #if os(iOS)
    @available(iOS 26.0, *)
    @MainActor
    private func previewResult(ids: [String]?, dialog: IntentDialog) async -> some IntentResult & ProvidesDialog & ShowsSnippetIntent & OpensIntent {
        guard let ids else { return .result(dialog: dialog, snippetIntent: EmptySnippetIntent()) }
        if #available(iOS 27.0, *), systemContext.isVoiceOnly {
            return .result(dialog: dialog, snippetIntent: EmptySnippetIntent())
        }
        let snippet = SavedTasksSnippet(ids: ids)
        guard ids.count == 1, let id = ids.first else {
            var result = IntentResultContainer.result(dialog: dialog, snippetIntent: snippet)
            if #available(iOS 27.0, *) { result.dialog = nil }
            return result
        }

        // The capture has already been confirmed. Only opening the task is optional.
        var result = IntentResultContainer.result(dialog: dialog, snippetIntent: EmptySnippetIntent())
        do {
            try await requestConfirmation(
                actionName: .custom(acceptLabel: "Open", acceptAlternatives: ["Open Task"],
                                    denyLabel: "Dismiss", denyAlternatives: ["Close", "Done"]),
                dialog: "Task saved. Open it?", snippetIntent: snippet
            )
            result = .result(opensIntent: OpenCapturedTaskIntent(id: id), dialog: dialog,
                             snippetIntent: EmptySnippetIntent())
        } catch {
            // Dismissing the preview or running without a UI must not undo a save.
        }
        result.dialog = nil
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
            if taskIDs.count == 1, let task = tasks.first, let workspace {
                SavedTaskDetails(task: task, workspace: workspace)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(taskIDs.count) saved")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.followMint)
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
                .foregroundStyle(.white)
                .padding(18)
                .frame(maxWidth: 304, alignment: .leading)
                .background(Color.followNavy, in: .rect(cornerRadius: 20))
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

@available(iOS 26.0, *)
private struct SavedTaskDetails: View {
    let task: FTTask
    let workspace: Workspace
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 14

    private var project: FTProject? { workspace.project(task.projectId) }
    private var timeZone: TimeZone { TimeZone(identifier: workspace.settings.timeZone) ?? .current }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(.followthroughMark)
                    .foregroundStyle(Color.followAccent)
                    .accessibilityHidden(true)
                Text(task.displayTitle(project: project, scopedProjectID: task.projectId))
            }
            .font(.system(size: bodySize + 4, weight: .semibold))
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                if let project { field("folder", "Project", project.name) }
                if let deadline = day(task.dueDate) { field("calendar", "Deadline", deadline) }
                if let start = day(task.notBefore) { field("calendar.badge.clock", "Start", start) }
                field("clock", "Duration", FTTask.duration(task.estimateMinutes))
                if task.remainingMinutes != task.estimateMinutes {
                    field("hourglass", "Remaining", task.remainingLabel)
                }
                field("flag.fill", "Priority", task.priority.title,
                      emphasized: task.priority == .top || task.priority == .high)
                field("circle.dotted", "Status", task.status.capitalized)
                if task.estimateMinutes >= TaskSplitPreference.minimumMinutes {
                    field("calendar.day.timeline.left", "Sessions", task.allowsSplitting ? "Can split" : "Single session")
                }
                let blockers = task.blockers.compactMap { id in
                    workspace.tasks.first { $0.id == id && $0.deletedAt == nil }?.title
                }
                if !blockers.isEmpty { field("link", "Blocked by", blockers.joined(separator: ", ")) }
            }
            if !task.source.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Original input").fontWeight(.semibold)
                    Text(task.source)
                }
            }
            if !task.steps.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Suggested steps").fontWeight(.semibold)
                    ForEach(task.steps) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: step.done ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: bodySize - 3))
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(step.done ? "Complete" : "Incomplete")
                            Text(step.title)
                        }
                    }
                }
            }
            if !task.notes.isEmpty && task.notes != task.source {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Notes").fontWeight(.semibold).fixedSize()
                    Text(task.notes)
                }
            }
        }
        .font(.system(size: bodySize))
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // The Shortcuts canvas can be wider than the visible glass panel.
        .frame(maxWidth: 304, alignment: .leading)
        .background(colorScheme == .dark ? Color.followNavy : .white, in: .rect(cornerRadius: 20))
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
    }

    private func field(_ icon: String, _ label: LocalizedStringKey, _ value: String,
                       emphasized: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: bodySize - 2))
                .frame(width: 15)
                .foregroundStyle(emphasized ? Color.orange : Color.primary.opacity(0.65))
                .accessibilityHidden(true)
            Text(label).foregroundStyle(.primary.opacity(0.76)).frame(width: 73, alignment: .leading)
            Text(value).fontWeight(.medium)
        }
        .accessibilityElement(children: .combine)
    }

    private func day(_ value: String?) -> String? {
        guard let day = TaskDeadline(day: value, relativeTo: .now, timeZone: timeZone) else { return nil }
        if day.dayOffset == 0 { return String(localized: "Today") }
        if day.dayOffset == 1 { return String(localized: "Tomorrow") }
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        if day.includesYear { style = style.year() }
        style.timeZone = timeZone
        return day.date.formatted(style)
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
    static var supportedModes: IntentModes { CaptureTaskIntent.supportedModes }
    @Parameter(title: "What do you need to do?", requestValueDialog: "What do you need to do?") var request: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & OpensIntent {
        try await CaptureTaskIntent(request: request).perform()
    }
}
#endif
