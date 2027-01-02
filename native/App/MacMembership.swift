// Created by Cory McCabe
#if os(macOS)
import SwiftUI

struct MacCaptureLimit: View {
    let allowance: FTMembership.Usage.Allowance
    var onNavy = false
    let showOffer: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("\(allowance.used) of \(allowance.limit) AI captures used. Resets Monday.").font(.callout)
                .foregroundStyle(onNavy ? Color.white.opacity(0.86) : Color.secondary)
            Spacer(minLength: 2)
            Button("See Pro", action: showOffer)
                .buttonStyle(.link).tint(onNavy ? .followLinkOnNavy : .followLink)
                .accessibilityIdentifier("captureSeePro")
        }
    }
}

extension WorkspaceStore {
    var macPurchasePreview: ProOfferPreview? {
        #if DEBUG
        if isMembershipPreview {
            return ProOfferPreview(lifetimeAvailable: workspace?.membership?.foundingLifetimeAvailable) { action in
                try await self.previewMembership(action.scenario)
            }
        }
        #endif
        return nil
    }

    var isMembershipPreview: Bool {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        return isLocalWorkspace && environment["FOLLOWTHROUGH_MEMBERSHIP_PREVIEW"] == "1"
            && environment["FOLLOWTHROUGH_LOCAL_STORAGE"]?.hasPrefix("membership-") == true
        #else
        return false
        #endif
    }
}

struct MacMembershipSheet: View {
    let store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var offer: ProOfferReason?

    init(store: WorkspaceStore, reason: ProOfferReason?) {
        self.store = store
        _offer = State(initialValue: reason)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Membership").font(.headline)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("membershipDone")
                }
                .padding(.vertical, 19)
            ScrollView {
                if store.membershipDisplay.state == .checking {
                    CheckingMembership(store: store) { dismiss() }
                        .padding(.horizontal, 2).padding(.bottom, 10)
                } else if let membership = store.displayedMembership {
                    TimelineView(.everyMinute) { clock in
                        let phase = membership.phase(at: clock.date)
                        let canUpgrade = phase == .free || phase == .trial || phase == .eligible
                        if let offer, canUpgrade {
                            ProOffer(reason: offer, trial: phase == .trial, store: store, preview: store.macPurchasePreview) {
                                self.offer = nil
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 20) {
                                MembershipDetails(membership: membership,
                                    showsSandbox: store.membershipDisplay.showsSandbox, now: clock.date,
                                    forwarding: store.workspace?.integrations?.email?.connected == true,
                                    refresh: { await store.sync(afterExternalChange: true) })
                                if canUpgrade {
                                    HStack {
                                        Button(phase == .free ? "Continue on Free" : "Back to Today") { dismiss() }
                                        Spacer()
                                        Button("See Pro plans") { self.offer = .plans }
                                            .buttonStyle(.borderedProminent).tint(.followActionFill).foregroundStyle(Color.followActionLabel)
                                            .accessibilityIdentifier("membershipSeePro")
                                    }
                                    .controlSize(.large)
                                } else if phase == .paid || phase == .grace {
                                    ActivePurchaseTools(store: store, membership: membership)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.bottom, offer == nil ? 18 : 10)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 22)
        .frame(width: 514)
        .frame(minHeight: 420, idealHeight: store.membershipDisplay.state == .checking || offer != nil ? 562 : 546, maxHeight: 620)
        .tint(.followLink)
        .task { await store.sync(afterExternalChange: true) }
        .onChange(of: store.displayedMembership?.plan) {
            if store.displayedMembership?.plan != nil { offer = nil }
        }
        .onChange(of: store.membershipDisplay.state == .hidden) { _, missing in if missing { dismiss() } }
    }
}

struct MacPlanChoice: View {
    let plan: ProPlan
    let price: String
    let savings: Int?
    @Binding var selected: ProPlan

    var body: some View {
        let active = selected == plan
        Button { selected = plan } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Image(systemName: active ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(active ? Color.followSelection : .secondary)
                    Text(plan.name).font(.body.weight(.semibold))
                }
                Text(verbatim: price).font(.system(size: 19, weight: .semibold)).monospacedDigit()
                Text(plan.cadence).font(.callout).foregroundStyle(Color.followSupporting).lineLimit(1)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(active ? Color.followSelectionSurface : Color.primary.opacity(0.025),
                        in: RoundedRectangle(cornerRadius: 13))
            .overlay {
                RoundedRectangle(cornerRadius: 13).strokeBorder(active ? Color.followSelection : .secondary.opacity(0.35),
                                                               lineWidth: active ? 2 : 1)
            }
            .overlay(alignment: .top) {
                if plan == .annual, let savings {
                    AnnualSavingsBadge(percent: savings).offset(y: -9)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, savings == nil ? 0 : 7)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("membershipPlan-" + plan.rawValue)
    }
}

#if DEBUG
extension WorkspaceStore {
    func previewMembership(_ scenario: String) async throws {
        guard isMembershipPreview else { throw APIError.invalidServer }
        do {
            let _: NativeSession = try await client.send("__fixture/" + scenario)
        } catch let error as APIError where scenario == "lifetime" && error.status == 409 {
            // Another customer claimed the final spot while the sheet was open.
            await sync(afterExternalChange: true)
            throw error
        }
        await sync(afterExternalChange: true)
    }
}

struct MacMembershipPreviewBar: View {
    let store: WorkspaceStore
    let menuBar: MacMenuBarCapture
    @State private var failure: String?
    @State private var pending = false

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 9) {
                Text("Membership preview").font(.callout.weight(.semibold)).foregroundStyle(Color.followSupporting)
                Button("Trial ending") { switchTo("ending") }
                Button("Day 31") { switchTo("free") }
                Button("8th capture") { switchTo("limit") }
                Button("Pro offer") {
                    if store.workspace?.membership?.status == "paid" { store.showMembership = true }
                    else { store.presentProOffer(store.weeklyCapturesUsedUp ? .capture : .plans) }
                }
                Button("Menu bar") { menuBar.showCapture() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(pending || store.workspace == nil || !store.pending.isEmpty)
            if let failure { Text(failure).foregroundStyle(Color.followError) }
        }
        .fixedSize()
    }

    private func switchTo(_ scenario: String) {
        guard !pending else { return }
        failure = nil
        pending = true
        Task {
            defer { pending = false }
            do {
                try await store.previewMembership(scenario)
                store.dismissCaptureFocus()
                store.showToday()
                if scenario == "limit" { menuBar.showCapture() }
            } catch { failure = error.localizedDescription }
        }
    }
}
#endif
#endif
