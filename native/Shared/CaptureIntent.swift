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
                dialog: "Open this task?", showDialogAsPrompt: false, snippetIntent: snippet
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
                    HStack(spacing: 7) {
                        Image(.followthroughMark).accessibilityHidden(true)
                        Text("^[\(taskIDs.count) task](inflect: true)")
                    }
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
                .modifier(CaptureSurface())
            }
        }
    }
}

// Shortcuts supplies the sheet and its actions. Keep every task field
// together on one opaque surface, including when the host scrolls it.
@available(iOS 26.0, *)
private struct CaptureSurface: ViewModifier {
    func body(content: Content) -> some View {
        CaptureInsets {
            content
                .lineLimit(nil)
                .multilineTextAlignment(.leading)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 422, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .background(Color.followNavy, in: .rect(cornerRadius: 24))
                .padding(.vertical, 7)
                .environment(\.colorScheme, .dark)
        }
        .frame(maxWidth: .infinity)
    }
}

@available(iOS 26.0, *)
private struct CaptureInsets: Layout {
    private func contentProposal(_ width: CGFloat) -> ProposedViewSize {
        // Shortcuts normally proposes the action row width. On the Duo
        // cover it can propose a 420-point canvas for a 322-point row.
        let actionWidth: CGFloat = width.rounded() == 420 ? 322 : 470
        return ProposedViewSize(width: max(0, min(width, actionWidth)), height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 352
        let height = subviews[0].sizeThatFits(contentProposal(width)).height
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.minY),
                          anchor: .top, proposal: contentProposal(bounds.width))
    }
}

@available(iOS 26.0, *)
private struct SavedTaskDetails: View {
    let task: FTTask
    let workspace: Workspace
    @ScaledMetric(relativeTo: .body) private var wideSize: CGFloat = 16
    @ScaledMetric(relativeTo: .body) private var narrowSize: CGFloat = 15

    var body: some View {
        // Shortcuts can drop the last glyph at fractional font sizes.
        ViewThatFits(in: .horizontal) {
            TaskCardContent(task: task, workspace: workspace, bodySize: wideSize.rounded())
                .frame(width: 422, alignment: .leading)
            TaskCardContent(task: task, workspace: workspace, bodySize: narrowSize.rounded())
        }
        .modifier(CaptureSurface())
    }
}

@available(iOS 26.0, *)
private struct TaskCardContent: View {
    let task: FTTask
    let workspace: Workspace
    let bodySize: CGFloat

    private var project: FTProject? { workspace.project(task.projectId) }
    private var timeZone: TimeZone { TimeZone(identifier: workspace.settings.timeZone) ?? .current }
    private var priorityColor: Color {
        switch task.priority {
        case .top: Color.followError
        case .high: Color.followWarning
        default: .primary
        }
    }

    var body: some View {
        let title = task.displayTitle(project: project, scopedProjectID: task.projectId)
        VStack(alignment: .leading, spacing: 7) {
            header(title)
            planning
            if !task.steps.isEmpty {
                Divider()
                checklist
            }
            if !task.notes.isEmpty && task.notes != task.source {
                details("Notes", task.notes)
            }
            if let input = task.originalInputForPreview(displayTitle: title) {
                details("Original input", input)
                    .font(.system(size: bodySize - 1))
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Color.followMint).frame(width: 3)
                    }
            }
        }
        .font(.system(size: bodySize))
    }

    private func header(_ title: String) -> some View {
        let titleSize = bodySize + 7
        let secondary = Color.primary.opacity(0.78)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(.followthroughMark)
                    .font(.system(size: titleSize))
                    .frame(width: titleSize)
                    .foregroundStyle(Color.followMint)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: titleSize, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: "folder.fill")
                    .frame(width: titleSize)
                    .foregroundStyle(project.map { Color(hex: $0.color) } ?? secondary)
                    .accessibilityHidden(true)
                Text(project?.name ?? String(localized: "No project"))
                    .fontWeight(.medium)
                    .foregroundStyle(project == nil ? secondary : Color.primary.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var planning: some View {
        let duration = FTTask.duration(task.estimateMinutes)
        let deadline = day(task.dueDate) ?? String(localized: "None")

        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 8) {
                metric("Duration", duration).frame(maxWidth: .infinity, alignment: .leading)
                metric("Deadline", deadline).frame(maxWidth: .infinity, alignment: .leading)
                metric("Priority", task.priority.title, color: priorityColor).frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 8) {
                metric("Duration", duration, inline: true)
                metric("Deadline", deadline, inline: true)
                metric("Priority", task.priority.title, color: priorityColor, inline: true)
            }
        }

        if task.remainingMinutes != task.estimateMinutes || task.estimateMinutes >= TaskSplitPreference.minimumMinutes {
            VStack(alignment: .leading, spacing: 4) {
                if task.remainingMinutes != task.estimateMinutes {
                    Text("\(task.remainingLabel) remaining")
                }
                if task.estimateMinutes >= TaskSplitPreference.minimumMinutes {
                    Text(task.allowsSplitting ? "Can split across sessions" : "Single session")
                }
            }
            .foregroundStyle(Color.primary.opacity(0.8))
        }
        let blockers = task.blockers.compactMap { id in
            workspace.tasks.first { $0.id == id && $0.deletedAt == nil }?.title
        }
        if !blockers.isEmpty { details("Blocked by", blockers.joined(separator: ", ")) }
    }

    private func metric(_ label: LocalizedStringKey, _ value: String, color: Color = .primary, inline: Bool = false) -> some View {
        let caption = Text(label)
            .font(.system(size: bodySize - 2))
            .foregroundStyle(Color.primary.opacity(0.8))
        let detail = Text(value).fontWeight(.semibold).foregroundStyle(color)
        let stacked = VStack(alignment: .leading, spacing: 3) {
            caption
            detail
        }
        return Group {
            if inline {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        caption
                        Spacer(minLength: 0)
                        detail
                    }
                    stacked
                }
            } else {
                stacked
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Suggested steps").fontWeight(.semibold)
                Text("\(task.steps.filter(\.done).count) of \(task.steps.count)")
                    .font(.system(size: bodySize - 1))
                    .fixedSize()
                    .foregroundStyle(Color.primary.opacity(0.8))
            }
            ForEach(task.steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: step.done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: bodySize - 1))
                        .foregroundStyle(step.done ? Color.followMint : Color.primary.opacity(0.5))
                        .accessibilityLabel(step.done ? "Complete" : "Incomplete")
                    Text(step.title)
                        .strikethrough(step.done)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func details(_ label: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: bodySize - 2, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.8))
            Text(value)
        }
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
