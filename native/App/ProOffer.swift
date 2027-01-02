// Created by Cory McCabe
import SwiftUI

enum ProOfferReason {
    case capture, handoff, forwarding, suggestions, plans

    var heading: LocalizedStringKey {
        switch self {
        case .capture: "Keep capturing with AI"
        case .handoff: "Hand off another task"
        case .forwarding: "Turn emails into tasks"
        case .suggestions: "Bring back task suggestions"
        case .plans: "Keep your Pro features"
        }
    }

    var detail: LocalizedStringKey {
        switch self {
        case .capture: "Your free AI captures reset Monday. Basic capture stays available."
        case .handoff: "Your next free handoff is available tomorrow."
        case .forwarding: "Forward an email to add it to your plan."
        case .suggestions: "Get help with tasks you keep moving to another day."
        case .plans: "One membership covers your Mac and iPhone."
        }
    }
}

extension CaptureReceipt {
    var basicTaskSaved: Bool {
        guard case .saved(let tasks) = phase else { return false }
        return tasks.count == 1 && tasks.first?.captureMode == "basic"
    }
}

extension WorkspaceStore {
    var exhaustedCaptureAllowance: FTMembership.Usage.Allowance? {
        guard let membership = displayedMembership, membership.status == "free",
              let usage = membership.freeUsage?.aiCapturesThisWeek, usage.used >= usage.limit else { return nil }
        return usage
    }

    var weeklyCapturesUsedUp: Bool { exhaustedCaptureAllowance != nil }

    func presentProOffer(_ reason: ProOfferReason) {
        guard let membership = workspace?.membership, membership.status == "free" || membership.status == "trial" else { return }
        proOfferReason = reason
        showMembership = true
    }

    // The server recognizes retries of the same task even after the daily limit.
    func isDailyHandoffLimit(_ error: Error) -> Bool {
        guard workspace?.membership?.status == "free", case APIError.response(429, let message) = error else { return false }
        return message.contains("Do This For Me")
    }
}

extension ProPlan {
    var name: LocalizedStringKey {
        switch self {
        case .monthly: "Monthly"
        case .annual: "Annual"
        case .lifetime: "Lifetime"
        }
    }
    #if DEBUG
    var previewPrice: String {
        switch self {
        case .monthly: "$6.99"
        case .annual: "$59.99"
        case .lifetime: "$199"
        }
    }
    #endif
    var cadence: LocalizedStringKey {
        switch self {
        case .monthly: "per month"
        case .annual: "per year"
        case .lifetime: "one time"
        }
    }
    func terms(price: String) -> LocalizedStringKey {
        switch self {
        case .monthly: "Renews at \(price) a month until canceled."
        case .annual: "Renews at \(price) a year until canceled."
        case .lifetime: "One payment of \(price). No recurring charges."
        }
    }
}

#if DEBUG
enum PreviewAction: Identifiable, Hashable {
    case purchase(ProPlan)
    case restore

    var id: Self { self }
    var scenario: String {
        switch self {
        case .purchase(let plan): plan.rawValue
        case .restore: "restore"
        }
    }
}
#endif

struct ProOfferPreview {
    #if DEBUG
    let lifetimeAvailable: Bool?
    let confirm: (PreviewAction) async throws -> Void
    #endif
}

struct AnnualSavingsBadge: View {
    let percent: Int

    var body: some View {
        Text("Save \(percent)%")
            .font(.caption2.bold())
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Color.followSavingsFill, in: Capsule())
    }
}

struct ProOffer: View {
    let reason: ProOfferReason
    let trial: Bool
    let store: WorkspaceStore?
    let preview: ProOfferPreview?
    let back: () -> Void
    #if DEBUG
    @State private var selected = ProPlan.annual
    @State private var review: PreviewAction?
    @State private var previewError: String?
    private var lifetimeAvailable: Bool? { preview?.lifetimeAvailable }
    private var plans: [ProPlan] {
        lifetimeAvailable == true ? ProPlan.allCases : [.monthly, .annual]
    }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            if store?.membershipDisplay.showsSandbox == true { SandboxLabel() }
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    Image("FollowthroughMark").renderingMode(.template).resizable().scaledToFit()
                        .frame(width: 21, height: 21).accessibilityHidden(true)
                    Text("Followthrough Pro").font(.headline)
                }.foregroundStyle(Color.followMint)
                Text(reason == .plans && !trial ? "Get Followthrough Pro" : reason.heading)
                    #if os(macOS)
                    .font(.system(size: 24, weight: .bold))
                    #else
                    .font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                    #endif
                Text(reason.detail).foregroundStyle(.white.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.white)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.followNavy, in: RoundedRectangle(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 10) {
                Label("Unlimited AI task captures", systemImage: "sparkles")
                Label("Unlimited Do This For Me handoffs", systemImage: "arrow.up.forward.square")
                Label("Turn forwarded emails into tasks", systemImage: "envelope")
            }
            .labelStyle(ProBenefitLabelStyle())
            #if os(iOS)
            .font(.subheadline)
            #endif
            #if DEBUG
            if preview != nil {
                #if os(macOS)
                HStack(spacing: 10) {
                    ForEach(plans) { plan in
                        MacPlanChoice(plan: plan, price: plan.previewPrice, savings: 28, selected: $selected)
                    }
                }
                #else
                PhonePlanChoices(plans: plans, prices: Dictionary(uniqueKeysWithValues: plans.map { ($0, $0.previewPrice) }), savingsPercent: 28, selected: $selected)
                #endif
                VStack(spacing: 5) {
                    if lifetimeAvailable == false {
                        Text("The Lifetime offer has ended.")
                            .accessibilityIdentifier("membershipLifetimeSoldOut")
                    }
                    Text(selected.terms(price: selected.previewPrice)).accessibilityIdentifier("membershipBillingTerms")
                }
                .font(.callout).foregroundStyle(Color.followSupporting).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                VStack(spacing: 10) {
                    CheckoutButton(plan: selected) { review = .purchase(selected) }
                    KeepMembershipButton(trial: trial, action: back)
                    Button("Restore Purchases") { review = .restore }
                        .buttonStyle(.borderless).tint(.followLink)
                        .accessibilityIdentifier("membershipRestore")
                    Text("Preview only · No charges").foregroundStyle(Color.followSupporting).font(.footnote)
                }
                .frame(maxWidth: .infinity)
                if let previewError { Text(previewError).foregroundStyle(Color.followError) }
            } else {
                storefront
            }
            #else
            storefront
            #endif
        }
        #if DEBUG
        .onChange(of: lifetimeAvailable) {
            guard lifetimeAvailable != true, selected == .lifetime else { return }
            if review == .purchase(.lifetime) { review = nil }
            selected = .annual
        }
        .sheet(item: $review) { action in
            VStack(spacing: 15) {
                Image("FollowthroughMark").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 37, height: 37).foregroundStyle(Color.followMint).accessibilityHidden(true)
                Text(action == .restore ? "Restore Purchases" : "App Store purchase preview").font(.title2.bold())
                if case .purchase(let plan) = action {
                    Text(plan.name).font(.headline)
                    Text(plan.terms(price: plan.previewPrice))
                } else {
                    Text("Restore the last plan you tried in this preview.")
                }
                Text("Sample workspace only. You won’t be charged.").foregroundStyle(Color.followSupporting)
                HStack(spacing: 14) {
                    Button("Cancel") { review = nil }.keyboardShortcut(.cancelAction)
                    Button(action == .restore ? "Preview restore" : "Preview Pro") {
                        review = nil
                        previewError = nil
                        Task {
                            do {
                                guard let preview else { return }
                                try await preview.confirm(action)
                                back()
                            } catch { previewError = error.localizedDescription }
                        }
                    }.buttonStyle(.borderedProminent).tint(.followActionFill).foregroundStyle(Color.followActionLabel).accessibilityIdentifier("membershipConfirmPreview")
                }
                #if os(iOS)
                .controlSize(.large)
                #endif
            }
            #if os(macOS)
            .padding(26).frame(width: 390)
            #else
            .padding(20)
            .multilineTextAlignment(.center)
            .presentationBackground(.background)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            #endif
        }
        #endif
    }

    @ViewBuilder private var storefront: some View {
        if let store, store.purchaseWorkspace != nil {
            StoreKitCheckout(store: store, trial: trial, back: back)
        } else {
            unavailable
        }
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("App Store purchases aren’t available yet.").foregroundStyle(Color.followSupporting)
            Button("Back to membership", action: back)
        }
    }
}

private struct ProBenefitLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.icon.font(.system(size: 15)).foregroundStyle(Color.followSupporting).frame(width: 21)
            configuration.title
        }
    }
}

struct HandoffLimit: View {
    let showOffer: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("You’ve used your daily handoff. Reopen the same task or try another tomorrow.")
                .font(.callout).foregroundStyle(Color.followSupporting).fixedSize(horizontal: false, vertical: true)
            Button("See Pro plans", action: showOffer)
                #if os(macOS)
                .buttonStyle(.link)
                #endif
                .tint(.followLink)
                .accessibilityIdentifier("handoffSeePro")
        }
    }
}
