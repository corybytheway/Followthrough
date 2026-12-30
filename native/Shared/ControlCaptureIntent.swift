// Created by Cory McCabe
#if os(iOS)
import AppIntents
import Observation

// An OpenIntent runs in the main app. Keep a cold launch pending until the
// signed-in scene can present the same editor as the New task button.
@MainActor @Observable final class CaptureLaunch {
    static let shared = CaptureLaunch()
    var pending = false
}

enum CaptureDestination: String, AppEnum {
    case newTask
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Destination"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.newTask: "New task"]
}

struct ControlCaptureIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Task Editor"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let isDiscoverable = false
    static let openAppWhenRun = true

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Parameter(title: "Destination", default: .newTask) var target: CaptureDestination

    @MainActor
    func perform() async throws -> some IntentResult {
        CaptureLaunch.shared.pending = true
        return .result()
    }
}

/* Previous notification and long-press implementation. To restore, replace
   the OpenIntent above and re-enable the matching delegate and settings.
import AppIntents
import UserNotifications

// The same installed control can always reach the standard in-app composer.
// The foreground intent runs in the app, which installs the handler at launch.
struct OpenStandardCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Capture"
    static let isDiscoverable = false
    static let openAppWhenRun = true
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    @MainActor static var openCapture: (() -> Void)?
    @MainActor func perform() async throws -> some IntentResult {
        Self.openCapture?()
        return .result()
    }
}

struct ControlCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Task"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let isDiscoverable = false
    static let openAppWhenRun = false

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    func perform() async throws -> some IntentResult & ProvidesDialog & OpensIntent {
        if SharedStorage.widgetPlan()?.widgetAccess?.allowsQuickEntry(at: .now) == false {
            if #available(iOS 18.2, *) {
                return .result(opensIntent: OpenStandardCaptureIntent(), dialog: "Open Followthrough to add a task.")
            }
            return .result(dialog: "Open Followthrough to add a task.")
        }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized else {
            ControlCaptureNotifications.logger.notice("Control capture needs notification permission")
            return .result(dialog: "Enable Control Center Capture in Followthrough Settings.")
        }

        let content = UNMutableNotificationContent()
        content.title = String(localized: "New Task")
        content.body = String(localized: "Press and hold to enter task details.")
        content.categoryIdentifier = ControlCaptureNotifications.categoryID
        if settings.showPreviewsSetting != .never,
           let preview = ControlCapturePreview.read(),
           let target = try? JSONEncoder().encode(preview.target) {
            content.userInfo = [
                ControlCaptureNotifications.requestKey: UUID().uuidString,
                ControlCaptureNotifications.targetKey: target
            ]
        }
        do {
            try await center.add(UNNotificationRequest(
                identifier: ControlCaptureNotifications.promptID, content: content, trigger: nil
            ))
            ControlCaptureNotifications.logger.notice("Control capture prompt scheduled")
        } catch {
            ControlCaptureNotifications.logger.error("Control capture notification failed: \((error as NSError).code, privacy: .public)")
            throw error
        }
        return .result(dialog: "Press and hold the Followthrough notification to enter a task.")
    }
}
*/
#endif
