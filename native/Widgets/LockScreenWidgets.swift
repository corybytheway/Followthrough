// Created by Cory McCabe
import AppIntents
import SwiftUI
import WidgetKit

struct LockScreenNextUpWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FollowthroughLockScreenNextUp", provider: NextUpProvider()) { entry in
            NextUpView(entry: entry)
        }
        .configurationDisplayName("Up Next")
        .description("Open Today or see your next task with Pro.")
        .supportedFamilies([.accessoryRectangular])
    }
}

private struct NextUpEntry: TimelineEntry {
    let date: Date
    let status: LocalizedStringKey
    var taskID: String? = nil
    var taskTitle: String? = nil
    var projectLabel: String? = nil

    var destination: URL? {
        var link = URLComponents()
        link.scheme = "followthrough"
        link.host = "next-up"
        if let taskID {
            link.queryItems = [URLQueryItem(name: "task", value: taskID)]
        }
        return link.url
    }
}

private struct NextUpProvider: TimelineProvider {
    func placeholder(in context: Context) -> NextUpEntry {
        NextUpEntry(date: .now, status: "Your next task")
    }

    func getSnapshot(in context: Context, completion: @escaping (NextUpEntry) -> Void) {
        let now = Date.now
        completion(context.isPreview ? placeholder(in: context) : entry(at: now, plan: SharedStorage.widgetPlan()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NextUpEntry>) -> Void) {
        let now = Date.now, plan = SharedStorage.widgetPlan()
        let dates = plan?.lockScreenDates(from: now) ?? [now]
        let entries = dates.map { entry(at: $0, plan: plan) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(900))))
    }

    private func entry(at date: Date, plan: WidgetPlan?) -> NextUpEntry {
        if plan?.widgetAccess?.allowsDetails(at: date) == false {
            return NextUpEntry(date: date, status: "Open Today")
        }
        let preview = plan?.preview(at: date)
        if let preview, let taskID = preview.taskId, !taskID.isEmpty {
            return NextUpEntry(
                date: date,
                status: "Next task available",
                taskID: taskID,
                taskTitle: preview.title.isEmpty ? nil : preview.title,
                projectLabel: preview.project
            )
        }
        if preview?.hasSyncedWorkspace == true {
            return NextUpEntry(date: date, status: "No next task")
        }
        return NextUpEntry(date: date, status: "Open Followthrough")
    }
}

private struct NextUpView: View {
    let entry: NextUpEntry
    @Environment(\.redactionReasons) private var redactionReasons

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("Up Next", image: "FollowthroughMark")
                .font(.caption2)
                .widgetAccentable()
            Group {
                if redactionReasons.contains(.privacy) {
                    Text(entry.status).unredacted()
                } else if let taskTitle = entry.taskTitle {
                    Group {
                        if let projectLabel = entry.projectLabel, !projectLabel.isEmpty {
                            Text("\(projectLabel): \(taskTitle)")
                        } else {
                            Text(verbatim: taskTitle)
                        }
                    }
                    .privacySensitive()
                } else {
                    Text(entry.status)
                }
            }
            .font(.caption.weight(.medium))
            .lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .containerBackground(for: .widget) { Color.clear }
        .widgetURL(entry.destination)
    }
}

struct CaptureTaskControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.ethos.followthrough.capture-task") {
            ControlWidgetButton(action: ControlCaptureIntent()) {
                Label("Open Task Editor", image: "FollowthroughMark")
            }
        }
        .displayName("Open Task Editor")
        .description("Open Followthrough. To type without switching apps, use Run Shortcut and choose Followthrough’s Capture task.")
    }
}
