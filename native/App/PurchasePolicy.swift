// Created by Cory McCabe
import Foundation

// The receipt determines the checkout pool, never the build configuration.
enum PurchaseEnvironment: String, Sendable {
    case production = "Production"
    case sandbox = "Sandbox"

    init(membershipSandbox: Bool?) {
        self = membershipSandbox == true ? .sandbox : .production
    }

    func matchesMembership(_ sandbox: Bool?) -> Bool {
        self == PurchaseEnvironment(membershipSandbox: sandbox)
    }
}

// A saved workspace can survive replacing TestFlight with the public app.
// Only a verified app transaction can authorize sandbox copy.
struct MembershipDisplay {
    enum Source: Equatable { case disconnected, local, store(PurchaseEnvironment?) }
    enum State { case hidden, reconnect, checking, failed, ready }

    let state: State
    let showsSandbox: Bool
    var needsCheck: Bool { state != .hidden && state != .ready }

    init(source: Source, snapshot: PurchaseEnvironment?, failed: Bool) {
        showsSandbox = source == .store(.sandbox)
        if snapshot == nil && !showsSandbox {
            state = .hidden
        } else if source == .disconnected {
            state = .reconnect
        } else if source == .local {
            state = snapshot == .production ? .ready : .hidden
        } else if source == .store(snapshot) {
            state = .ready
        } else {
            state = failed ? .failed : .checking
        }
    }
}

enum ProPlan: String, CaseIterable, Identifiable, Codable, Sendable {
    case monthly, annual, lifetime
    var id: Self { self }
    var productID: String { "com.ethos.followthrough.pro." + rawValue }

    static func product(_ id: String) -> Self? {
        allCases.first { $0.productID == id }
    }

    static func savings(monthly: Decimal, annual: Decimal) -> Int? {
        guard monthly > 0, annual > 0, annual < 12 * monthly else { return nil }
        // A high-precision quotient can overflow NSDecimalNumber.intValue
        // even when the whole percentage is small. Never round savings up.
        var exact = 100 * (12 * monthly - annual) / (12 * monthly)
        var whole = Decimal()
        NSDecimalRound(&whole, &exact, 0, .down)
        let percent = NSDecimalNumber(decimal: whole).intValue
        return (1...99).contains(percent) ? percent : nil
    }
}

struct PurchaseReply: Decodable, Sendable {
    let environment: String
    let status: String
    var activePlan: ProPlan?
    var appAccountToken: UUID?

    var accepted: Bool { ["recorded", "duplicate", "stale"].contains(status) }

    func canBuy(_ plan: ProPlan) -> Bool {
        guard appAccountToken != nil, activePlan == nil else { return false }
        return status == "available" || (status == "sold_out" && plan != .lifetime)
    }

    func permits(_ transition: String, account: UUID) -> Bool {
        status == transition && appAccountToken == account && activePlan == nil
    }
}

// Persist the attempt before changing server state. A lost response from
// begin must never be treated as permission to open a second sheet.
struct LifetimeAttempt: Codable, Equatable {
    enum Stage: String, Codable { case held, starting, pending, cancelled }
    let id: UUID
    var stage: Stage

    static func key(environment: String, account: UUID) -> String {
        "storekit.lifetime." + environment + "." + account.uuidString
    }
}
