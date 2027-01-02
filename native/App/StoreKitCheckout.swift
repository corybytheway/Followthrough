// Created by Cory McCabe
import StoreKit
import SwiftUI

struct SandboxLabel: View {
    var body: some View {
        Label("App Store sandbox · Test purchases only", systemImage: "testtube.2")
            .font(.callout.weight(.semibold)).foregroundStyle(Color.followSupporting)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("storeSandbox")
    }
}

struct CheckingMembership: View {
    let store: WorkspaceStore

    var body: some View {
        let display = store.membershipDisplay
        VStack(alignment: .leading, spacing: 14) {
            if display.state == .reconnect {
                Text("Sign in to see your plan").font(.title2.bold())
                if let message = store.signInError {
                    Text(verbatim: message)
                        .font(.callout).foregroundStyle(Color.followError)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("membershipSignInError")
                }
                Button { store.connect() } label: {
                    Text(store.authorizing ? "Signing in…" : "Sign in")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless).tint(.followLink)
                .frame(maxWidth: .infinity)
                .disabled(store.authorizing || store.syncing)
                .accessibilityIdentifier("membershipReconnect")
            } else {
                if display.showsSandbox { SandboxLabel() }
                if display.state == .failed {
                    Text("Couldn’t check membership").font(.title2.bold())
                } else if display.showsSandbox {
                    Text("Checking your test membership").font(.title2.bold())
                    Text("Your regular membership is unchanged.").foregroundStyle(Color.followSupporting)
                } else {
                    Text("Checking membership…").font(.title2.bold())
                }
                PurchaseStatus(store: store)
                PurchaseTools(store: store)
            }
        }
    }
}

struct ActivePurchaseTools: View {
    let store: WorkspaceStore
    let membership: FTMembership

    var body: some View {
        if store.purchaseWorkspace != nil {
            VStack(spacing: 8) {
                if membership.plan != "lifetime", !store.membershipDisplay.showsSandbox {
                    Link("Manage Subscription", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
                        .accessibilityIdentifier("membershipManage")
                }
                PurchaseStatus(store: store)
                PurchaseTools(store: store)
            }
        }
    }
}

struct StoreKitCheckout: View {
    let store: WorkspaceStore
    let trial: Bool
    let back: () -> Void
    @Environment(\.purchase) private var purchase
    @State private var selected = ProPlan.annual
    private var billing: StorePurchases { store.purchases }

    var body: some View {
        VStack(spacing: 10) {
            if !billing.plans.isEmpty && !billing.awaitingPayment {
                #if os(macOS)
                HStack(spacing: 10) {
                    ForEach(billing.plans) { plan in
                        if let product = billing.products[plan] {
                            MacPlanChoice(plan: plan, price: product.displayPrice, savings: billing.savings, selected: $selected)
                        }
                    }
                }
                .disabled(billing.busy || billing.loading)
                #else
                PhonePlanChoices(plans: billing.plans, prices: billing.products.mapValues(\.displayPrice),
                                 savingsPercent: billing.savings, selected: $selected)
                    .disabled(billing.busy || billing.loading)
                #endif
                if let product = billing.products[selected], billing.plans.contains(selected) {
                    Text(selected.terms(price: product.displayPrice)).font(.callout)
                        .foregroundStyle(Color.followSupporting).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("membershipBillingTerms")
                    CheckoutButton(plan: selected) {
                        let chosen = selected
                        Task {
                            await billing.buy(chosen, store: store) { product, token in
                                try await purchase(product, options: [.appAccountToken(token)])
                            }
                        }
                    }
                    .disabled(billing.busy || billing.loading || billing.needsAttention)
                }
            }
            PurchaseStatus(store: store)
            KeepMembershipButton(trial: trial, action: back)
                .disabled(billing.busy)
            PurchaseTools(store: store)
            HStack(spacing: 20) {
                Link("Terms of Use", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
                Link("Privacy Policy", destination: URL(string: "https://followthrough.link/privacy")!)
            }.font(.footnote)
        }
        .frame(maxWidth: .infinity)
        .tint(.followLink)
        .task { await billing.load(store) }
        .onChange(of: billing.plans, initial: true) { _, plans in
            if !plans.contains(selected) { selected = plans.contains(.annual) ? .annual : plans.first ?? .annual }
        }
    }
}

struct CheckoutButton: View {
    let plan: ProPlan
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(plan == .lifetime ? "Purchase" : "Subscribe").font(.headline)
                .foregroundStyle(enabled ? Color.followActionLabel : Color.secondary)
                .frame(maxWidth: .infinity)
                #if os(macOS)
                // System prominent buttons lose their tint when this sheet
                // resigns key status. Keep the label and fill paired.
                .padding(.vertical, 8)
                .background(enabled ? Color.followActionFill : Color.secondary.opacity(0.16), in: Capsule())
                .contentShape(Capsule())
                #endif
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #else
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        .controlSize(.large).tint(.followActionFill)
        #endif
        .accessibilityIdentifier("membershipPurchase")
    }
}

struct KeepMembershipButton: View {
    let trial: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(trial ? "Keep trial" : "Stay on Free")
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 18)
                .padding(.vertical, 7)
                .background(Color.secondary.opacity(0.16), in: Capsule())
                #if os(iOS)
                .frame(minHeight: 44)
                #endif
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("membershipStayFree")
    }
}

private struct PurchaseStatus: View {
    let store: WorkspaceStore
    private var billing: StorePurchases { store.purchases }
    var body: some View {
        Group {
            if billing.busy || billing.loading {
                ProgressView(billing.busy ? "Checking purchase…" : "Loading plans…")
                    .controlSize(.small)
            } else if let message = billing.message {
                Text(verbatim: message).foregroundStyle(billing.needsAttention ? Color.followError : Color.followSupporting)
            } else if let offer = billing.offer {
                switch offer.status {
                case "held": Text("A Lifetime spot is on hold. Refresh in a few minutes.")
                case "pending": Text("A Lifetime purchase is awaiting confirmation. Please don’t buy again.")
                case "review": Text("Your Lifetime purchase needs review. Contact support before buying again.")
                case "available" where billing.products.count < ProPlan.allCases.count:
                    Text("Some plans aren’t available in this storefront yet.")
                default: EmptyView()
                }
            }
        }
        .font(.callout).foregroundStyle(Color.followSupporting)
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        .accessibilityIdentifier("storePurchaseStatus")
    }
}

struct PurchaseTools: View {
    let store: WorkspaceStore

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 22) { actions }
            VStack(spacing: 4) { actions }
        }
        .frame(maxWidth: .infinity)
        .font(.callout)
        .buttonStyle(.borderless).tint(.followLink)
        .disabled(store.purchases.busy || store.purchases.loading)
    }

    @ViewBuilder private var actions: some View {
        Button {
            Task { await store.purchases.restore(store) }
        } label: {
            toolLabel("Restore Purchases")
        }
        .accessibilityIdentifier("membershipRestore")
        Button {
            Task {
                await store.purchases.reconcile(store)
                await store.sync(afterExternalChange: true)
                if store.membershipDisplay.state == .ready { await store.purchases.load(store) }
            }
        } label: {
            toolLabel(store.membershipDisplay.state == .failed ? "Try again" : "Refresh")
        }
        .accessibilityIdentifier("membershipRefresh")
    }

    private func toolLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            #if os(iOS)
            .frame(minHeight: 44)
            #endif
            .contentShape(Rectangle())
    }
}
