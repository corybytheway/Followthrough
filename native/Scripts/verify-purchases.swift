// Created by Cory McCabe
// swiftc native/App/PurchasePolicy.swift native/Scripts/verify-purchases.swift -o /tmp/verify-purchases
import Foundation

@main
struct VerifyPurchases {
    static func main() throws {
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
        print("Purchase eligibility, product IDs, savings, acknowledgements and Lifetime recovery passed.")
    }
}
