// Created by Cory McCabe
// swiftc native/Shared/{Models,UpNext}.swift native/Scripts/verify-membership.swift -o /tmp/verify-membership
import Foundation

@main
struct VerifyMembership {
    static func main() throws {
        let start = Date.iso("2026-10-06T16:00:00.000Z")!
        let end = Date.iso("2026-11-05T16:00:00.000Z")!
        let trial = FTMembership(status: "trial", trialStartedAt: "2026-10-06T16:00:00Z",
                                trialEndsAt: "2026-11-05T16:00:00Z", hasPro: true,
                                features: .init(emailForwarding: true, lockScreenWidgets: true, controlCenterWidgets: true))
        precondition(trial.daysLeft(at: start) == 30)
        precondition(trial.daysLeft(at: end.addingTimeInterval(-86401)) == 2)
        precondition(trial.daysLeft(at: end.addingTimeInterval(-1)) == 1)
        precondition(trial.daysLeft(at: end) == 0 && trial.phase(at: end) == .unavailable)
        let settings = FTSettings(timeZone: "America/Chicago", workStart: "09:00", workEnd: "17:00",
                                  workDays: [1,2,3,4,5], maxBlockMinutes: 90, breakEveryMinutes: 90, breakMinutes: 15)
        var workspace = Workspace(projects: [], tasks: [], busy: [], blocks: [], settings: settings,
                                  plannedAt: nil, currentDate: "2026-11-05", revision: 1, warnings: [])
        let decoder = JSONDecoder()
        let legacy = try JSONEncoder().encode(workspace)
        let old = try decoder.decode(Workspace.self, from: legacy)
        precondition(old.membership == nil)
        var object = try JSONSerialization.jsonObject(with: legacy) as! [String: Any]
        object["membership"] = NSNull()
        let unknown = try decoder.decode(Workspace.self, from: JSONSerialization.data(withJSONObject: object))
        precondition(unknown.membership?.phase(at: start) == .unavailable)
        let before = end.addingTimeInterval(-30)
        workspace.membership = trial
        let original = WidgetPlan(workspace: workspace, now: before, updatedAt: before)
        let cached = try decoder.decode(WidgetPlan.self, from: JSONEncoder().encode(original))
        precondition(cached.lockScreenDates(from: before).last == end)
        precondition(cached.lockScreenDates(from: end) == [end])
        precondition(cached.widgetAccess!.allowsDetails(at: before))
        precondition(cached.widgetAccess!.allowsQuickEntry(at: before))
        precondition(!cached.widgetAccess!.allowsDetails(at: end))
        precondition(!cached.widgetAccess!.allowsQuickEntry(at: end))
        workspace.membership = FTMembership(status: "free")
        let free = WidgetPlan(workspace: workspace, now: end, updatedAt: end)
        precondition(!free.widgetAccess!.allowsDetails(at: end))
        precondition(!free.widgetAccess!.allowsQuickEntry(at: end))
        precondition(free.timelineDates(from: end) == cached.timelineDates(from: end))
        let paid = FTMembership(status: "paid", plan: "lifetime", trialEndsAt: trial.trialEndsAt,
                                hasPro: true, features: trial.features)
        precondition(paid.phase(at: end) == .paid && paid.widgetAccess.allowsDetails(at: end))
        let grace = FTMembership(status: "grace", plan: "annual", paidThrough: trial.trialEndsAt,
                                 hasPro: true, features: trial.features)
        precondition(grace.phase(at: before) == .grace && !grace.widgetAccess.allowsQuickEntry(at: end))
        print("Membership and widget expiry checks passed")
    }
}
