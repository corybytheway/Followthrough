// Created by Cory McCabe
import SwiftUI

struct MembershipLink: View {
    let store: WorkspaceStore

    var body: some View {
        Section {
            Button { store.showMembership = true } label: {
                HStack {
                    Label {
                        Text("Membership")
                    } icon: {
                        Image(systemName: "person.crop.circle").foregroundStyle(Color.followSupporting)
                    }
                    Spacer()
                    if let membership = store.displayedMembership {
                        TimelineView(.everyMinute) { clock in
                            Text(membership.summary(at: clock.date)).foregroundStyle(Color.followSupporting)
                        }
                    } else if store.membershipDisplay.state == .reconnect {
                        Text("Reconnect").foregroundStyle(Color.followSupporting)
                    } else if store.membershipDisplay.state == .failed {
                        Text("Check status").foregroundStyle(Color.followSupporting)
                    } else if store.membershipDisplay.showsSandbox {
                        Text("Sandbox").font(.callout)
                    } else {
                        Text("Checking…").foregroundStyle(Color.followSupporting)
                    }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("membershipSettings")
        } header: { Text("Your plan").id("settingsTop") }
    }
}

private extension FTMembership {
    func summary(at now: Date) -> LocalizedStringKey {
        switch phase(at: now) {
        case .eligible: "30-day trial available"
        case .trial: daysLeft(at: now) == 1 ? "Final day of Pro" : "Pro · \(daysLeft(at: now)) days left"
        case .free: "Free"
        case .paid: plan == "lifetime" ? "Lifetime Pro" : "Pro"
        case .grace: "Pro · Check billing"
        case .unavailable: "Check status"
        }
    }
}

struct MembershipPresentation: ViewModifier {
    @Bindable var store: WorkspaceStore
    @Environment(\.scenePhase) private var phase
    @State private var openedSandbox = false

    func body(content: Content) -> some View {
        let membership = store.workspace?.membership
        content
            #if os(macOS)
            .sheet(isPresented: $store.showMembership, onDismiss: { store.proOfferReason = nil }) {
                MacMembershipSheet(store: store, reason: store.proOfferReason)
            }
            #else
            .sheet(isPresented: $store.showMembership, onDismiss: { store.proOfferReason = nil }) {
                PhoneMembershipScreen(store: store, reason: store.proOfferReason)
                    .captureSheet(store)
            }
            #if DEBUG
            .sheet(isPresented: $store.showProPreview) {
                PhoneMembershipScreen()
                    .captureSheet(store)
            }
            #endif
            #endif
            .task(id: phase == .active ? store.purchaseWorkspace : nil) {
                guard phase == .active, store.purchaseWorkspace != nil else { return }
                // The sheet fetches its initial offer. Only refresh an already
                // open checkout when coming back from the background.
                let refreshOffer = store.showMembership && !store.purchases.loading
                    && (store.purchases.offer != nil || store.purchases.needsAttention)
                await store.purchases.reconcile(store)
                if refreshOffer, !Task.isCancelled, store.showMembership { await store.purchases.load(store) }
            }
            .onChange(of: store.purchases.sandbox && store.workspace != nil && phase == .active, initial: true) { _, ready in
                guard ready, !openedSandbox,
                      ProcessInfo.processInfo.arguments.contains("--open-sandbox-membership") else { return }
                openedSandbox = true
                store.showMembership = true
            }
            .task(id: phase == .active ? membership?.accessEnd : nil) {
                guard phase == .active, let end = membership?.accessEnd else { return }
                do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled, store.workspace?.membership?.accessEnd == end else { return }
                await store.sync(afterExternalChange: true)
            }
    }
}

struct MembershipNotice: View {
    let store: WorkspaceStore
    let membership: FTMembership
    let owner: String
    let end: Date
    @State private var dismissed: String?

    var body: some View {
        TimelineView(.everyMinute) { clock in
            // The server can confirm expiry between two minute ticks.
            let expired = membership.phase(at: clock.date) == .free
            let expiring = membership.phase(at: clock.date) == .trial && membership.daysLeft(at: clock.date) <= 3
            let key = "membership.notice." + owner + (expired ? ".ended" : ".ending")
            if (expired || expiring) && dismissed != key && UserDefaults.standard.object(forKey: key) as? Date != end {
                HStack(spacing: 12) {
                    if !expired {
                        Image(systemName: "clock")
                            .foregroundStyle(Color.followSupporting).accessibilityHidden(true)
                    }
                    Button { store.showMembership = true } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(expired ? "Your Pro trial ended" : membership.summary(at: clock.date))
                                .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            Text(expired ? "See what changed on Free" : "See what stays on Free")
                                .font(.subheadline).foregroundStyle(Color.followLink)
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("membershipNotice")
                    Button {
                        UserDefaults.standard.set(end, forKey: key)
                        dismissed = key
                    } label: {
                        Image(systemName: "xmark").font(.subheadline).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Dismiss membership reminder")
                }
                .buttonStyle(.plain).padding(.leading, 14).padding(.trailing, 4).padding(.vertical, 12)
                .background(expired ? Color.followTrialEndedSurface : Color.followNoticeSurface, in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }
}

struct MembershipDetails: View {
    let membership: FTMembership
    let showsSandbox: Bool
    let now: Date
    let forwarding: Bool
    let refresh: () async -> Void
    @State private var checking = false
    private var phase: FTMembership.Phase { membership.phase(at: now) }

    private var sectionSpacing: CGFloat {
        #if os(macOS)
        14
        #else
        22
        #endif
    }

    private var usageSpacing: CGFloat {
        #if os(macOS)
        7
        #else
        12
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: sectionSpacing) {
            if showsSandbox { SandboxLabel() }
            MembershipHeader(membership: membership, now: now)
            if phase == .unavailable {
                Text("We couldn’t verify your plan. Your tasks and settings are safe. Reconnect to check your access.")
                Button(checking ? "Checking…" : "Check again") {
                    Task { checking = true; await refresh(); checking = false }
                }.disabled(checking)
            } else {
                if phase == .free, let usage = membership.freeUsage {
                    VStack(alignment: .leading, spacing: usageSpacing) {
                        Text("Free usage").font(.headline)
                        MembershipAllowance(title: "AI captures this week", allowance: usage.aiCapturesThisWeek)
                        #if os(iOS)
                        Text(usage.aiCapturesThisWeek.used >= usage.aiCapturesThisWeek.limit
                             ? "Basic capture stays available. AI resets Monday."
                             : "Resets Monday. One prompt can create several tasks.")
                            .font(.caption).foregroundStyle(Color.followSupporting)
                        #endif
                        MembershipAllowance(title: "Do This For Me", allowance: usage.handoffsToday)
                        #if os(macOS)
                        Text("AI resets Monday. One handoff per day. Retries are free.").font(.caption).foregroundStyle(Color.followSupporting)
                        #else
                        Text("One task per day. Retrying the same task doesn’t count twice.").font(.caption).foregroundStyle(Color.followSupporting)
                        #endif
                    }
                }
                VStack(alignment: .leading, spacing: 16) {
                    Text(phase == .free ? "What changes on Free" : (phase == .trial ? "When the trial ends" : "Pro features")).font(.headline)
                    MembershipFeature(icon: "envelope", title: "Email forwarding", note: emailNote)
                    #if os(macOS)
                    MembershipFeature(icon: "lightbulb", title: "Task suggestions", note: suggestionNote)
                    #else
                    MembershipFeature(icon: "lock.rectangle", title: "Lock Screen", note: lockNote)
                    MembershipFeature(icon: "switch.2", title: "Control Center", note: controlNote)
                    #endif
                }
                if phase == .free || phase == .trial || phase == .eligible {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        #if os(macOS)
                        Text("Keep your tasks, projects and calendars. Basic capture, planning and the menu bar stay free.")
                        #else
                        Text("Always yours").font(.headline)
                        Text("Keep your tasks, projects, calendar connections and settings. Basic capture and planning stay free.")
                        #endif
                    }.font(.callout)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emailNote: LocalizedStringKey {
        if phase == .trial {
            return forwarding
                ? "Forwarding pauses on Free. Your address and senders stay saved."
                : "Set up forwarding in Settings during your trial. It pauses on Free."
        }
        if phase == .free {
            return forwarding
                ? "Your settings are saved. Emails forwarded on Free won’t become tasks."
                : "Forwarding requires Pro. You can still paste an email into capture."
        }
        return forwarding ? "Forwarding is connected." : "Approve your sending address in Settings to forward emails as tasks."
    }

    #if os(macOS)
    private var suggestionNote: LocalizedStringKey {
        switch phase {
        case .trial: "Suggestions pause on Free. Your preferences are saved."
        case .free: "Suggestions are paused. Your preferences are saved."
        default: "Get suggestions for tasks you keep moving to another day."
        }
    }
    #else
    private var lockNote: LocalizedStringKey {
        switch phase {
        case .free, .trial: "Up Next stays in place and opens Today. Task details are hidden on Free."
        default: "See your next task without opening Followthrough."
        }
    }

    private var controlNote: LocalizedStringKey {
        "Use Open Task Editor to add a task in Followthrough. To type over another app, see Quick Capture in Settings."
    }
    #endif
}

private struct TrialProgressStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.followProgressTrack)
                Capsule().fill(Color.followMint)
                    .frame(width: proxy.size.width * CGFloat(configuration.fractionCompleted ?? 0))
            }
        }
        #if os(macOS)
        .frame(height: 8)
        #else
        .frame(height: 4)
        #endif
    }
}

private struct MembershipHeader: View {
    let membership: FTMembership
    let now: Date
    private var phase: FTMembership.Phase { membership.phase(at: now) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image("FollowthroughMark").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 22, height: 22).accessibilityHidden(true)
                Text("Followthrough").font(.headline)
            }.foregroundStyle(Color.followMint)
            switch phase {
            case .trial:
                if let end = membership.trialEnd {
                    if membership.daysLeft(at: now) == 1 {
                        Text("Final day of Pro").font(.title.bold())
                        Text(timerInterval: now...end, countsDown: true).monospacedDigit().font(.headline)
                    } else {
                        Text("\(membership.daysLeft(at: now)) days of Pro left").font(.title.bold())
                    }
                    ProgressView(value: min(1, max(0, end.timeIntervalSince(now) / (720 * 3600))))
                        .progressViewStyle(TrialProgressStyle()).accessibilityLabel("Trial remaining")
                    Text("Trial ends \(end.formatted(date: .abbreviated, time: .shortened))")
                        .font(.callout)
                }
            case .eligible:
                Text("30 days of Pro").font(.title.bold())
                Text("Your first saved task starts your trial.")
            case .free:
                Text("Free plan").font(.title.bold())
                if let end = membership.trialEnd {
                    Text("Your trial ended \(end.formatted(date: .abbreviated, time: .omitted)).")
                } else { Text("Your tasks and projects are still here.") }
            case .paid:
                Text(membership.plan == "lifetime" ? "Lifetime Pro" : (membership.plan == "annual" ? "Annual Pro" : "Monthly Pro")).font(.title.bold())
                if let end = membership.accessEnd { Text("Access through \(end.formatted(date: .abbreviated, time: .omitted))") }
            case .grace:
                Text("Pro is still active").font(.title.bold())
                if let end = membership.accessEnd {
                    Text("Check your App Store payment method by \(end.formatted(date: .abbreviated, time: .shortened)) to keep Pro.")
                }
            case .unavailable: Text("Checking your plan").font(.title.bold())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white).padding(20)
        .background(Color.followNavy, in: RoundedRectangle(cornerRadius: 20))
        .accessibilityIdentifier("membershipPlan")
    }
}

private struct MembershipFeature: View {
    let icon: String
    let title: LocalizedStringKey
    let note: LocalizedStringKey
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Color.followSupporting).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(note).font(.callout).foregroundStyle(Color.primary.opacity(0.72)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct MembershipAllowance: View {
    let title: LocalizedStringKey
    let allowance: FTMembership.Usage.Allowance
    var body: some View {
        #if os(macOS)
        HStack {
            Text(title)
            Spacer()
            Text("\(allowance.used) of \(allowance.limit)").monospacedDigit().foregroundStyle(Color.followSupporting)
        }
        .font(.callout)
        #else
        LabeledContent {
            Text("\(allowance.used) of \(allowance.limit)").monospacedDigit()
        } label: {
            Text(title)
        }
        .font(.callout)
        #endif
    }
}
