// Created by Cory McCabe
// swiftc native/App/PurchasePolicy.swift native/Scripts/verify-purchases.swift -o /tmp/verify-purchases
import Foundation

@main
struct VerifyPurchases {
    static func verifyMembershipDisplay() {
        func check(_ source: MembershipDisplay.Source, _ snapshot: PurchaseEnvironment?,
                   _ state: MembershipDisplay.State, sandbox: Bool = false, failed: Bool = false) {
            let display = MembershipDisplay(source: source, snapshot: snapshot, failed: failed)
            precondition(display.state == state && display.showsSandbox == sandbox)
            precondition(display.needsCheck == [.reconnect, .checking, .failed].contains(state))
        }

        // TestFlight cache during launch, after public install verification, then after sync.
        check(.store(nil), .sandbox, .checking)
        check(.store(.production), .sandbox, .checking)
        check(.store(.production), .sandbox, .failed, failed: true)
        check(.store(.production), .production, .ready)
        check(.store(.production), .production, .ready, failed: true)

        // A TestFlight install can also start with a public plan or no plan yet.
        check(.store(nil), .production, .checking)
        check(.store(nil), .production, .failed, failed: true)
        check(.store(.sandbox), .production, .checking, sandbox: true)
        check(.store(.sandbox), nil, .checking, sandbox: true)
        check(.store(.sandbox), .production, .failed, sandbox: true, failed: true)
        check(.store(.sandbox), .sandbox, .ready, sandbox: true)

        // Disabled rollout, local previews, and a disconnected store.
        check(.store(nil), nil, .hidden)
        check(.store(.production), nil, .hidden)
        check(.local, .production, .ready)
        check(.local, nil, .hidden)
        check(.local, .sandbox, .hidden)
        check(.disconnected, .sandbox, .reconnect, failed: true)
        check(.disconnected, .production, .reconnect)
        check(.disconnected, nil, .hidden)
    }

    static func main() throws {
        verifyMembershipDisplay()
        precondition(PurchaseEnvironment.sandbox.matchesMembership(true))
        precondition(!PurchaseEnvironment.sandbox.matchesMembership(nil))
        precondition(!PurchaseEnvironment.sandbox.matchesMembership(false))
        precondition(!PurchaseEnvironment.production.matchesMembership(true))
        precondition(PurchaseEnvironment.production.matchesMembership(false))
        precondition(PurchaseEnvironment.production.matchesMembership(nil))
        precondition(PurchaseEnvironment(rawValue: "Xcode") == nil)
        let account = UUID()
        let other = UUID()
        let products = ["monthly", "annual", "lifetime"].map { "com.ethos.followthrough.pro." + $0 }
        precondition(ProPlan.allCases.map(\.productID) == products)
        precondition(products.compactMap(ProPlan.product) == ProPlan.allCases)
        precondition(ProPlan.product("com.ethos.followthrough.pro") == nil)
        precondition(ProPlan.savings(monthly: 6.99, annual: 59.99) == 28)
        precondition(ProPlan.savings(monthly: 10, annual: 85.21) == 28)
        precondition(ProPlan.savings(monthly: 10, annual: 90) == 25)
        precondition(ProPlan.savings(monthly: 10, annual: 119.99) == nil)
        precondition(ProPlan.savings(monthly: 1, annual: 12) == nil)
        precondition(ProPlan.savings(monthly: 0, annual: 12) == nil)

        func offer(_ status: String, plan: ProPlan? = nil, token: UUID? = account) -> PurchaseReply {
            PurchaseReply(environment: "Sandbox", status: status, activePlan: plan, appAccountToken: token)
        }
        func choices(_ reply: PurchaseReply) -> [ProPlan] { ProPlan.allCases.filter(reply.canBuy) }
        precondition(choices(offer("available")) == ProPlan.allCases)
        precondition(choices(offer("sold_out")) == [.monthly, .annual])
        precondition(choices(offer("available", token: nil)).isEmpty)
        for plan in ProPlan.allCases { precondition(choices(offer("available", plan: plan)).isEmpty) }
        for status in ["held", "pending", "review", "subscribed", "owned", "reserved", "ready", "unknown"] {
            precondition(choices(offer(status)).isEmpty && !offer(status).accepted)
        }
        for stage in ["reserved", "ready"] {
            precondition(offer(stage).permits(stage, account: account))
            precondition(!offer(stage).permits(stage, account: other))
            precondition(!offer(stage, plan: .monthly).permits(stage, account: account))
        }
        precondition(!offer("reserved").permits("ready", account: account))
        for status in ["recorded", "duplicate", "stale"] { precondition(offer(status).accepted) }
        let unbound = try JSONDecoder().decode(PurchaseReply.self, from: Data(
            #"{"environment":"Sandbox","status":"account_mismatch"}"#.utf8
        ))
        precondition(!unbound.accepted && choices(unbound).isEmpty)
        let key = LifetimeAttempt.key(environment: "Sandbox", account: account)
        precondition(key != LifetimeAttempt.key(environment: "Sandbox", account: other))
        precondition(key != LifetimeAttempt.key(environment: "Production", account: account))
        for stage in [LifetimeAttempt.Stage.held, .starting, .pending, .cancelled] {
            let saved = LifetimeAttempt(id: UUID(), stage: stage)
            let data = try JSONEncoder().encode(saved)
            let restored = try JSONDecoder().decode(LifetimeAttempt.self, from: data)
            precondition(saved == restored)
        }
        print("Membership display, purchase eligibility, product IDs, savings, acknowledgements and Lifetime recovery passed.")
    }
}
