// Created by Cory McCabe
import Foundation
import Observation
import StoreKit

enum StorePurchaseError: LocalizedError {
    case accountChanged, wrongStore, unverified, unavailable, checkoutChanged, pending

    var errorDescription: String? {
        switch self {
        case .accountChanged: "Reconnect the Followthrough account used for this purchase."
        case .wrongStore: "This purchase belongs to a different App Store environment."
        case .unverified: "We couldn’t verify your purchase. Try Restore Purchases before buying again."
        case .unavailable: "We couldn’t load your plans. Check your connection and try again."
        case .checkoutChanged: "The available plans have changed. Check your selection and try again."
        case .pending: "Your purchase is awaiting confirmation. Please don’t buy again."
        }
    }
}

@MainActor @Observable final class StorePurchases {
    private(set) var environment: PurchaseEnvironment?
    var sandbox: Bool { environment == .sandbox }
    @ObservationIgnored private var admission: Task<Void, Error>?
    @ObservationIgnored private var admitted = false

    private(set) var products: [ProPlan: Product] = [:]
    private(set) var offer: PurchaseReply?
    private(set) var loading = false
    private(set) var busy = false
    private(set) var message: String?
    private(set) var needsAttention = false
    private(set) var awaitingPayment = false
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var refreshID = UUID()
    @ObservationIgnored private var delivery: [String: Task<Void, Error>] = [:]
    @ObservationIgnored private var operationID = UUID()
    @ObservationIgnored private var owner: String?

    var savings: Int? {
        guard let monthly = products[.monthly], let annual = products[.annual],
              monthly.priceFormatStyle.currencyCode == annual.priceFormatStyle.currencyCode else { return nil }
        return ProPlan.savings(monthly: monthly.price, annual: annual.price)
    }

    var plans: [ProPlan] {
        ProPlan.allCases.filter { products[$0] != nil && offer?.canBuy($0) == true }
    }

    func reset() {
        refreshID = UUID()
        operationID = UUID()
        owner = nil
        admission?.cancel()
        admission = nil
        environment = nil
        admitted = false
        products = [:]
        offer = nil
        message = nil
        needsAttention = false
        busy = false
        loading = false
        awaitingPayment = false
    }

    private func bind(_ workspace: String) {
        if owner != workspace { reset(); owner = workspace }
    }

    private func report(_ error: Error) {
        needsAttention = true
        message = error.localizedDescription
    }

    private func note(_ text: String?) {
        needsAttention = false
        message = text
    }

    // Start at app launch. An update can arrive while the paywall is closed,
    // before login, on another device, or after Ask to Buy is approved.
    func listen(_ store: WorkspaceStore) {
        guard listener == nil, Bundle.main.bundleIdentifier == "com.ethos.followthrough" else { return }
        listener = Task { [weak self, weak store] in
            for await result in Transaction.updates {
                guard let self, let store else { return }
                await self.processUpdate(result, store: store)
            }
        }
    }

    private func verifiedEnvironment(_ value: AppStore.Environment) throws -> PurchaseEnvironment {
        if value == .sandbox { return .sandbox }
        if value == .production { return .production }
        // Never accept Xcode transactions, local receipts, or unknown stores.
        throw StorePurchaseError.wrongStore
    }

    private func prepare(_ store: WorkspaceStore, workspace: String) async throws {
        guard workspace == store.purchaseWorkspace else { throw StorePurchaseError.accountChanged }
        bind(workspace)
        if admitted { return }
        if let admission { return try await admission.value }
        let task = Task {
            let result = try await AppTransaction.shared
            guard case .verified(let app) = result, app.bundleID == "com.ethos.followthrough",
                  app.appID == nil || app.appID == 6823012880 else { throw StorePurchaseError.unverified }
            let target = try verifiedEnvironment(app.environment)
            try Task.checkCancellation()
            guard owner == workspace, store.purchaseWorkspace == workspace else { throw StorePurchaseError.accountChanged }
            environment = target
            // A verified installation selects the server-side session. Replacing
            // TestFlight with an App Store install must not inherit its plan.
            let reply = try await store.purchaseRequest(target == .sandbox ? "testflight" : "installation",
                workspaceID: workspace, signedAppTransaction: result.jwsRepresentation, verifiedStore: target)
            guard reply.status == "verified" else { throw StorePurchaseError.unverified }
            try Task.checkCancellation()
            guard owner == workspace, store.purchaseWorkspace == workspace else { throw StorePurchaseError.accountChanged }
            admitted = true
        }
        admission = task
        defer { if owner == workspace { admission = nil } }
        try await task.value
    }

    // Cold-start sync and long-running sessions may reach the server before
    // a new signed installation is bound. Share one in-flight proof check.
    func renewInstallation(_ store: WorkspaceStore, workspace: String) async throws {
        guard store.purchaseWorkspace == workspace else { throw StorePurchaseError.accountChanged }
        admitted = false
        try await prepare(store, workspace: workspace)
    }

    func reconcile(_ store: WorkspaceStore) async {
        guard let workspace = store.purchaseWorkspace else { return }
        do {
            let needsSync = !admitted
            try await prepare(store, workspace: workspace)
            if needsSync, owner == workspace { await store.sync(afterExternalChange: true) }
        }
        catch {
            if owner == workspace && !Task.isCancelled { report(error) }
        }
        // A valid unfinished transaction must still be recoverable if fetching
        // the app receipt is temporarily unavailable. Each is verified separately.
        for await result in Transaction.unfinished {
            guard !Task.isCancelled, store.purchaseWorkspace == workspace else { return }
            await processUpdate(result, store: store)
        }
    }

    private func processUpdate(_ result: VerificationResult<Transaction>, store: WorkspaceStore) async {
        guard let workspace = store.purchaseWorkspace,
              ProPlan.product(result.unsafePayloadValue.productID) != nil else { return }
        bind(workspace)
        do {
            try await deliver(result, store: store, workspace: workspace)
            guard owner == workspace else { return }
            if !busy { note(nil) }
        } catch {
            if owner == workspace { report(error) }
        }
    }

    private func attempt(_ token: UUID) -> LifetimeAttempt? {
        guard let environment else { return nil }
        let key = LifetimeAttempt.key(environment: environment.rawValue, account: token)
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(LifetimeAttempt.self, from: data)
    }

    private func save(_ value: LifetimeAttempt?, for token: UUID) {
        guard let environment else { return }
        let key = LifetimeAttempt.key(environment: environment.rawValue, account: token)
        if let value { UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func releaseCancellation(_ attempt: LifetimeAttempt, token: UUID,
                                     store: WorkspaceStore, workspace: String) async throws {
        guard attempt.stage == .cancelled else { return }
        let reply = try await store.purchaseRequest("cancel", workspaceID: workspace, attemptID: attempt.id)
        guard ["cancelled", "unchanged"].contains(reply.status) else { throw StorePurchaseError.pending }
        if self.attempt(token)?.id == attempt.id { save(nil, for: token) }
    }

    private func readOffer(_ store: WorkspaceStore, workspace: String) async throws -> PurchaseReply {
        try await prepare(store, workspace: workspace)
        if store.workspace?.membership == nil || environment?.matchesMembership(store.workspace?.membership?.sandbox) != true {
            await store.sync(afterExternalChange: true)
        }
        guard owner == workspace, let environment, let membership = store.workspace?.membership,
              environment.matchesMembership(membership.sandbox) else { throw StorePurchaseError.unavailable }
        var value = try await store.purchaseRequest("offer", workspaceID: workspace)
        guard let token = value.appAccountToken else { throw StorePurchaseError.unavailable }
        if let prior = attempt(token), prior.stage == .cancelled {
            try await releaseCancellation(prior, token: token, store: store, workspace: workspace)
            value = try await store.purchaseRequest("offer", workspaceID: workspace)
            guard value.appAccountToken == token else { throw StorePurchaseError.accountChanged }
        }
        return value
    }

    func load(_ store: WorkspaceStore) async {
        guard !busy, let workspace = store.purchaseWorkspace else { return }
        bind(workspace)
        let request = UUID()
        refreshID = request
        loading = true
        defer { if refreshID == request { loading = false } }
        do {
            async let catalog = Product.products(for: ProPlan.allCases.map(\.productID))
            let current = try await readOffer(store, workspace: workspace)
            let result = try await catalog
            guard request == refreshID, store.purchaseWorkspace == workspace else { return }
            offer = current
            products = Dictionary(uniqueKeysWithValues: result.compactMap { product -> (ProPlan, Product)? in
                guard let plan = ProPlan.product(product.id) else { return nil }
                if plan == .lifetime {
                    guard product.type == .nonConsumable else { return nil }
                } else {
                    guard product.type == .autoRenewable, let subscription = product.subscription,
                          subscription.subscriptionGroupID == "22780819",
                          subscription.subscriptionPeriod.value == 1,
                          subscription.subscriptionPeriod.unit == (plan == .annual ? .year : .month) else { return nil }
                }
                return (plan, product)
            })
            NativeSyncLog.record("storekit_catalog", count: products.count)
            if current.activePlan != nil {
                awaitingPayment = false
                note(nil)
                if store.workspace?.membership?.plan != current.activePlan?.rawValue {
                    await store.sync(afterExternalChange: true)
                }
            }
            else if products.isEmpty { note("The App Store hasn’t returned any plans yet.") }
            else if !awaitingPayment { note(nil) }
        } catch {
            guard request == refreshID else { return }
            offer = nil
            report(error)
        }
    }

    private func reserve(_ token: UUID, store: WorkspaceStore, workspace: String) async throws -> UUID {
        var checkout = LifetimeAttempt(id: UUID(), stage: .held)
        save(checkout, for: token)
        let held = try await store.purchaseRequest("reserve", workspaceID: workspace, attemptID: checkout.id)
        guard held.permits("reserved", account: token) else { throw StorePurchaseError.checkoutChanged }
        checkout.stage = .starting
        save(checkout, for: token)
        let ready = try await store.purchaseRequest("begin", workspaceID: workspace, attemptID: checkout.id)
        guard ready.permits("ready", account: token) else { throw StorePurchaseError.checkoutChanged }
        checkout.stage = .pending
        save(checkout, for: token)
        return checkout.id
    }

    func buy(_ plan: ProPlan, store: WorkspaceStore,
             present: (Product, UUID) async throws -> Product.PurchaseResult) async {
        guard !busy, !loading, !awaitingPayment, let workspace = store.purchaseWorkspace,
              owner == workspace, let product = products[plan], let expected = offer?.appAccountToken,
              offer?.canBuy(plan) == true else { return }
        let operation = UUID()
        operationID = operation
        busy = true
        note(nil)
        defer { if operation == operationID { busy = false } }
        do {
            guard AppStore.canMakePayments else { throw StorePurchaseError.unavailable }
            let fresh = try await readOffer(store, workspace: workspace)
            offer = fresh
            guard fresh.canBuy(plan), fresh.appAccountToken == expected else { throw StorePurchaseError.checkoutChanged }
            let attemptID = plan == .lifetime ? try await reserve(expected, store: store, workspace: workspace) : nil
            guard workspace == store.purchaseWorkspace, operationID == operation else { throw StorePurchaseError.accountChanged }
            let outcome = try await present(product, expected)
            guard workspace == store.purchaseWorkspace, operationID == operation else { throw StorePurchaseError.accountChanged }
            switch outcome {
            case .userCancelled:
                if let attemptID {
                    let cancelled = LifetimeAttempt(id: attemptID, stage: .cancelled)
                    save(cancelled, for: expected)
                    try await releaseCancellation(cancelled, token: expected, store: store, workspace: workspace)
                }
                note("Purchase cancelled.")
            case .pending:
                awaitingPayment = true
                note("Waiting for Apple’s approval. Your purchase will update automatically.")
            case .success(let result):
                awaitingPayment = true
                try await deliver(result, store: store, workspace: workspace)
                if owner == workspace { note("Purchase verified.") }
            @unknown default:
                throw StorePurchaseError.pending
            }
        } catch {
            guard operationID == operation else { return }
            if let sk = error as? StoreKitError, case .userCancelled = sk {
                if let prior = attempt(expected), plan == .lifetime, prior.stage == .pending {
                    let cancelled = LifetimeAttempt(id: prior.id, stage: .cancelled)
                    save(cancelled, for: expected)
                    try? await releaseCancellation(cancelled, token: expected, store: store, workspace: workspace)
                }
                note("Purchase cancelled.")
            } else { report(error) }
        }
        guard operationID == operation else { return }
        do { offer = try await readOffer(store, workspace: workspace) }
        catch { if operationID == operation { offer = nil; report(error) } }
    }

    func restore(_ store: WorkspaceStore) async {
        guard !busy, let workspace = store.purchaseWorkspace else { return }
        bind(workspace)
        let operation = UUID()
        operationID = operation
        refreshID = UUID()
        loading = false
        busy = true
        note(nil)
        defer { if operation == operationID { busy = false } }
        do {
            try await prepare(store, workspace: workspace)
            // Only explicit user action may present Apple's authentication UI.
            try await AppStore.sync()
            var restored = false
            for await result in Transaction.currentEntitlements {
                guard ProPlan.product(result.unsafePayloadValue.productID) != nil else { continue }
                try await deliver(result, store: store, workspace: workspace, restoring: true)
                restored = true
            }
            let updated = try await readOffer(store, workspace: workspace)
            guard operationID == operation else { return }
            offer = updated
            if updated.activePlan != nil { awaitingPayment = false }
            await store.sync(afterExternalChange: true)
            guard operationID == operation else { return }
            note(restored && updated.activePlan != nil ? "Purchases restored." : "No active purchases found for this Apple Account.")
        } catch { if operationID == operation { report(error) } }
    }

    private func deliver(_ result: VerificationResult<Transaction>, store: WorkspaceStore,
                         workspace: String, restoring: Bool = false) async throws {
        guard case .verified(let transaction) = result else { throw StorePurchaseError.unverified }
        let target = try verifiedEnvironment(transaction.environment)
        guard environment == nil || environment == target,
              transaction.appBundleID == "com.ethos.followthrough",
              let plan = ProPlan.product(transaction.productID) else { throw StorePurchaseError.wrongStore }
        guard store.purchaseWorkspace == workspace else { throw StorePurchaseError.accountChanged }
        // Collapse the same purchase result and listener delivery. A later
        // signed change (such as a refund) must be verified independently.
        let reclaim = restoring && plan == .lifetime
        let key = (reclaim ? "restore:" : "verify:") + workspace + ":" + target.rawValue + ":" + String(transaction.id) + ":" + String(transaction.signedDate.timeIntervalSince1970)
        if let existing = delivery[key] { try await existing.value; return }
        let task = Task {
            var proof: String?
            if reclaim {
                // The server checks both Apple signatures and the common App
                // Transaction ID before reattaching a deleted account's spot.
                let download = try await AppTransaction.shared
                guard case .verified(let app) = download,
                      app.bundleID == "com.ethos.followthrough",
                      try verifiedEnvironment(app.environment) == target else { throw StorePurchaseError.unverified }
                proof = download.jwsRepresentation
            }
            let ack = try await store.purchaseRequest(reclaim ? "restoreLifetime" : "verify", workspaceID: workspace,
                signedTransaction: result.jwsRepresentation, signedAppTransaction: proof, verifiedStore: target)
            guard ack.accepted else { throw StorePurchaseError.unverified }
            await transaction.finish()
            if plan == .lifetime, let token = transaction.appAccountToken {
                UserDefaults.standard.removeObject(forKey: LifetimeAttempt.key(environment: target.rawValue, account: token))
            }
            guard store.purchaseWorkspace == workspace, owner == workspace else { return }
            awaitingPayment = false
            // The server, including its grace and revocation rules, determines
            // access. A delivery acknowledgement alone never unlocks Pro.
            await store.sync(afterExternalChange: true)
            guard store.purchaseWorkspace == workspace, owner == workspace else { return }
            if environment == target { offer = try await readOffer(store, workspace: workspace) }
        }
        delivery[key] = task
        defer { delivery[key] = nil }
        try await task.value
    }
}
