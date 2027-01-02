// Created by Cory McCabe
#if os(iOS)
import SwiftUI

struct PhoneMembershipScreen: View {
    @Environment(\.dismiss) private var dismiss
    private let store: WorkspaceStore?
    @State private var offer: ProOfferReason?
    #if DEBUG
    @State private var sample = PhoneMembershipSample()

    // No account, StoreKit transaction or network session in the preview.
    init() {
        store = nil
        _offer = State(initialValue: .capture)
    }
    #endif

    init(store: WorkspaceStore, reason: ProOfferReason?) {
        self.store = store
        _offer = State(initialValue: reason)
    }

    private var membership: FTMembership? {
        #if DEBUG
        if store == nil { return sample.membership }
        #endif
        return store?.displayedMembership
    }

    private var preview: ProOfferPreview? {
        #if DEBUG
        if store == nil {
            return ProOfferPreview(lifetimeAvailable: sample.lifetimeAvailable) { action in
                try sample.confirm(action)
            }
        }
        #endif
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let store, store.membershipDisplay.state == .checking {
                    CheckingMembership(store: store) { dismiss() }
                        .padding(.horizontal, 18).padding(.vertical, 14)
                        .frame(maxWidth: 580).frame(maxWidth: .infinity)
                } else if let membership {
                    TimelineView(.everyMinute) { clock in
                        let phase = membership.phase(at: clock.date)
                        let canUpgrade = phase == .free || phase == .trial || phase == .eligible
                        if let offer, canUpgrade {
                            ProOffer(reason: offer, trial: phase == .trial, store: store, preview: preview) {
                                self.offer = nil
                            }
                            #if DEBUG
                            .onAppear { if store == nil { sample.recordVisibility(true) } }
                            .onDisappear { if store == nil { sample.recordVisibility(false) } }
                            #endif
                        } else {
                            VStack(alignment: .leading, spacing: 20) {
                                MembershipDetails(membership: membership,
                                    showsSandbox: store?.membershipDisplay.showsSandbox == true, now: clock.date,
                                    forwarding: store == nil || store?.workspace?.integrations?.email?.connected == true,
                                    refresh: { await store?.sync(afterExternalChange: true) })
                                if canUpgrade {
                                    Button { self.offer = .plans } label: {
                                        Text("See Pro plans").font(.headline).frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.borderedProminent).tint(.followActionFill).foregroundStyle(Color.followActionLabel).controlSize(.large)
                                    .accessibilityIdentifier("membershipSeePro")
                                }
                                if let store, phase == .paid || phase == .grace {
                                    ActivePurchaseTools(store: store, membership: membership)
                                }
                                #if DEBUG
                                if store == nil {
                                    if phase == .paid {
                                        Button("Back to preview") { reset() }
                                            .accessibilityIdentifier("membershipResetPreview")
                                    }
                                    Text("Preview only · No charges").font(.footnote).foregroundStyle(Color.followSupporting)
                                }
                                #endif
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .frame(maxWidth: 580)
                    .frame(maxWidth: .infinity)
                }
            }
            .id(offer)
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("Membership")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if DEBUG
                if store == nil {
                    ToolbarItem(placement: .topBarLeading) { scenarios }
                }
                #endif
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(.followLink)
        .task { await store?.sync(afterExternalChange: true) }
        .onChange(of: membership?.plan) {
            if membership?.plan != nil { offer = nil }
        }
        .onChange(of: store?.membershipDisplay.state == .hidden) { _, missing in if missing { dismiss() } }
    }

    #if DEBUG
    private var scenarios: some View {
        Menu {
            Button("8th capture") { sample.showFree(atLimit: true); offer = .capture }
            Button("Daily handoff") { sample.showFree(atLimit: true); offer = .handoff }
            Button("Email forwarding") { sample.showFree(); offer = .forwarding }
            Button("Trial ending") { sample.showTrial(); offer = nil }
            Button("Day 31") { sample.showFree(); offer = nil }
            Divider()
            Button("Lifetime offer ended") { sample.showFree(); sample.lifetimeAvailable = false; offer = .plans }
            Button("Reset preview") { reset() }
        } label: {
            Label("Preview scenarios", systemImage: "ellipsis.circle")
        }
        .tint(Color(uiColor: .systemGray))
        .accessibilityIdentifier("membershipScenarios")
    }

    private func reset() {
        sample = PhoneMembershipSample()
        offer = .capture
    }
    #endif
}

#if DEBUG
private struct PhoneMembershipSample {
    private(set) var membership = free(atLimit: true)
    private var lastPurchase: FTMembership?
    // Rehearse the final available purchase. Restores never claim another spot.
    var lifetimeAvailable = true

    private static func free(atLimit: Bool) -> FTMembership {
        FTMembership(status: "free", trialEndsAt: Date.now.addingTimeInterval(-3600).ISO8601Format(),
                     freeUsage: .init(aiCapturesThisWeek: .init(used: atLimit ? 7 : 0, limit: 7),
                                      handoffsToday: .init(used: atLimit ? 1 : 0, limit: 1)))
    }

    mutating func showFree(atLimit: Bool = false) { membership = Self.free(atLimit: atLimit) }

    mutating func showTrial() {
        let end = Date.now.addingTimeInterval(60 * 3600)
        membership = FTMembership(status: "trial", trialStartedAt: end.addingTimeInterval(-30 * 86400).ISO8601Format(),
                                  trialEndsAt: end.ISO8601Format(), hasPro: true)
    }

    mutating func confirm(_ action: PreviewAction) throws {
        switch action {
        case .restore:
            guard let lastPurchase else { throw APIError.response(404, "No sample purchase to restore yet.") }
            membership = lastPurchase
        case .purchase(let plan):
            if plan == .lifetime {
                guard lifetimeAvailable else { throw APIError.response(409, "The Lifetime offer has ended.") }
                lifetimeAvailable = false
            }
            let until = plan == .lifetime ? nil : Calendar.current.date(
                byAdding: plan == .annual ? .year : .month, value: 1, to: .now
            )?.ISO8601Format()
            membership = FTMembership(status: "paid", plan: plan.rawValue, paidThrough: until, hasPro: true)
            lastPurchase = membership
        }
    }

    // Device launch check for the requested screen. Never write account data.
    func recordVisibility(_ visible: Bool) {
        #if !targetEnvironment(simulator)
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("--preview-pro-offer") else { return }
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("pro-preview-\(process.processIdentifier)")
        if visible { try? Data("Pro offer visible".utf8).write(to: marker, options: .atomic) }
        else { try? FileManager.default.removeItem(at: marker) }
        #endif
    }
}

#endif

struct PhonePlanChoices: View {
    let plans: [ProPlan]
    let prices: [ProPlan: String]
    let savingsPercent: Int?
    @Binding var selected: ProPlan
    @ScaledMetric(relativeTo: .subheadline) private var minimumWidth: CGFloat = 100

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ForEach(plans) { plan in choice(plan, compact: false) }
            }
            .frame(minWidth: minimumWidth * CGFloat(plans.count) + CGFloat(plans.count - 1) * 8)
            .padding(.top, 10)
            VStack(spacing: 9) {
                ForEach(plans) { plan in choice(plan, compact: true) }
            }
        }
    }

    private func choice(_ plan: ProPlan, compact: Bool) -> some View {
        let active = selected == plan
        return Button { selected = plan } label: {
            Group {
                if compact {
                    HStack(spacing: 8) {
                        indicator(active)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(plan.name).font(.subheadline.weight(.semibold))
                            if plan == .annual { savings }
                        }
                        Spacer(minLength: 2)
                        price(plan, alignment: .trailing)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                } else {
                    VStack(spacing: 10) {
                        HStack(spacing: 4) {
                            indicator(active)
                            Text(plan.name).font(.subheadline.weight(.semibold))
                        }
                        price(plan, alignment: .center)
                    }
                    .padding(.top, 20).padding(.bottom, 14)
                }
            }
            .frame(maxWidth: .infinity)
            .background(active ? Color.followSelectionSurface : Color.primary.opacity(0.025),
                        in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(active ? Color.followSelection : .secondary.opacity(0.35), lineWidth: active ? 2 : 1)
            }
            .overlay(alignment: .top) {
                if plan == .annual && !compact { savings.offset(y: -10) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("membershipPlan-" + plan.rawValue)
    }

    private func indicator(_ selected: Bool) -> some View {
        Image(systemName: selected ? "largecircle.fill.circle" : "circle")
            .font(.subheadline).foregroundStyle(selected ? Color.followSelection : .secondary)
            .accessibilityHidden(true)
    }

    private func price(_ plan: ProPlan, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            Text(verbatim: prices[plan] ?? "—").font(.title3.bold()).monospacedDigit()
            Text(plan.cadence).font(.footnote).foregroundStyle(Color.followSupporting)
        }
    }

    @ViewBuilder private var savings: some View {
        if let savingsPercent {
            AnnualSavingsBadge(percent: savingsPercent)
        }
    }
}
#endif
