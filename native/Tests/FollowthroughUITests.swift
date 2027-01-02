// Created by Cory McCabe
import XCTest
import UIKit
#if FT_TEST_IOS_27 && canImport(AppIntentsTesting)
import AppIntentsTesting
#endif

@MainActor
final class FollowthroughUITests: XCTestCase {

    // Run serve-ai-assistant-fixture.py --default-assistant perplexity on the
    // platform's loopback port. All destinations stop at paste instructions.
    private func launchAssistantFixture(basecamp: Bool = false) async throws -> String {
        let server = "http://127.0.0.1:4547"
        guard let (data, _) = try? await URLSession.shared.data(from: URL(string: server + "/__fixture/state")!),
              let state = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let initial = state["initialSettings"] as? [String: Any],
              initial["aiAssistant"] as? String == "perplexity" else {
            throw XCTSkip("Start serve-ai-assistant-fixture.py --default-assistant perplexity --port 4547")
        }
        var reset = URLRequest(url: URL(string: server + "/__fixture/reset-chooser")!)
        reset.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: reset)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        if basecamp {
            reset.url = URL(string: server + "/__fixture/basecamp")
            let (_, loaded) = try await URLSession.shared.data(for: reset)
            XCTAssertEqual((loaded as? HTTPURLResponse)?.statusCode, 204)
        }
        var request = URLRequest(url: URL(string: server + "/api/native/session")!)
        request.httpMethod = "POST"
        let (session, _) = try await URLSession.shared.data(for: request)
        app.launchArguments = ["-server", server]
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = session.base64EncodedString()
        app.launchEnvironment["FOLLOWTHROUGH_LOCAL_STORAGE"] = "assistant-\(UUID().uuidString)"
        app.launch()
        return server
    }

    func testBasecampReconnectKeepsExistingConnection() async throws {
        _ = try await launchAssistantFixture(basecamp: true)
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Settings"].firstMatch.waitForExistence(timeout: 15))
        tapTab("Settings")
        let reconnect = app.buttons["basecampReconnect"].firstMatch
        scrollTo(reconnect)
        reconnect.tap()
        XCTAssertTrue(app.staticTexts["Simulated Basecamp sign-in unavailable."].waitForExistence(timeout: 8))
        XCTAssertTrue(reconnect.exists)
        XCTAssertTrue(app.buttons["Disconnect Basecamp"].firstMatch.exists)
    }

    private func openBasecampReview() {
        let row = app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ AND NOT identifier BEGINSWITH 'completeTask_'", "Add a legend to the turbulence map"
        )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let open = app.buttons["sendToBasecamp"]
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        open.tap()
    }

    func testBasecampMovedTableRequiresNewReview() async throws {
        let server = try await launchAssistantFixture(basecamp: true)
        defer { app.terminate() }
        var move = URLRequest(url: URL(string: server + "/__fixture/basecamp-move")!)
        move.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: move)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        openBasecampReview()
        let retry = app.buttons["Try again"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 8))
        let confirm = app.buttons["basecampConfirm"]
        XCTAssertTrue(confirm.exists)
        XCTAssertFalse(confirm.isEnabled)
        retry.tap()
        XCTAssertTrue(app.staticTexts["Design · iOS App"].waitForExistence(timeout: 8))
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertFalse(app.buttons["openInBasecamp"].exists)
    }

    func testBasecampCardReviewAndCompletion() async throws {
        let server = try await launchAssistantFixture(basecamp: true)
        defer { app.terminate() }
        openBasecampReview()
        let confirm = app.buttons["basecampConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(confirm.label, "Create")
        XCTAssertFalse(app.buttons["Existing card"].exists)
        XCTAssertFalse(app.buttons["basecampReview"].exists)
        XCTAssertTrue(app.staticTexts["New cards go to Triage."].exists)
        XCTAssertTrue(app.staticTexts["Checkmarks sync both ways with Basecamp."].exists)
        for stepID in ["color", "again"] {
            XCTAssertEqual(app.staticTexts["basecampStep-" + stepID].label, "Confirm the color labels")
        }
        record("Basecamp new card")
        confirm.tap()
        XCTAssertTrue(app.buttons["openInBasecamp"].waitForExistence(timeout: 8))
        XCTAssertFalse(confirm.exists)
        XCTAssertFalse(app.buttons["Check completion"].exists)
        record("Basecamp linked task")
        var done = URLRequest(url: URL(string: server + "/__fixture/basecamp-done")!)
        done.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: done)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        XCTAssertTrue(app.buttons["Reopen task"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["sendToBasecamp"].exists)
        record("Basecamp completed task")
    }

    func testPhoneProPaywall() {
        app.launchArguments.append("--preview-pro-offer")
        app.launchEnvironment["FOLLOWTHROUGH_LOCAL_STORAGE"] = "offer-" + UUID().uuidString
        app.launch()
        defer { app.terminate() }

        func tap(_ name: String) {
            let button = app.buttons[name].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 7), name + " " + app.debugDescription)
            if !button.isHittable { app.swipeUp() }
            button.tap()
        }

        let annual = app.buttons["membershipPlan-annual"].firstMatch
        let lifetime = app.buttons["membershipPlan-lifetime"].firstMatch
        XCTAssertTrue(annual.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(annual.isSelected)
        XCTAssertTrue(app.staticTexts["Unlimited AI task captures"].exists)
        XCTAssertTrue(lifetime.label.contains("$199"))
        XCTAssertFalse(lifetime.label.contains("100"))
        XCTAssertTrue(app.staticTexts["Renews at $59.99 a year until canceled."].exists)
        XCTAssertEqual(app.buttons["membershipPurchase"].firstMatch.label, "Subscribe")
        record("iPhone Pro annual")
        tap("membershipPlan-monthly")
        XCTAssertTrue(app.staticTexts["Renews at $6.99 a month until canceled."].exists)
        XCTAssertEqual(app.buttons["membershipPurchase"].firstMatch.label, "Subscribe")
        tap("membershipPlan-lifetime")
        XCTAssertTrue(app.staticTexts["One payment of $199. No recurring charges."].exists)
        XCTAssertEqual(app.buttons["membershipPurchase"].firstMatch.label, "Purchase")
        record("iPhone Pro lifetime")
        tap("membershipPurchase")
        XCTAssertTrue(app.buttons["membershipConfirmPreview"].waitForExistence(timeout: 5))
        record("iPhone Pro confirmation")
        tap("membershipConfirmPreview")
        XCTAssertTrue(app.staticTexts["Lifetime Pro"].waitForExistence(timeout: 5))
        tap("membershipScenarios")
        tap("Day 31")
        XCTAssertTrue(app.staticTexts["0 of 7"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Lock Screen"].exists)
        XCTAssertTrue(app.staticTexts["Control Center"].exists)
        tap("membershipSeePro")
        XCTAssertTrue(app.staticTexts["The Lifetime offer has ended."].waitForExistence(timeout: 5))
        XCTAssertFalse(lifetime.exists)
        tap("membershipRestore")
        XCTAssertTrue(app.staticTexts["Restore the last plan you tried in this preview."].waitForExistence(timeout: 5))
        tap("membershipConfirmPreview")
        XCTAssertTrue(app.staticTexts["Lifetime Pro"].waitForExistence(timeout: 5))
        tap("membershipResetPreview")
        tap("membershipStayFree")
        XCTAssertTrue(app.staticTexts["7 of 7"].waitForExistence(timeout: 5))
    }

    func testEmailForwardingOnTrialAndFree() async throws {
        let server = "http://127.0.0.1:4571"
        func launch(_ mode: String) async throws {
            guard let (data, _) = try? await URLSession.shared.data(from: URL(string: server + "/__fixture/" + mode)!),
                  let session = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  session["ownerId"] as? String == "membership-sample" else {
                throw XCTSkip("Start native/Scripts/serve-membership-fixture.py")
            }
            app.launchArguments = ["-server", server]
            app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = data.base64EncodedString()
            app.launchEnvironment["FOLLOWTHROUGH_LOCAL_STORAGE"] = "forwarding-" + UUID().uuidString
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 15))
            tapTab("Settings")
            let link = app.buttons["emailForwardingSettings"]
            XCTAssertTrue(link.waitForExistence(timeout: 6))
            link.tap()
        }
        defer { app.terminate() }
        try await launch("trial")
        let enable = app.buttons["enableVerifiedSender"].firstMatch
        XCTAssertTrue(enable.waitForExistence(timeout: 6))
        let address = app.descendants(matching: .any)["forwardingAddress"].firstMatch
        XCTAssertEqual(address.label, "tasks@followthrough.link")
        record("Forwarding setup")
        enable.tap()
        let copy = app.buttons["Copy address"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["user@example.com"].exists)
        XCTAssertEqual(address.label, "tasks@followthrough.link")
        record("Forwarding ready")
        copy.tap()
        XCTAssertTrue(app.buttons["Address copied"].waitForExistence(timeout: 4))
        app.terminate()
        try await launch("limit")
        XCTAssertTrue(copy.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["user@example.com"].exists)
        XCTAssertFalse(app.buttons["Send verification code"].exists)
        XCTAssertEqual(address.label, "tasks@followthrough.link")
        record("Forwarding paused")
    }

    func testAccountPrivacy() async throws {
        let server = "http://127.0.0.1:4579"
        func fixture(_ path: String) async throws -> Data {
            let (data, _) = try await URLSession.shared.data(from: URL(string: server + "/__fixture/" + path)!)
            return data
        }
        guard let data = try? await fixture("privacy"),
              let session = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              session["ownerId"] as? String == "privacy-sample" else {
            throw XCTSkip("Start native/Scripts/serve-privacy-fixture.py")
        }
        app.launchArguments = ["-server", server]
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = data.base64EncodedString()
        app.launchEnvironment["FOLLOWTHROUGH_LOCAL_STORAGE"] = "privacy-" + UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Settings")).firstMatch.waitForExistence(timeout: 12))
        XCTAssertFalse(app.staticTexts["Plan with AI?"].exists)
        tapTab("Settings")
        let link = app.buttons["deleteAccountSettings"]
        scrollTo(link)
        link.tap()
        let confirm = app.buttons["confirmDeleteAccount"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertFalse(confirm.isEnabled)
        record("Delete Account")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        let canceled = try await fixture("state")
        XCTAssertEqual((try JSONSerialization.jsonObject(with: canceled) as? [String: Any])?["deletes"] as? Int, 0)
        link.tap()
        let field = app.textFields["deleteConfirmation"]
        field.tap()
        field.typeText("DELETE")
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Try deleting again."].waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Access Followthrough"].waitForExistence(timeout: 8))
    }

    func testMembershipAndTrialExpiry() async throws {
        let server = "http://127.0.0.1:4571"
        func verifyDateOnly() {
            let billingClaim = NSPredicate(format: "label CONTAINS[c] 'charged' OR label CONTAINS[c] 'automatic renewal'")
            XCTAssertFalse(app.staticTexts.matching(billingClaim).firstMatch.exists)
        }
        func launch(_ mode: String) async throws {
            guard let (data, _) = try? await URLSession.shared.data(from: URL(string: server + "/__fixture/" + mode)!),
                  let session = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  session["ownerId"] as? String == "membership-sample" else {
                throw XCTSkip("Start native/Scripts/serve-membership-fixture.py")
            }
            app.launchArguments = ["-server", server]
            app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = data.base64EncodedString()
            app.launchEnvironment["FOLLOWTHROUGH_LOCAL_STORAGE"] = "membership-" + UUID().uuidString
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 15))
        }
        try await launch("trial")
        defer { app.terminate() }
        tapTab("Settings")
        let link = app.buttons["membershipSettings"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        XCTAssertTrue(app.staticTexts["7 days of Pro left"].waitForExistence(timeout: 5))
        verifyDateOnly()
        record("Membership trial")
        app.terminate()
        try await launch("expire")
        let notice = app.buttons["membershipNotice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 6))
        notice.tap()
        XCTAssertTrue(app.staticTexts["Final day of Pro"].waitForExistence(timeout: 5))
        verifyDateOnly()
        record("Membership countdown")
        // No revision bump, manual refresh or app relaunch at the boundary.
        XCTAssertTrue(app.staticTexts["Free plan"].waitForExistence(timeout: 20))
        verifyDateOnly()
        XCTAssertTrue(app.staticTexts["AI captures this week"].exists)
        XCTAssertTrue(app.staticTexts["0 of 7"].exists)
        XCTAssertTrue(app.staticTexts["Resets Monday. One prompt can create several tasks."].exists)
        XCTAssertTrue(app.staticTexts["Do This For Me"].exists)
        XCTAssertTrue(app.staticTexts["Email forwarding"].exists)
        record("Membership free")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 4))
        record("Membership day 31")
        app.buttons["Dismiss membership reminder"].tap()
        XCTAssertFalse(notice.exists)
        app.terminate()
        try await launch("limit")
        tapTab("Settings")
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        XCTAssertTrue(app.staticTexts["7 of 7"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Basic capture stays available. AI resets Monday."].exists)
        XCTAssertTrue(app.staticTexts["0 of 1"].exists)
        record("Membership weekly limit")
    }

    func testTaskListAndOpenDetailsReceiveRemoteChanges() async throws {
        let server = try await launchAssistantFixture()
        defer { app.terminate() }
        func row(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(
                format: "label CONTAINS %@ AND NOT identifier BEGINSWITH 'completeTask_'", title
            )).firstMatch
        }
        func renameOnMac(_ name: String) async throws {
            let url = try XCTUnwrap(URL(string: server + "/api/native/workspace"))
            let (data, _) = try await URLSession.shared.data(from: url)
            let workspace = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let task = try XCTUnwrap((workspace["tasks"] as? [[String: Any]])?.first)
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "action": "update_task", "id": try XCTUnwrap(task["id"] as? String),
                "task": ["title": name, "expectedUpdatedAt": try XCTUnwrap(task["updatedAt"] as? String)]
            ])
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }
        XCTAssertTrue(row("Preview assistant routing only").waitForExistence(timeout: 15))
        try await renameOnMac("Updated on Mac")
        let updated = row("Updated on Mac")
        XCTAssertTrue(updated.waitForExistence(timeout: 4))
        updated.tap()
        let title = app.textFields["taskTitle"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        try await renameOnMac("Updated again on Mac")
        let received = NSPredicate { _, _ in title.value as? String == "Updated again on Mac" }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: received, evaluatedWith: nil)], timeout: 4), .completed)
        XCTAssertTrue(app.buttons["taskHandoff"].isEnabled)

        // Lose the notification connection. A snapshot must still arrive automatically.
        var fail = URLRequest(url: try XCTUnwrap(URL(string: server + "/__fixture/fail-wait")))
        fail.httpMethod = "POST"
        _ = try await URLSession.shared.data(for: fail)
        try await renameOnMac("Last notification")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate { _, _ in
            title.value as? String == "Last notification"
        }, evaluatedWith: nil)], timeout: 10), .completed)
        try await renameOnMac("After the connection dropped")
        let recovered = NSPredicate { _, _ in title.value as? String == "After the connection dropped" }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: recovered, evaluatedWith: nil)], timeout: 10), .completed)
    }

    func testTaskDetailsAutosaveOfflineAndReopen() async throws {
        let server = try await launchAssistantFixture()
        defer { app.terminate() }
        func setOffline(_ offline: Bool) async throws {
            var request = URLRequest(url: URL(string: server + "/__fixture/" + (offline ? "offline" : "online"))!)
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func serverTask() async throws -> [String: Any] {
            let (data, _) = try await URLSession.shared.data(from: URL(string: server + "/api/native/workspace")!)
            let workspace = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap((workspace["tasks"] as? [[String: Any]])?.first)
        }
        let title = app.textFields["taskTitle"].firstMatch
        let close = app.buttons["closeTask"]
        func open(_ name: String) {
            let row = app.buttons.matching(NSPredicate(
                format: "label CONTAINS %@ AND NOT identifier BEGINSWITH 'completeTask_'", name
            )).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 12))
            row.tap()
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            XCTAssertEqual(title.value as? String, name)
        }
        let initial = try await serverTask()
        let original = try XCTUnwrap(initial["title"] as? String)
        open(original)
        XCTAssertFalse(app.buttons["saveTask"].exists)
        try await setOffline(true)
        title.tap()
        title.typeText(" offline")
        let edited = try XCTUnwrap(title.value as? String).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(edited.contains("offline"))
        XCTAssertTrue(app.descendants(matching: .any)["taskSaveProblem"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["taskHandoff"].isEnabled)
        let unchanged = try await serverTask()
        XCTAssertEqual(unchanged["updatedAt"] as? String, initial["updatedAt"] as? String)
        close.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        open(edited)
        try await setOffline(false)
        title.tap()
        title.typeText(" again")
        let latest = try XCTUnwrap(title.value as? String).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(latest.contains("again"))
        XCTAssertTrue(app.buttons["taskHandoff"].wait(for: \.isEnabled, toEqual: true, timeout: 8))
        let synced = try await serverTask()
        XCTAssertEqual(synced["title"] as? String, latest)
        XCTAssertEqual(synced["source"] as? String, initial["source"] as? String)
        XCTAssertTrue(title.exists, "The queued edits must sync while the sheet stays open.")
        close.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        open(latest)

        let scroll = app.scrollViews["taskEditorScroll"]
        let step = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Inspect the unsent draft")).firstMatch
        for _ in 0..<5 where !step.isHittable { scroll.swipeUp() }
        XCTAssertTrue(step.isHittable)
        step.tap()
        let notes = app.descendants(matching: .any)["taskNotes"].firstMatch
        for _ in 0..<5 where !notes.isHittable { scroll.swipeUp() }
        notes.tap()
        notes.typeText("Revised notes ")
        close.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        open(latest)
        XCTAssertTrue(app.buttons["taskHandoff"].wait(for: \.isEnabled, toEqual: true, timeout: 8))
        let details = try await serverTask()
        let steps = try XCTUnwrap(details["steps"] as? [[String: Any]])
        XCTAssertEqual(steps.compactMap { $0["done"] as? Bool }, [true, true])
        XCTAssertTrue((details["notes"] as? String)?.contains("Revised notes") == true)
        XCTAssertEqual(details["title"] as? String, latest)
        // On an unfolded Duo a swipe confined to the navigation bar can
        // stop short of the sheet's dismissal threshold.
        let bar = app.navigationBars["Task details"]
        let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
        start.press(forDuration: 0.08, thenDragTo: end)
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
    }

    func testAskEveryTimeAssistant() async throws {
        let server = try await launchAssistantFixture()
        defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))
        func setAsk(_ enabled: Bool) {
            tapTab("Settings")
            let toggle = app.switches["askForAssistant"].firstMatch
            scrollTo(toggle)
            let value = enabled ? "1" : "0"
            if toggle.value as? String != value {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            }
            XCTAssertEqual(toggle.value as? String, value)
            tapTab("Today")
            let task = app.buttons.matching(NSPredicate(
                format: "label CONTAINS %@ AND NOT identifier BEGINSWITH 'completeTask_'",
                "Preview assistant routing only"
            )).firstMatch
            XCTAssertTrue(task.waitForExistence(timeout: 8), app.debugDescription)
            task.tap()
        }
        let action = app.buttons["taskHandoff"]
        func checkDraftBeforeHandoff() {
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            let title = app.textFields["taskTitle"].firstMatch
            title.tap()
            title.typeText("1")
            XCTAssertTrue(action.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            title.typeText(XCUIKeyboardKey.delete.rawValue)
            XCTAssertTrue(action.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            XCTAssertEqual(title.value as? String, "Preview assistant routing only")
            XCTAssertTrue(action.isEnabled)
        }
        setAsk(true)
        checkDraftBeforeHandoff()
        action.tap()
        let gemini = app.buttons["chooseAssistant-gemini"].firstMatch
        XCTAssertTrue(gemini.waitForExistence(timeout: 4), app.debugDescription)
        let chooser = app.sheets["Choose an assistant"].firstMatch
        XCTAssertTrue(chooser.waitForExistence(timeout: 4))
        for id in ["chatgpt", "claude", "gemini", "gemini_ai_studio", "grok", "perplexity", "copilot"] {
            XCTAssertTrue(chooser.buttons["chooseAssistant-\(id)"].firstMatch.exists)
        }
        record("Assistant dialog after editing")
        let cancel = chooser.buttons["Cancel"].firstMatch
        if cancel.exists && cancel.isHittable {
            cancel.tap()
        } else {
            // Duo can expose offscreen dismissal regions. Tap halfway across the
            // wider gap beside the dialog, clear of the keyboard and screen edge.
            let window = app.windows.firstMatch
            let bounds = window.frame
            let dialog = chooser.frame
            let x = dialog.midX < bounds.midX
                ? (dialog.maxX + bounds.maxX) / 2
                : (bounds.minX + dialog.minX) / 2
            window.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: x - bounds.minX, dy: dialog.midY - bounds.minY)).tap()
        }
        XCTAssertTrue(chooser.waitForNonExistence(timeout: 4))
        XCTAssertTrue(action.isEnabled)

        let open = app.buttons["handoffOpen"]
        func checkChoice(_ button: XCUIElement, name: String) {
            action.tap()
            XCTAssertTrue(chooser.waitForExistence(timeout: 4))
            XCTAssertTrue(button.waitForExistence(timeout: 4))
            // Offscreen choices are in the accessibility tree even when clipped.
            for _ in 0..<3 {
                if button.isHittable && chooser.frame.contains(button.frame) { break }
                let start = chooser.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                let end = chooser.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                start.press(forDuration: 0.07, thenDragTo: end)
            }
            XCTAssertTrue(button.isHittable && chooser.frame.contains(button.frame), "\(name) must be reachable in the dialog.")
            button.tap()
            XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(open.label, "Open \(name)")
            app.buttons["handoffCancel"].tap()
            XCTAssertTrue(open.waitForNonExistence(timeout: 4))
        }
        checkChoice(chooser.buttons["chooseAssistant-copilot"].firstMatch, name: "Copilot")
        checkChoice(gemini, name: "Gemini")
        app.buttons["closeTask"].tap()
        setAsk(false)
        checkDraftBeforeHandoff()
        action.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(open.label, "Open Perplexity")
        XCTAssertFalse(gemini.exists)
        app.buttons["handoffCancel"].tap()

        // Another device switches the preference off while this chooser is open.
        XCTAssertTrue(open.waitForNonExistence(timeout: 4))
        app.buttons["closeTask"].tap()
        setAsk(true)
        action.tap()
        XCTAssertTrue(gemini.waitForExistence(timeout: 4))
        record("Assistant confirmation dialog")
        var remote = URLRequest(url: URL(string: server + "/api/native/workspace")!)
        remote.httpMethod = "POST"
        remote.setValue("application/json", forHTTPHeaderField: "Content-Type")
        remote.httpBody = Data(#"{"action":"update_settings","settings":{"askForAssistant":false}}"#.utf8)
        let (_, response) = try await URLSession.shared.data(for: remote)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        gemini.tap()
        XCTAssertTrue(app.staticTexts["Assistant settings changed. Try again."].waitForExistence(timeout: 5))
        XCTAssertFalse(open.exists)
        action.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(open.label, "Open Perplexity")
        XCTAssertFalse(gemini.exists)
        app.buttons["handoffCancel"].tap()
    }

    private let app = XCUIApplication(bundleIdentifier: "dev.ethosapps.followthrough.local")

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchArguments = ["-server", "http://localhost:4318"]
    }

    private func record(_ name: String, application: XCUIApplication? = nil) {
        let application = application ?? app
        let captured = application.screenshot()
        let screenshot = XCTAttachment(screenshot: captured)
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let description = application.debugDescription
        let hierarchy = XCTAttachment(string: description)
        hierarchy.name = name + " hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        // Keep independent evidence if Xcode stalls while finalizing xcresult.
        let directory = URL(fileURLWithPath: "/tmp/followthrough-xctest-evidence")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let filename = name.replacingOccurrences(of: "/", with: "-")
        try? captured.pngRepresentation.write(to: directory.appendingPathComponent(filename + ".png"))
        try? description.write(to: directory.appendingPathComponent(filename + ".txt"), atomically: true, encoding: .utf8)
    }

    private func launchAuthenticated() throws {
        let native = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        if let session = try? Data(contentsOf: native.appendingPathComponent("local-session-ios.json")) {
            app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = session.base64EncodedString()
        } else {
            // Dedicated simulators may already hold their authenticated
            // loopback session in Keychain without an exported fixture.
            app.launchEnvironment.removeValue(forKey: "FOLLOWTHROUGH_SESSION")
        }
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20), "The local test session must open the workspace.")
        record("01 Today")
    }

    private func tapTab(_ name: String) {
        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ AND (elementType == %d OR elementType == %d)", name, XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.radioButton.rawValue)).firstMatch
        XCTAssertTrue(tab.exists)
        tab.tap()
        record("Tab " + name)
    }

    private func scrollTo(_ element: XCUIElement, maxSwipes: Int = 10) {
        func fullyVisible() -> Bool {
            guard element.exists, element.isHittable else { return false }
            let frame = element.frame
            let bounds = app.frame
            guard frame.minY >= bounds.minY + 120, frame.maxY <= bounds.maxY - 48 else { return false }
            // The floating New Task button can sit beside a fully visible row on Duo.
            let capture = app.buttons["newTask"]
            return !capture.exists || !capture.isHittable || !frame.intersects(capture.frame.insetBy(dx: -8, dy: -8))
        }
        for index in 0..<maxSwipes {
            if fullyVisible() { return }
            app.swipeUp()
            record("Scroll \(index + 1)")
        }
        XCTAssertTrue(fullyVisible(), "Expected content must be fully visible after scrolling.")
    }

    private func launchTabReselectionFixture() throws {
        // The isolated read-only fixture supplies enough rows on every page
        // without changing the user's schedule, settings, or saved sessions.
        let fixtureURL = URL(fileURLWithPath: "/tmp/followthrough-tab-reselection-ios-fixture.json")
        guard let data = try? Data(contentsOf: fixtureURL),
              let fixture = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let server = fixture["server"] as? String,
              ["127.0.0.1", "localhost"].contains(URL(string: server)?.host ?? ""),
              let session = fixture["session"] as? [String: Any] else {
            throw XCTSkip("Requires the isolated read-only tab reselection fixture.")
        }
        app.launchArguments = ["-server", server]
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = try JSONSerialization.data(withJSONObject: session).base64EncodedString()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))
        record("Tab reselection Today initial")
    }

    private func tabContentIsVisible(_ element: XCUIElement) -> Bool {
        guard element.exists && element.isHittable else { return false }
        let frame = element.frame
        return frame.maxY > 140 && frame.minY < app.buttons["newTask"].frame.minY
    }

    private func waitForTabContent(_ element: XCUIElement) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.tabContentIsVisible(element) }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed)
    }

    // Use a dedicated simulator and serve-menu-bar-capture-fixture.py --port 4318.
    // The default loopback server lets system launches restore the test session.
    private func prepareCaptureLaunch() async throws {
        let server = "http://127.0.0.1:4318"
        let url = try XCTUnwrap(URL(string: server + "/__fixture/state"))
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let state = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let workspace = state["workspace"] as? [String: Any],
              let tasks = workspace["tasks"] as? [[String: Any]],
              tasks.first?["id"] as? String == "menu-bar-original" else {
            throw XCTSkip("Start serve-menu-bar-capture-fixture.py --port 4318 on a dedicated simulator.")
        }
        var request = URLRequest(url: try XCTUnwrap(URL(string: server + "/api/native/session")))
        request.httpMethod = "POST"
        let (session, _) = try await URLSession.shared.data(for: request)
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = session.base64EncodedString()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))
        let original = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Original menu bar task")).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 10))
    }

    @discardableResult
    private func switchAwayFromCapture() -> XCUIApplication {
        let otherApp = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        otherApp.activate()
        XCTAssertTrue(otherApp.wait(for: .runningForeground, timeout: 15))
        // A fast intent can finish before iOS has finished switching apps.
        let background = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.state == .runningBackground || self.app.state == .runningBackgroundSuspended
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [background], timeout: 10), .completed)
        return otherApp
    }

    private func captureFixtureState() async throws -> [String: Any] {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:4318/__fixture/state"))
        let (data, _) = try await URLSession.shared.data(from: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func setCaptureFixtureMode(_ mode: String) async throws {
        var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:4318/__fixture/mode")))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["mode": mode])
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    private func savedCaptureTasks() async throws -> [[String: Any]] {
        let state = try await captureFixtureState()
        let workspace = try XCTUnwrap(state["workspace"] as? [String: Any])
        return try XCTUnwrap(workspace["tasks"] as? [[String: Any]])
    }

    private func assertCaptureCount(_ expected: Int, for marker: String) async throws {
        let state = try await captureFixtureState()
        let attempts = try XCTUnwrap(state["attempts"] as? [[String: Any]])
        XCTAssertEqual(attempts.filter { $0["source"] as? String == marker }.count, expected)
    }

    private func openQuickCaptureGuide() -> XCUIElement {
        tapTab("Settings")
        let guide = app.buttons["quickCaptureSettings"].firstMatch
        // A full swipe can send the row underneath the navigation bar.
        for _ in 0..<4 {
            if guide.exists, guide.isHittable, guide.frame.maxY < app.frame.maxY - 110 { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertFalse(app.buttons["allowCaptureNotifications"].exists)
        XCTAssertTrue(guide.isHittable)
        guide.tap()
        let picker = app.segmentedControls["quickCaptureSource"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        return picker
    }

    func testQuickCaptureGuide() async throws {
        try await prepareCaptureLaunch()
        defer { app.terminate() }
        let picker = openQuickCaptureGuide()
        let next = app.buttons["quickCaptureNext"]
        let previous = app.buttons["quickCapturePrevious"]
        let sources = [
            ("Control Center", ["Add a control", "Pick Run Shortcut", "Set the shortcut", "Try it from another app"]),
            ("Lock Screen", ["Customize the Lock Screen", "Pick Run Shortcut", "Set the shortcut", "Try it from the Lock Screen"]),
            ("Back Tap", ["Add the shortcut", "Find Back Tap", "Choose a gesture", "Try Back Tap"])
        ]
        for (source, titles) in sources {
            if source == "Back Tap", UIDevice.current.userInterfaceIdiom != .phone { continue }
            picker.buttons[source].tap()
            XCTAssertFalse(app.buttons["Why does Followthrough open?"].exists)
            XCTAssertEqual(app.buttons.matching(identifier: "addCaptureShortcut").count, source == "Back Tap" ? 1 : 0)
            let first = app.buttons["quickCaptureStep1"]
            XCTAssertTrue(first.waitForExistence(timeout: 5))
            XCTAssertTrue(first.label.contains(titles[0]))
            XCTAssertLessThanOrEqual(app.buttons["quickCapturePreview"].frame.maxY, first.frame.minY)
            record("Quick Capture \(source)")
            first.tap()
            for (index, title) in titles.enumerated() {
                XCTAssertTrue(app.staticTexts[title].wait(for: \.isHittable, toEqual: true, timeout: 5))
                XCTAssertTrue(app.staticTexts["Step \(index + 1) of 4"].isHittable)
                XCTAssertEqual(next.label, index == 3 ? "Done" : "Next")
                if index == 0 {
                    XCTAssertEqual(app.buttons.matching(identifier: "addCaptureShortcut").count, source == "Back Tap" ? 1 : 0)
                }
                record("Guide \(source) \(index + 1)")
                if index == 1 {
                    app.swipeRight()
                    XCTAssertTrue(app.staticTexts[titles[0]].wait(for: \.isHittable, toEqual: true, timeout: 5))
                    XCTAssertFalse(previous.exists)
                    next.tap()
                    XCTAssertTrue(app.staticTexts[title].wait(for: \.isHittable, toEqual: true, timeout: 5))
                    previous.tap()
                    XCTAssertTrue(app.staticTexts[titles[0]].wait(for: \.isHittable, toEqual: true, timeout: 5))
                    app.swipeLeft()
                    XCTAssertTrue(app.staticTexts[title].wait(for: \.isHittable, toEqual: true, timeout: 5))
                }
                if index == 0 || index == 2 {
                    app.swipeLeft()
                } else {
                    next.tap()
                }
            }
            XCTAssertTrue(picker.waitForExistence(timeout: 5))
            XCTAssertTrue(picker.buttons[source].isSelected)
        }
        app.buttons["quickCaptureStep3"].tap()
        XCTAssertTrue(app.staticTexts["Step 3 of 4"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        next.tap()
        XCTAssertTrue(app.staticTexts["Step 4 of 4"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.swipeRight()
        XCTAssertEqual(next.label, "Next")
        XCTAssertTrue(app.staticTexts["Step 3 of 4"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        // Duo puts the system back button in the side toolbar.
        let back = app.buttons["BackButton"].firstMatch
        back.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        app.buttons["quickCapturePreview"].tap()
        XCTAssertTrue(app.staticTexts["Step 4 of 4"].waitForExistence(timeout: 5))
        next.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(app.buttons["quickCaptureSettings"].firstMatch.waitForExistence(timeout: 5))
    }

    #if targetEnvironment(simulator)
    func testBackTapShortcutConfirmation() async throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Back Tap requires iPhone.") }
        try await prepareCaptureLaunch()
        defer { app.terminate() }
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.terminate()
        let picker = openQuickCaptureGuide()
        picker.buttons["Back Tap"].tap()
        app.buttons["quickCaptureStep1"].tap()
        let installer = app.buttons["addCaptureShortcut"].firstMatch
        scrollTo(installer)
        installer.tap()
        // On a fresh simulator Launch Services can spend over a minute opening
        // the first signed file. Keep the sender alive until Shortcuts takes over.
        guard shortcuts.wait(for: .runningForeground, timeout: 120) else {
            record("Back Tap installer failed to open")
            XCTFail("Shortcuts did not open the capture shortcut.")
            return
        }
        if shortcuts.buttons["Continue"].exists { shortcuts.buttons["Continue"].tap() }
        let add = shortcuts.buttons["Add Shortcut"].firstMatch
        XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 15))
        record("Back Tap shortcut confirmation", application: shortcuts)
        // The import preview is named after the shortcut on iOS 26. On iOS 27
        // it is the More button. Repeated imports can append a numeric suffix.
        let previewLabel: String
        if #available(iOS 27.0, *) {
            previewLabel = "More, Followthrough Quick Capture(-[0-9]+)?"
        } else {
            previewLabel = "Followthrough Quick Capture(-[0-9]+)?"
        }
        let preview = shortcuts.buttons.matching(NSPredicate(format: "label MATCHES %@", previewLabel)).firstMatch
        XCTAssertTrue(preview.wait(for: \.isHittable, toEqual: true, timeout: 5))
        // Leave the library unchanged. Returning should preserve the walkthrough.
        shortcuts.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(add.waitForNonExistence(timeout: 10))
        app.activate()
        XCTAssertTrue(installer.waitForExistence(timeout: 5))
        app.buttons["quickCaptureNext"].tap()
        XCTAssertTrue(app.staticTexts["Find Back Tap"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    }
    #endif

    func testDirectTaskCaptureLaunch() async throws {
        try await prepareCaptureLaunch()
        defer { app.terminate() }
        let url = try XCTUnwrap(URL(string: "followthrough://capture"))
        let input = app.descendants(matching: .any)["captureInput"].firstMatch
        let marker = "Direct capture \(UUID().uuidString.prefix(8))"

        app.terminate()
        XCUIDevice.shared.system.open(url)
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        assertCaptureFocused()
        XCTAssertFalse(app.buttons["captureSubmit"].isEnabled)
        record("Cold capture launch")
        dismissCaptureByTappingOutside()

        tapTab("Tasks")
        XCUIDevice.shared.system.open(url)
        assertCaptureFocused()
        input.typeText(marker)
        XCTAssertEqual(input.value as? String, marker)
        dismissCaptureByTappingOutside()
        switchAwayFromCapture()
        XCUIDevice.shared.system.open(url)
        assertCaptureFocused()
        XCTAssertEqual(input.value as? String, marker)
        record("Background capture restored draft")
        app.buttons["captureSubmit"].tap()
        XCTAssertTrue(app.buttons["captureDone"].waitForExistence(timeout: 15))
        XCUIDevice.shared.system.open(url)
        assertCaptureFocused()
        XCTAssertTrue(input.exists)
        XCTAssertFalse(app.buttons["captureSubmit"].isEnabled)
        dismissCaptureByTappingOutside()
        XCTAssertTrue(app.navigationBars["Your tasks"].exists)
        try await assertCaptureCount(1, for: marker)
    }

    func testDirectCaptureKeepsTaskDetailsOpen() async throws {
        try await prepareCaptureLaunch()
        defer { app.terminate() }
        let row = app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ AND NOT identifier BEGINSWITH 'completeTask_'", "Original menu bar task"
        )).firstMatch
        row.tap()
        let title = app.textFields["taskTitle"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "followthrough://capture")))
        let input = app.descendants(matching: .any)["captureInput"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        assertCaptureFocused()
        input.typeText("A draft over task details")
        XCTAssertEqual(input.value as? String, "A draft over task details")
        record("Capture over task details")
        try dismissCaptureOverEditor()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Original menu bar task")
    }

    private func dismissCaptureOverEditor() throws {
        // On Duo the sheet is inset from the screen edge. Tap the visible
        // card's gutter, clear of both the card and the sheet boundary.
        let cards = app.descendants(matching: .any).matching(identifier: "captureCard")
        let card = try XCTUnwrap(cards.allElementsBoundByIndex.first(where: \.isHittable))
        card.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: -12, dy: 0)).tap()
    }

    private func invokeCaptureOverSheet() async throws -> XCUIElement {
        switchAwayFromCapture()
        #if FT_TEST_IOS_27 && canImport(AppIntentsTesting)
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires AppIntentsTesting.") }
        let definitions = IntentDefinitions(bundleIdentifier: "dev.ethosapps.followthrough.local")
        try await definitions.intents["ControlCaptureIntent"].makeIntent().run()
        #else
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "followthrough://capture")))
        #endif
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        let input = app.descendants(matching: .any)["captureInput"].firstMatch
        XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 5))
        assertCaptureFocused()
        return input
    }

    func testDirectCaptureAboveSettingsSheets() async throws {
        try await prepareCaptureLaunch()
        defer { app.terminate() }
        let state = try await captureFixtureState()
        guard (state["workspace"] as? [String: Any])?["membership"] != nil else {
            throw XCTSkip("Start the capture fixture with --membership")
        }
        tapTab("Settings")
        var draft = ""
        for (id, title) in [("membershipSettings", "Membership"), ("emailForwardingSettings", "Email forwarding")] {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 6))
            button.tap()
            let done = app.buttons["Done"].firstMatch
            XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 6))
            let input = try await invokeCaptureOverSheet()
            if !draft.isEmpty { XCTAssertEqual(input.value as? String, draft) }
            input.typeText("Task")
            draft += "Task"
            XCTAssertEqual(input.value as? String, draft)
            record("Capture over " + title)
            try dismissCaptureOverEditor()
            XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 6))
            done.tap()
        }
    }

    func testDirectCaptureAboveProjectColorPicker() async throws {
        try await prepareCaptureLaunch()
        defer { app.terminate() }
        tapTab("Projects")
        let add = app.buttons["newProject"].firstMatch
        if !add.waitForExistence(timeout: 2), app.buttons["projectOptions"].exists {
            app.buttons["projectOptions"].tap()
        }
        add.tap()
        let name = app.textFields["projectName"].firstMatch
        name.tap()
        name.typeText("Studio draft")
        let color = app.buttons["projectCustomColor"].firstMatch
        scrollTo(color)
        color.tap()
        let done = app.buttons["doneProjectColorPicker"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        let input = try await invokeCaptureOverSheet()
        input.typeText("Order paint")
        XCTAssertEqual(input.value as? String, "Order paint")
        record("Capture over custom color")
        try dismissCaptureOverEditor()
        XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 8))
        record("Color picker restored")
        done.tap()
        XCTAssertTrue(name.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(name.value as? String, "Studio draft")
    }

    func testRejectedCaptureDoesNotBlockLaterDraft() async throws {
        try await prepareCaptureLaunch()
        defer { app.terminate() }
        addTeardownBlock { try await FollowthroughUITests.setCaptureFixtureMode("online") }
        let id = UUID().uuidString.prefix(8)
        let first = "Rejected \(id)"
        let second = "Later draft \(id)"
        let url = try XCTUnwrap(URL(string: "followthrough://capture"))
        let input = app.descendants(matching: .any)["captureInput"].firstMatch
        let submit = app.buttons["captureSubmit"].firstMatch
        let edit = app.buttons["editEarlierCapture"].firstMatch
        tapTab("Tasks")
        try await Self.setCaptureFixtureMode("hold-rejection")
        XCUIDevice.shared.system.open(url)
        XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 6))
        input.typeText(first)
        submit.tap()
        XCTAssertTrue(app.staticTexts["captureProgress"].waitForExistence(timeout: 6))
        try await assertCaptureCount(1, for: first)
        XCUIDevice.shared.system.open(url)
        XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 6))
        input.typeText(second)
        try await Self.setCaptureFixtureMode("online")
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(input.value as? String, second)
        record("Recover previous request beside a new draft")
        edit.tap()
        XCTAssertEqual(input.value as? String, first)
        app.buttons["cancelCaptureEdit"].tap()
        XCTAssertEqual(input.value as? String, second)
        submit.tap()
        XCTAssertTrue(app.buttons["captureDone"].waitForExistence(timeout: 12))
        try await assertCaptureCount(1, for: second)
        record("Second request saved independently")
        app.terminate()
        app.launch()
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        XCUIDevice.shared.system.open(url)
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8))
        edit.tap()
        XCTAssertEqual(input.value as? String, first)
        input.typeText(" corrected")
        let corrected = try XCTUnwrap(input.value as? String)
        XCTAssertTrue(corrected.contains("corrected"))
        submit.tap()
        XCTAssertTrue(edit.waitForNonExistence(timeout: 5))
        for _ in 0..<40 {
            if try await savedCaptureTasks().contains(where: { $0["source"] as? String == corrected }) { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        let tasks = try await savedCaptureTasks()
        XCTAssertFalse(tasks.contains { $0["source"] as? String == first })
        for marker in [second, corrected] {
            XCTAssertEqual(tasks.filter { $0["source"] as? String == marker }.count, 1)
        }
        try await assertCaptureCount(1, for: first)
        try await assertCaptureCount(1, for: corrected)
    }

    func testDirectCaptureKeepsProjectDraft() async throws {
        try await prepareCaptureLaunch()
        defer { app.terminate() }
        tapTab("Projects")
        app.buttons["openProject_navigation-project"].firstMatch.tap()
        app.buttons["projectSettings"].firstMatch.tap()
        app.buttons["editProject"].firstMatch.tap()
        let name = app.textFields["projectName"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(" draft")
        let draft = try XCTUnwrap(name.value as? String)
        XCTAssertTrue(draft.contains("draft"))
        let input = try await invokeCaptureOverSheet()
        // Tap the onscreen keys without explicitly focusing the field. Injected
        // text alone can reach a first responder hidden behind the project.
        for letter in ["T", "a", "s", "k"] {
            let key = app.keyboards.keys.matching(NSPredicate(format: "label ==[c] %@", letter)).firstMatch
            XCTAssertTrue(key.wait(for: \.isHittable, toEqual: true, timeout: 5))
            key.tap()
        }
        XCTAssertEqual((input.value as? String)?.lowercased(), "task")
        assertCaptureFocused()
        record("Capture over project draft")
        try dismissCaptureOverEditor()
        XCTAssertTrue(name.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(name.value as? String, draft)
        record("Project draft after capture")
    }

    func testDirectCaptureAfterQueuedReceipt() async throws {
        try await prepareCaptureLaunch()
        defer { app.terminate() }
        addTeardownBlock { try await FollowthroughUITests.setCaptureFixtureMode("online") }
        try await Self.setCaptureFixtureMode("offline")
        let url = try XCTUnwrap(URL(string: "followthrough://capture"))
        let queued = "Offline \(UUID().uuidString.prefix(8))"
        let next = "Second \(UUID().uuidString.prefix(8))"
        let input = app.descendants(matching: .any)["captureInput"].firstMatch
        let submit = app.buttons["captureSubmit"].firstMatch
        tapTab("Tasks")
        XCUIDevice.shared.system.open(url)
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.typeText(queued)
        submit.tap()
        XCTAssertTrue(app.buttons["captureRetry"].firstMatch.waitForExistence(timeout: 10))
        dismissCaptureByTappingOutside()
        switchAwayFromCapture()
        XCUIDevice.shared.system.open(url)
        XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 10))
        assertCaptureFocused()
        XCTAssertFalse(submit.isEnabled)
        record("Fresh capture while offline")
        input.typeText(next)
        XCTAssertEqual(input.value as? String, next)
        try await Self.setCaptureFixtureMode("online")
        submit.tap()
        XCTAssertTrue(app.buttons["captureDone"].firstMatch.waitForExistence(timeout: 15))
        // A retry is expected. Only committed tasks must be unique.
        let tasks = try await savedCaptureTasks()
        for source in [queued, next] {
            XCTAssertEqual(tasks.filter { $0["source"] as? String == source }.count, 1)
        }
    }

    #if FT_TEST_IOS_27 && canImport(AppIntentsTesting)
    func testSuppliedShortcutTextSavesOnceInBackground() async throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires AppIntentsTesting.") }
        try await prepareCaptureLaunch()
        defer { app.terminate() }
        let otherApp = switchAwayFromCapture()
        let definitions = IntentDefinitions(bundleIdentifier: "dev.ethosapps.followthrough.local")
        for identifier in ["CaptureTaskIntent", "TalkOrTypeTaskIntent"] {
            let marker = "Shortcut \(UUID().uuidString.prefix(8))"
            try await definitions.intents[identifier].makeIntent(request: marker).run()
            XCTAssertEqual(otherApp.state, .runningForeground)
            XCTAssertNotEqual(app.state, .runningForeground)
            try await assertCaptureCount(1, for: marker)
        }
    }

    func testOpenCapturedTaskPreservesUnsavedEditor() async throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires AppIntentsTesting.") }
        try await prepareCaptureLaunch()
        defer { app.terminate() }
        let row = app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ AND NOT identifier BEGINSWITH 'completeTask_'", "Original menu bar task"
        )).firstMatch
        row.tap()
        let title = app.textFields["taskTitle"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText(String(repeating: "x", count: 201))
        let problem = app.descendants(matching: .any)["taskSaveProblem"].firstMatch
        XCTAssertTrue(problem.waitForExistence(timeout: 5))
        let draft = try XCTUnwrap(title.value as? String)

        let marker = try await openNewShortcutTask()
        XCTAssertTrue(problem.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, draft)
        app.buttons["closeTask"].tap()
        let discard = app.buttons["Discard changes"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.tap()
        let opened = NSPredicate { _, _ in title.exists && title.value as? String == marker }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: opened, evaluatedWith: nil)], timeout: 10), .completed)
        try await assertCaptureCount(1, for: marker)
    }

    func testOpenCapturedTaskPreservesProjectDraft() async throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires AppIntentsTesting.") }
        try await prepareCaptureLaunch()
        defer { app.terminate() }
        tapTab("Projects")
        let newProject = app.buttons["newProject"].firstMatch
        if !newProject.waitForExistence(timeout: 2), app.buttons["projectOptions"].exists {
            app.buttons["projectOptions"].tap()
        }
        XCTAssertTrue(newProject.waitForExistence(timeout: 5))
        newProject.tap()
        let name = app.textFields["projectName"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Studio draft")

        let marker = try await openNewShortcutTask()
        XCTAssertTrue(name.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(name.value as? String, "Studio draft")
        record("Project draft waiting for Open")
        app.buttons["cancelProject"].tap()
        let discard = app.buttons["Discard changes"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.tap()
        let title = app.textFields["taskTitle"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, marker)
        record("Captured task after project dismissal")
        try await assertCaptureCount(1, for: marker)
    }

    @available(iOS 27.0, *)
    private func openNewShortcutTask() async throws -> String {
        switchAwayFromCapture()
        let definitions = IntentDefinitions(bundleIdentifier: "dev.ethosapps.followthrough.local")
        let marker = "Another task \(UUID().uuidString.prefix(8))"
        try await definitions.intents["CaptureTaskIntent"].makeIntent(request: marker).run()
        let tasks = try await savedCaptureTasks()
        let id = try XCTUnwrap(tasks.first { $0["source"] as? String == marker }?["id"] as? String)
        try await definitions.intents["OpenCapturedTaskIntent"].makeIntent(taskID: id).run()
        app.activate()
        return marker
    }
    #endif

    func testSystemCaptureShortcut() async throws {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let open = system.buttons.matching(NSPredicate(format: "label == %@", "Open")).firstMatch
        let dismiss = system.buttons.matching(NSPredicate(format: "label == %@", "Dismiss")).firstMatch
        let done = system.buttons.matching(NSPredicate(format: "label == %@", "Done")).firstMatch
        // Shortcuts may retain a result from an earlier run over the host app.
        if system.staticTexts["Duration"].firstMatch.exists && open.exists && dismiss.isHittable { dismiss.tap() }
        try await prepareCaptureLaunch()
        defer { app.terminate() }
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.launch()
        if shortcuts.buttons["Continue"].waitForExistence(timeout: 3) {
            shortcuts.buttons["Continue"].tap()
        }
        if shortcuts.buttons["BackButton"].exists { shortcuts.buttons["BackButton"].tap() }
        // The unfolded Duo presents the app as a label in the Shortcuts sidebar.
        let library = shortcuts.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Followthrough Local")).firstMatch
        // On the unfolded Duo a swipe in the middle scrolls the tiles,
        // leaving the app below the fold at accessibility text sizes.
        let sidebar = shortcuts.collectionViews["library.sidebar"].firstMatch
        for _ in 0..<4 {
            if library.waitForExistence(timeout: 2) && library.isHittable { break }
            if sidebar.exists { sidebar.swipeUp(velocity: .fast) } else { shortcuts.swipeUp() }
        }
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()
        let action = shortcuts.otherElements["Capture task"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 10))

        // iOS hosts the text field over the current app. Test the published
        // action without requiring the user to configure Control Center first.
        let input = system.textFields.matching(
            NSPredicate(format: "placeholderValue == %@", "What do you need to do?")
        ).firstMatch
        func showPrompt(_ name: String, typing text: String) {
            // Shortcuts can put the tile's center over its wrapped caption.
            let icon = action.buttons["plus.circle.fill"].firstMatch
            if icon.exists && icon.isHittable { icon.tap() } else { action.tap() }
            XCTAssertTrue(input.waitForExistence(timeout: 30))
            // On iOS 26 SpringBoard exposes the focused prompt but its
            // keyboard may be hosted elsewhere. Exercise focus without tapping.
            if #available(iOS 27.0, *) {
                XCTAssertTrue(system.keyboards.firstMatch.waitForExistence(timeout: 10))
            }
            XCTAssertNotEqual(app.state, .runningForeground)
            XCTAssertEqual(shortcuts.state, .runningForeground)
            record(name, application: system)
            input.typeText(text)
            XCTAssertEqual(input.value as? String, text)
        }

        let cancelled = "Cancel shortcut \(UUID().uuidString.prefix(8))"
        showPrompt("Shortcut over current app", typing: cancelled)
        system.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(input.waitForNonExistence(timeout: 10))
        XCTAssertEqual(shortcuts.state, .runningForeground)

        app.terminate()
        let marker = "Prepare the studio for Friday \(UUID().uuidString.prefix(8))"
        showPrompt("Shortcut with Followthrough closed", typing: marker)
        done.tap()
        XCTAssertTrue(input.waitForNonExistence(timeout: 10))
        if #available(iOS 26.0, *) {
            let shown = system.staticTexts["Prepare the studio"].firstMatch.waitForExistence(timeout: 20)
            record("Shortcut saved result", application: system)
            guard shown else {
                record("Shortcut host result", application: shortcuts)
                XCTFail("Missing task preview")
                return
            }
            XCTAssertNotEqual(app.state, .runningForeground)
            for field in ["Navigation Studio", "Tomorrow", "30m", "High",
                          "Original input", marker, "Suggested steps", "Charge camera batteries",
                          "Set up the lights", "Check audio", "Notes", "Use the upstairs studio."] {
                XCTAssertTrue(system.staticTexts[field].firstMatch.exists, "Missing \(field)")
            }
            XCTAssertTrue(open.isHittable && dismiss.isHittable)
            XCTAssertEqual(open.frame.midY, dismiss.frame.midY, accuracy: 2)
            // The Duo cover screen can clip a wider Shortcuts canvas even
            // when all the labels exist in the accessibility hierarchy.
            let titleFrame = system.staticTexts["Prepare the studio"].firstMatch.frame
            let projectFrame = system.staticTexts["Navigation Studio"].firstMatch.frame
            XCTAssertGreaterThanOrEqual(projectFrame.minY, titleFrame.maxY - 1)
            XCTAssertLessThanOrEqual(projectFrame.maxY, dismiss.frame.minY)
            for removed in ["Saved", "Ready", "Start", "Today", "No project"] {
                XCTAssertFalse(system.staticTexts[removed].firstMatch.exists, "Unexpected \(removed)")
            }
            let line = system.staticTexts["30m"].firstMatch.frame.height
            XCTAssertGreaterThan(line, 0)
            XCTAssertLessThanOrEqual(projectFrame.height, 2 * line + 2)
            let metrics = ["Duration", "Deadline", "Priority", "Tomorrow"]
            for field in ["Prepare the studio", "Navigation Studio"] + metrics {
                let frame = system.staticTexts[field].firstMatch.frame
                XCTAssertGreaterThan(frame.height, 0, field)
                if metrics.contains(field) { XCTAssertLessThanOrEqual(frame.height, line + 2, field) }
                XCTAssertGreaterThanOrEqual(frame.minX, dismiss.frame.minX - 2, field)
                XCTAssertLessThanOrEqual(frame.maxX, open.frame.maxX + 2, field)
            }
            let actions = dismiss.frame.union(open.frame)
            let leading = system.staticTexts["Duration"].firstMatch.frame.minX
            XCTAssertLessThan(leading - actions.minX, actions.height, "Excess space beside task details")
            let original = system.staticTexts[marker].firstMatch
            if original.frame.maxY <= actions.minY {
                XCTAssertLessThan(actions.minY - original.frame.maxY, actions.height, "Excess space above the actions")
            } else {
                // The last line can exist below the viewport at large text sizes.
                // Scroll from inside the card and verify the buttons stay accessible.
                let start = dismiss.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0))
                    .withOffset(CGVector(dx: 0, dy: -24))
                let end = start.withOffset(CGVector(dx: 0, dy: -240))
                for _ in 0..<8 {
                    if original.frame.maxY <= actions.minY { break }
                    start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
                }
                XCTAssertTrue(original.exists && original.isHittable)
                XCTAssertLessThanOrEqual(original.frame.maxY, dismiss.frame.minY)
                XCTAssertTrue(open.isHittable && dismiss.isHittable)
                record("Shortcut scrolled to original input", application: system)
            }
            dismiss.tap()
            XCTAssertTrue(open.waitForNonExistence(timeout: 10))
        }
        XCTAssertEqual(shortcuts.state, .runningForeground)
        XCTAssertNotEqual(app.state, .runningForeground)
        try await assertCaptureCount(1, for: marker)
        try await assertCaptureCount(0, for: cancelled)
        if #available(iOS 26.0, *) {
            let second = "Pick up coffee \(UUID().uuidString.prefix(8))"
            showPrompt("Shortcut repeat", typing: second)
            done.tap()
            XCTAssertTrue(input.waitForNonExistence(timeout: 10))
            XCTAssertTrue(open.waitForExistence(timeout: 20))
            XCTAssertTrue(system.staticTexts[second].firstMatch.waitForExistence(timeout: 10))
            XCTAssertTrue(system.staticTexts["No project"].firstMatch.exists)
            XCTAssertFalse(system.staticTexts["Navigation Studio"].firstMatch.exists)
            XCTAssertFalse(system.staticTexts["Original input"].firstMatch.exists)
            record("Shortcut without project", application: system)
            open.tap()
            guard app.wait(for: .runningForeground, timeout: 15) else {
                record("Shortcut open task failed", application: system)
                XCTFail("The task did not open.")
                return
            }
            XCTAssertTrue(dismiss.waitForNonExistence(timeout: 10))
            XCTAssertFalse(done.exists)
            let title = app.textFields["taskTitle"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertEqual(title.value as? String, second)
            record("Shortcut opened saved task")
            try await assertCaptureCount(1, for: second)
        }
    }

    func testSingleCaptureCardAndKeyboardPreserveCurrentPage() throws {
        // Read-only loopback navigation fixture: typing and closing a draft
        // never submits a task or changes the user's workspace.
        let fixtureURL = URL(fileURLWithPath: "/tmp/followthrough-vertical-tabs-fixture.json")
        guard let data = try? Data(contentsOf: fixtureURL),
              let fixture = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let server = fixture["server"] as? String,
              ["127.0.0.1", "localhost"].contains(URL(string: server)?.host ?? ""),
              let session = fixture["session"] as? [String: Any] else {
            throw XCTSkip("Requires the isolated read-only navigation fixture.")
        }
        app.launchArguments = ["-server", server]
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = try JSONSerialization.data(withJSONObject: session).base64EncodedString()
        app.launch()

        let cards = app.descendants(matching: .any).matching(identifier: "captureCard")
        let inputs = app.descendants(matching: .any).matching(identifier: "captureInput")
        let input = inputs.firstMatch
        let add = app.descendants(matching: .any).matching(NSPredicate(
            format: "(identifier == %@ OR label == %@) AND (elementType == %d OR elementType == %d)",
            "newTask", "New task", XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.radioButton.rawValue
        )).firstMatch
        let draft = "Unsaved single capture QA " + String(UUID().uuidString.prefix(8))

        func keyboardVisible() -> Bool {
            app.keyboards.allElementsBoundByIndex.contains { keyboard in
                let frame = keyboard.frame
                return frame.height > 100 && frame.minY >= 0 && frame.minY < app.frame.maxY - 100
            }
        }
        func waitFor(_ message: String, _ condition: @escaping () -> Bool) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed, message)
        }
        func assertSingleCard() {
            XCTAssertEqual(cards.count, 1, "The current presentation must contain exactly one capture card.")
            XCTAssertEqual(inputs.count, 1, "The current presentation must contain exactly one editor.")
        }
        func stabilizeKeyboard() {
            // XCTest's hardware text injection can leave an offscreen
            // keyboard preview. Restore the real keyboard before a tap.
            if !keyboardVisible() { input.tap() }
            waitFor("The real software keyboard must be onscreen.", keyboardVisible)
            var previous: [CGRect] = []
            var stableObservations = 0
            waitFor("The editor and submit control must settle above the keyboard.") {
                let frames = [input.frame, self.app.buttons["captureSubmit"].frame]
                if keyboardVisible() && frames == previous { stableObservations += 1 }
                else { stableObservations = 0 }
                previous = frames
                return stableObservations >= 2
            }
        }
        func assertFocused(_ name: String) {
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Close capture"].exists, "iOS dismisses capture by tapping outside the card.")
            stabilizeKeyboard()
            assertSingleCard()
            XCTAssertFalse(add.exists && add.isHittable, "The bottom Add Task control must leave while the keyboard is visible.")
            let keyboard = app.keyboards.allElementsBoundByIndex.first { $0.frame.height > 100 && $0.frame.minY >= 0 && $0.frame.minY < app.frame.maxY - 100 }
            if let keyboard {
                XCTAssertLessThanOrEqual(app.buttons["captureSubmit"].frame.maxY, keyboard.frame.minY,
                                         "The submit button must stay above the keyboard.")
            }
            record("Single capture " + name + " focused keyboard")
        }
        func dismiss(_ name: String, title: String) {
            record("Single capture " + name + " before outside tap")
            // The horizontal margin sits outside both the inline card and
            // the floating editor and above the keyboard.
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: 4, dy: input.frame.midY - app.frame.minY)).tap()
            record("Single capture " + name + " after outside tap")
            waitFor("The keyboard must dismiss and the Add Task button must return.") { !keyboardVisible() && add.exists && add.isHittable }
            XCTAssertTrue(app.navigationBars[title].exists, "Dismissal must restore the same page, including a pushed project.")
            record("Single capture " + name + " restored")
        }

        XCTAssertTrue(input.waitForExistence(timeout: 20))
        let todayTitle = app.navigationBars.firstMatch.identifier
        record("Single capture Today inline")
        let addExists = add.exists
        print("Capture initial input exists=\(input.exists) hittable=\(input.isHittable); add exists=\(addExists)")
        if addExists {
            print("Capture initial add type=\(add.elementType) frame=\(add.frame) hittable=\(add.isHittable)")
        }
        assertSingleCard()
        XCTAssertTrue(input.isHittable, "The inline capture editor must be tappable.")
        waitFor("The native Add Task control must exist and become hittable after initial layout.") {
            add.exists && add.isHittable
        }
        input.tap()
        assertFocused("Today")
        input.typeText(draft)
        XCTAssertEqual(input.value as? String, draft)
        stabilizeKeyboard()
        dismiss("Today", title: todayTitle)
        assertSingleCard()
        XCTAssertEqual(input.value as? String, draft)
        input.tap()
        assertFocused("Today reopened")
        XCTAssertEqual(input.value as? String, draft, "Closing and reopening must retain the same draft.")
        dismiss("Today reopened", title: todayTitle)

        for (tab, title) in [("Tasks", "Your tasks"), ("Projects", "Your projects"), ("Settings", "Settings")] {
            tapTab(tab)
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
            XCTAssertFalse(input.exists, "Other pages should show capture only when it is requested.")
            add.tap()
            assertFocused(tab)
            XCTAssertEqual(input.value as? String, draft)
            dismiss(tab, title: title)
            XCTAssertFalse(input.exists)
        }

        tapTab("Projects")
        let project = app.buttons["openProject_release-qa-project"]
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        project.tap()
        XCTAssertTrue(app.navigationBars["Release QA"].waitForExistence(timeout: 5))
        add.tap()
        assertFocused("pushed project")
        XCTAssertEqual(input.value as? String, draft)
        dismiss("pushed project", title: "Release QA")
        XCTAssertFalse(input.exists)
        app.terminate()
    }

    func testTodayAddReturnsToFullTopFromPartialAndOffscreenScroll() throws {
        let fixtureURL = URL(fileURLWithPath: "/tmp/followthrough-add-task-scroll-fixture.json")
        guard let data = try? Data(contentsOf: fixtureURL),
              let fixture = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let server = fixture["server"] as? String,
              ["127.0.0.1", "localhost"].contains(URL(string: server)?.host ?? ""),
              let session = fixture["session"] as? [String: Any] else {
            throw XCTSkip("Requires the isolated read-only Today scroll fixture.")
        }
        app.launchArguments = ["-server", server]
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = try JSONSerialization.data(withJSONObject: session).base64EncodedString()
        app.launch()

        let card = app.descendants(matching: .any)["captureCard"].firstMatch
        let input = app.descendants(matching: .any)["captureInput"].firstMatch
        let submit = app.buttons["captureSubmit"]
        let add = app.descendants(matching: .any).matching(NSPredicate(
            format: "(identifier == %@ OR label == %@) AND (elementType == %d OR elementType == %d)",
            "newTask", "New task", XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.radioButton.rawValue
        )).firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 20))
        let bar = app.navigationBars.firstMatch
        let heading = bar.staticTexts[bar.identifier].firstMatch
        XCTAssertTrue(heading.exists)

        func wait(_ message: String, _ condition: @escaping () -> Bool) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 12), .completed, message)
        }
        func keyboard() -> XCUIElement? {
            app.keyboards.allElementsBoundByIndex.first { $0.frame.height > 100 && $0.frame.minY >= 0 && $0.frame.minY < app.frame.maxY - 100 }
        }
        func settle() {
            var previous: [CGRect] = []
            var stable = 0
            wait("The full Today header and editor must settle.") {
                let frames = [heading.frame, card.frame, input.frame, submit.frame]
                if frames == previous { stable += 1 } else { stable = 0 }
                previous = frames
                return stable >= 2
            }
        }
        settle()
        let originalCard = card.frame
        let originalHeading = heading.frame
        let todayTab = app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ AND (elementType == %d OR elementType == %d)",
            "Today", XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.radioButton.rawValue
        )).firstMatch
        XCTAssertTrue(todayTab.exists && add.exists)
        XCTAssertLessThan(abs(todayTab.frame.midY - add.frame.midY), 24,
                          "This regression requires a conventional iPhone with a horizontal tab bar.")
        XCTAssertGreaterThan(originalHeading.height, 30, "The baseline must show the expanded large date, not the compact navigation title.")
        XCTAssertGreaterThanOrEqual(originalCard.minY - bar.frame.maxY, 20, "The baseline must include the top padding above the card.")
        record("Today full top 01 initial")

        func assertFullTop(_ name: String) {
            assertCaptureFocused()
            settle()
            record("Today full top " + name)
            print("Today full top \(name): heading=\(heading.frame) navigation=\(bar.frame) card=\(card.frame)")
            XCTAssertGreaterThan(heading.frame.height, 30, "Add must restore the expanded large date heading, not the small centered navigation title.")
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "captureCard").count, 1)
            XCTAssertTrue(input.isHittable)
            XCTAssertEqual(card.frame.minY, originalCard.minY, accuracy: 2, "Add must return to the whole page top, including the space above the card.")
            XCTAssertEqual(heading.frame.minY, originalHeading.minY, accuracy: 2)
            XCTAssertEqual(heading.frame.height, originalHeading.height, accuracy: 2, "The complete date heading must remain visible.")
            XCTAssertGreaterThanOrEqual(card.frame.minY - bar.frame.maxY, 20, "The card must keep its original top padding.")
            if let keyboard = keyboard() {
                XCTAssertLessThanOrEqual(submit.frame.maxY, keyboard.frame.minY, "Submit must stay above the software keyboard.")
            }
        }
        func openAdd(_ name: String) {
            wait("Add must return after keyboard dismissal.") { add.exists && add.isHittable }
            add.tap()
            assertFullTop(name)
        }

        // A short, slow drag leaves the card partly visible, unlike a full swipe.
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: originalCard.minX + 12 - app.frame.minX, dy: originalCard.maxY - 20 - app.frame.minY))
        let end = start.withOffset(CGVector(dx: 0, dy: -76))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        record("Today full top 03 partially scrolled")
        XCTAssertLessThan(card.frame.minY, originalCard.minY - 10, "The short drag must actually scroll Today.")
        XCTAssertGreaterThan(card.frame.maxY, bar.frame.maxY, "The card must remain partly visible for this case.")
        openAdd("04 partial Add restored")

        // Switch the keyboard layout while focused to exercise viewport changes.
        let emoji = app.buttons["Emoji"].firstMatch
        if emoji.exists && emoji.isHittable {
            let before = keyboard()?.frame
            emoji.tap()
            assertFullTop("05 alternate keyboard")
            print("Today keyboard frame before=\(String(describing: before)) after=\(String(describing: keyboard()?.frame))")
            let alphabet = app.buttons["ABC"].firstMatch
            if alphabet.exists && alphabet.isHittable { alphabet.tap() }
        }
        dismissCaptureByTappingOutside()

        for _ in 0..<3 { app.swipeUp() }
        record("Today full top 06 offscreen")
        XCTAssertFalse(input.isHittable, "The editor must be offscreen before testing Add.")
        openAdd("07 offscreen Add restored")
        dismissCaptureByTappingOutside()
        app.terminate()
    }

    func testSavedCaptureReceiptsClearAfterDismissalAndTaskSelection() async throws {
        // This synthetic loopback fixture owns every task created by this test.
        let fixtureURL = URL(fileURLWithPath: "/tmp/followthrough-capture-dismiss-fixture.json")
        guard let data = try? Data(contentsOf: fixtureURL),
              let fixture = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let server = fixture["server"] as? String,
              let baseURL = URL(string: server),
              ["127.0.0.1", "localhost"].contains(baseURL.host ?? ""),
              let session = fixture["session"] as? [String: Any] else {
            throw XCTSkip("Requires the isolated synthetic capture dismissal fixture.")
        }
        func control(_ configuration: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: baseURL.appendingPathComponent("__fixture"))
            if let configuration {
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("capture-dismiss", forHTTPHeaderField: "X-Followthrough-QA")
                request.httpBody = try JSONSerialization.data(withJSONObject: configuration)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        guard try await control()["fixture"] as? String == "capture-dismiss" else {
            throw XCTSkip("The loopback endpoint must identify the synthetic capture fixture.")
        }
        app.launchArguments = ["-server", server]
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = try JSONSerialization.data(withJSONObject: session).base64EncodedString()
        app.launch()

        let input = app.descendants(matching: .any)["captureInput"].firstMatch
        let receipt = app.descendants(matching: .any)["captureReceipt"].firstMatch
        let submit = app.buttons["captureSubmit"]
        let add = app.descendants(matching: .any).matching(NSPredicate(
            format: "(identifier == %@ OR label == %@) AND (elementType == %d OR elementType == %d)",
            "newTask", "New task", XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.radioButton.rawValue
        )).firstMatch
        let marker = String(UUID().uuidString.prefix(8))

        func wait(_ message: String, _ condition: @escaping () -> Bool) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed, message)
        }
        func stabilizeInput() {
            assertCaptureFocused()
            var previous: [CGRect] = []
            var stable = 0
            wait("Capture controls must settle before tapping submit.") {
                let frames = [input.frame, submit.frame]
                if frames == previous { stable += 1 } else { stable = 0 }
                previous = frames
                return stable >= 2
            }
        }
        func reopenBlank(_ name: String) {
            wait("The native Add Task control must be available.") { add.exists && add.isHittable }
            add.tap()
            XCTAssertTrue(input.waitForExistence(timeout: 5), "Reopening must show a new editor instead of the old successful receipt.")
            stabilizeInput()
            XCTAssertFalse(receipt.exists)
            let value = input.value as? String ?? ""
            XCTAssertTrue(value.isEmpty || value == input.placeholderValue, "A confirmed request must reopen as a blank draft.")
            XCTAssertFalse(submit.isEnabled)
            record("Saved receipt " + name + " reopened blank")
        }
        func capture(_ source: String, count: Int, preserveDraft: Bool = false) async throws {
            _ = try await control(["source": source, "count": count, "mode": "success"])
            reopenBlank("before " + source)
            input.typeText(source)
            if preserveDraft {
                dismissCaptureByTappingOutside()
                add.tap()
                XCTAssertTrue(input.waitForExistence(timeout: 5))
                XCTAssertEqual(input.value as? String, source, "Unsubmitted drafts must survive outside dismissal.")
                XCTAssertFalse(receipt.exists)
            }
            if !app.keyboards.allElementsBoundByIndex.contains(where: { $0.frame.height > 100 && $0.frame.minY >= 0 && $0.frame.minY < app.frame.maxY - 100 }) {
                input.tap()
            }
            stabilizeInput()
            XCTAssertTrue(submit.isEnabled)
            submit.tap()
            let confirmation = count == 1 ? "1 task added" : "\(count) tasks added"
            XCTAssertTrue(app.staticTexts[confirmation].waitForExistence(timeout: 15))
            XCTAssertTrue(receipt.exists)
            record("Saved receipt " + source + " confirmed")
        }

        XCTAssertTrue(input.waitForExistence(timeout: 20))
        for count in [1, 3] {
            let source = "Receipt reopen QA " + marker + " outside \(count)"
            try await capture(source, count: count, preserveDraft: count == 1)
            dismissCaptureByTappingOutside()
            reopenBlank("outside \(count)")
            dismissCaptureByTappingOutside()
        }

        for (count, saveChanges) in [(1, false), (3, true)] {
            let source = "Receipt reopen QA " + marker + " selected \(count)"
            try await capture(source, count: count)
            let state = try await control()
            let created = try XCTUnwrap(state["tasks"] as? [[String: Any]]).filter { $0["source"] as? String == source }
            XCTAssertEqual(created.count, count)
            let createdID = try XCTUnwrap(created.first?["id"] as? String)
            app.buttons["captureReview"].tap()
            let task = app.buttons["capturedTask_" + createdID]
            XCTAssertTrue(task.waitForExistence(timeout: 5))
            record("Saved receipt selected \(count) review")
            task.tap()
            XCTAssertTrue(app.navigationBars["Task details"].waitForExistence(timeout: 5))
            record("Saved receipt selected \(count) task editor")
            if saveChanges {
                let title = app.descendants(matching: .any)["taskTitle"].firstMatch
                title.tap()
                title.typeText(" updated")
            }
            app.buttons["closeTask"].tap()
            XCTAssertTrue(app.navigationBars["Task details"].waitForNonExistence(timeout: 5))
            waitForCaptureDismissal()
            reopenBlank(saveChanges ? "after task edit" : "after viewing task")
            dismissCaptureByTappingOutside()
        }
        app.terminate()
    }

    private func assertCaptureFocused() {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.keyboards.allElementsBoundByIndex.contains { keyboard in
                let frame = keyboard.frame
                return frame.height > 100 && frame.minY >= 0 && frame.minY < self.app.frame.maxY - 100
            }
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed)
        XCTAssertFalse(app.buttons["Close capture"].exists, "iOS dismisses capture by tapping outside.")
    }

    private func waitForCaptureDismissal() {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let keyboardVisible = self.app.keyboards.allElementsBoundByIndex.contains { keyboard in
                let frame = keyboard.frame
                return frame.height > 100 && frame.minY >= 0 && frame.minY < self.app.frame.maxY - 100
            }
            let add = self.app.descendants(matching: .any).matching(NSPredicate(
                format: "(identifier == %@ OR label == %@) AND (elementType == %d OR elementType == %d)",
                "newTask", "New task", XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.radioButton.rawValue
            )).firstMatch
            return !keyboardVisible && add.exists && add.isHittable
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed)
    }

    private func dismissCaptureByTappingOutside() {
        let frame = app.descendants(matching: .any)["captureCard"].firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 4, dy: frame.midY - app.frame.minY)).tap()
        waitForCaptureDismissal()
    }

    func testTodayLayoutAndCaptureDraft() throws {
        app.launchArguments = ["-server", "http://localhost:4318/",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launchEnvironment["FOLLOWTHROUGH_LOCAL_STORAGE"] = "duo-resize-regression"
        try launchAuthenticated()
        let originalOrientation = XCUIDevice.shared.orientation
        defer { XCUIDevice.shared.orientation = originalOrientation == .unknown ? .portrait : originalOrientation }

        let input = app.descendants(matching: .any)["captureInput"].firstMatch
        let card = app.descendants(matching: .any)["captureCard"].firstMatch
        let schedule = app.staticTexts["Your day"].firstMatch
        // On Duo the application frame can describe the inactive display.
        let window = app.windows.firstMatch
        XCTAssertTrue(schedule.waitForExistence(timeout: 5))
        if window.frame.width >= 900 {
            XCTAssertLessThanOrEqual(schedule.frame.maxX, card.frame.minX - 20)
            let heading = app.staticTexts["todayDateHeading"]
            XCTAssertTrue(heading.exists)
            XCTAssertEqual(heading.frame.minX, card.frame.minX, accuracy: 1)
            XCTAssertLessThanOrEqual(heading.frame.maxX, card.frame.maxX + 1)
        } else if window.frame.width < 792 {
            XCTAssertGreaterThanOrEqual(schedule.frame.minY, card.frame.maxY)
        }
        record("Duo Today available width")
        let draft = "Keep this draft while the display changes."
        input.tap()
        input.typeText(draft)

        // Device Hub pose checks cover folding; orientation requests must
        // preserve capture even when the simulator keeps the current pose.
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait] {
            XCUIDevice.shared.orientation = orientation
            XCTAssertTrue(input.waitForExistence(timeout: 10))
            XCTAssertEqual(input.value as? String, draft, "Orientation updates must retain the inline capture draft.")
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "captureCard").count, 1)
            XCTAssertTrue(input.isHittable, "The same editor must stay reachable after rotation.")
            if window.frame.width >= 900 {
                XCTAssertLessThanOrEqual(card.frame.width, window.frame.width - 348,
                                         "A wide display must reserve space beside capture for the schedule.")
            }
            record("Duo capture orientation \(orientation.rawValue)")
        }
        app.terminate()
    }

    func testWelcomeRemainsReadableAtLargestAccessibilitySize() throws {
        // A separate loopback identity leaves the connected workspace intact.
        app.launchArguments = ["-server", "http://127.0.0.1:4397",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment.removeValue(forKey: "FOLLOWTHROUGH_SESSION")
        app.launchEnvironment["FOLLOWTHROUGH_LOCAL_STORAGE"] = "duo-welcome-regression"
        app.launch()
        XCTAssertTrue(app.staticTexts["Access Followthrough"].waitForExistence(timeout: 10))
        let introduction = app.staticTexts["Create an account or sign in to your workspace."]
        XCTAssertTrue(introduction.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(introduction.frame.height, 100, "Large body text must wrap instead of being compressed to one truncated line.")
        let explanation = app.staticTexts["Sign in securely in your browser and approve this device."]
        for _ in 0..<6 where !explanation.isHittable { app.swipeUp() }
        XCTAssertTrue(explanation.isHittable, "The lower sign-in explanation must be reachable by scrolling.")
        XCTAssertGreaterThan(explanation.frame.height, 100)
        record("Duo welcome largest accessibility text")
        app.terminate()
    }

    func testFloatingCaptureRetainsDraftWhenDismissed() throws {
        app.launchArguments = ["-server", "http://localhost:4318/",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launchEnvironment["FOLLOWTHROUGH_LOCAL_STORAGE"] = "duo-overlay-regression"
        try launchAuthenticated()
        tapTab("Settings")
        tapTab("New task")

        let input = app.descendants(matching: .any)["captureInput"].firstMatch
        let card = app.descendants(matching: .any)["captureCard"].firstMatch
        let window = app.windows.firstMatch
        let draft = "Keep this floating capture draft unsent."
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.typeText(draft)
        record("Duo floating capture")

        // Use the active window, since application coordinates may target
        // Duo's inactive outer display. Tap the larger space beside the card.
        let leftGap = card.frame.minX - window.frame.minX
        let rightGap = window.frame.maxX - card.frame.maxX
        let outsideX = rightGap > leftGap
            ? card.frame.maxX - window.frame.minX + rightGap / 2
            : leftGap / 2
        window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: outsideX, dy: card.frame.midY - window.frame.minY)).tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !card.exists }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 10), .completed)
        XCTAssertTrue(app.navigationBars["Settings"].exists)

        tapTab("New task")
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, draft)
        // Also exercise empty space in the card's own pane.
        window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: card.frame.midX - window.frame.minX,
                                 dy: max(1, (card.frame.minY - window.frame.minY) / 2))).tap()
        let dismissedAgain = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !card.exists }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissedAgain], timeout: 10), .completed)
        app.terminate()
    }

    func testDuoVerticalTabOrderAndCapturePreservesSelection() throws {
        let fixtureURL = URL(fileURLWithPath: "/tmp/followthrough-vertical-tabs-fixture.json")
        guard let data = try? Data(contentsOf: fixtureURL),
              let fixture = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let server = fixture["server"] as? String,
              ["127.0.0.1", "localhost"].contains(URL(string: server)?.host ?? ""),
              let session = fixture["session"] as? [String: Any] else {
            throw XCTSkip("Requires the isolated read-only vertical tab fixture on iPhone Duo.")
        }
        app.launchArguments = ["-server", server]
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = try JSONSerialization.data(withJSONObject: session).base64EncodedString()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))

        func tab(_ name: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(
                format: "label == %@ AND (elementType == %d OR elementType == %d)",
                name, XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.radioButton.rawValue
            )).firstMatch
        }

        let names = ["Settings", "Projects", "Tasks", "Today", "New task"]
        let tabs = names.map(tab)
        for (name, item) in zip(names, tabs) {
            XCTAssertTrue(item.exists && item.isHittable, "\(name) must be reachable in the vertical bar.")
        }
        record("Duo vertical tab order")
        for (upper, lower) in zip(tabs, tabs.dropFirst()) {
            // Native controls expand their accessibility hit areas beyond
            // the visible glyphs, so adjacent hit frames can overlap.
            XCTAssertLessThan(upper.frame.midY, lower.frame.midY, "The vertical bar must keep its top-to-bottom order, with New task last.")
            XCTAssertEqual(upper.frame.midX, lower.frame.midX, accuracy: 8)
        }

        tapTab("Tasks")
        tapTab("Projects")
        tapTab("Settings")
        let workStart = app.descendants(matching: .any)["workStartPicker"].firstMatch
        XCTAssertTrue(workStart.waitForExistence(timeout: 10))
        tab("New task").tap()
        assertCaptureFocused()
        record("Duo capture over Settings")
        dismissCaptureByTappingOutside()
        XCTAssertTrue(workStart.waitForExistence(timeout: 5) && workStart.isHittable,
                      "Closing capture must restore Settings rather than selecting a blank capture tab.")
        XCTAssertTrue(tab("Settings").isSelected)
        record("Duo Settings preserved after capture")
    }

    func testSelectedTodayAndTasksTabsReturnToTop() throws {
        try launchTabReselectionFixture()
        let capture = app.descendants(matching: .any)["captureInput"].firstMatch
        XCTAssertTrue(tabContentIsVisible(capture))
        for _ in 0..<3 { app.swipeUp() }
        record("Tab reselection Today scrolled")
        XCTAssertFalse(tabContentIsVisible(capture), "Today must actually be scrolled before testing reselection.")
        tapTab("Tasks")
        tapTab("Today")
        XCTAssertFalse(tabContentIsVisible(capture), "Switching tabs preserves Today's scroll position.")
        tapTab("Today")
        waitForTabContent(capture)
        record("Tab reselection Today restored top")

        tapTab("Tasks")
        let firstTask = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "completeTask_")).firstMatch
        XCTAssertTrue(firstTask.waitForExistence(timeout: 5))
        let firstTaskID = firstTask.identifier
        let firstTaskControl = app.buttons[firstTaskID]
        for _ in 0..<4 { app.swipeUp() }
        record("Tab reselection Tasks scrolled")
        XCTAssertFalse(tabContentIsVisible(firstTaskControl), "Tasks must actually be scrolled before testing reselection.")
        tapTab("Settings")
        tapTab("Tasks")
        XCTAssertFalse(tabContentIsVisible(firstTaskControl), "Switching tabs preserves the Tasks scroll position.")
        tapTab("Tasks")
        waitForTabContent(firstTaskControl)
        record("Tab reselection Tasks restored top")
    }

    func testSelectedSettingsTabReturnsToCompleteHeader() throws {
        try launchTabReselectionFixture()
        tapTab("Settings")
        let start = app.descendants(matching: .any)["workStartPicker"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(tabContentIsVisible(start))
        let disconnect = app.buttons["Disconnect this device"]
        scrollTo(disconnect)
        record("Tab reselection Settings scrolled")
        XCTAssertFalse(tabContentIsVisible(start), "Settings must actually be scrolled before testing reselection.")
        tapTab("Today")
        tapTab("Settings")
        XCTAssertFalse(tabContentIsVisible(start), "Switching tabs preserves the Settings scroll position.")
        tapTab("Settings")
        waitForTabContent(start)
        record("Tab reselection Settings restored top")
        let workHoursHeader = app.staticTexts["Work hours"].firstMatch
        XCTAssertTrue(workHoursHeader.exists)
        XCTAssertGreaterThanOrEqual(workHoursHeader.frame.minY, app.navigationBars["Settings"].frame.maxY,
                                    "Returning to the top must reveal the section header below the navigation bar.")
    }

    func testSelectedProjectsTabReturnsToListThenTop() throws {
        try launchTabReselectionFixture()
        tapTab("Projects")
        for layout in ["Grid", "List"] {
            app.buttons["projectOptions"].tap()
            app.buttons[layout].tap()
            XCTAssertTrue(app.descendants(matching: .any)[layout == "Grid" ? "projectsGrid" : "projectsList"].firstMatch.waitForExistence(timeout: 5),
                          "The requested Projects layout must actually be active before testing its scroll behavior.")
            let firstProject = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Local Studio")).firstMatch
            let lastProject = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Scroll QA 22 Final Project")).firstMatch
            XCTAssertTrue(firstProject.waitForExistence(timeout: 5))
            scrollTo(lastProject, maxSwipes: 20)
            XCTAssertFalse(tabContentIsVisible(firstProject))
            let listFrame = lastProject.frame
            record("Tab reselection Projects " + layout + " scrolled")
            tapTab("Today")
            tapTab("Projects")
            XCTAssertTrue(tabContentIsVisible(lastProject), "Switching tabs preserves the Projects scroll position in " + layout)
            lastProject.tap()
            let detail = app.navigationBars["Scroll QA 22 Final Project"]
            XCTAssertTrue(detail.waitForExistence(timeout: 5))
            record("Tab reselection project details " + layout)
            tapTab("Today")
            tapTab("Projects")
            XCTAssertTrue(detail.waitForExistence(timeout: 5), "Switching tabs preserves the project navigation destination.")
            tapTab("Projects")
            XCTAssertTrue(app.navigationBars["Your projects"].waitForExistence(timeout: 5), "Reselecting Projects pops its project detail.")
            XCTAssertTrue(tabContentIsVisible(lastProject), "Returning from details preserves Projects scroll in " + layout)
            XCTAssertEqual(lastProject.frame.minY, listFrame.minY, accuracy: 3)
            record("Tab reselection Projects returned to scrolled " + layout)
            tapTab("Projects")
            waitForTabContent(firstProject)
            record("Tab reselection Projects " + layout + " restored top")
        }
    }






    func testCompletionTargetFeedbackDoubleTapAndOfflineRecovery() async throws {
        let endpoint = URL(string: "http://localhost:4318/api/workspace")!
        func request(_ mutation: [String: Any]? = nil) throws -> URLRequest {
            var request = URLRequest(url: endpoint)
            request.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
            if var body = mutation {
                body["requestId"] = UUID().uuidString
                request.httpMethod = "POST"
                request.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            return request
        }
        func workspace(_ mutation: [String: Any]? = nil) async throws -> [String: Any] {
            let (data, response) = try await URLSession.shared.data(for: request(mutation))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let (probeData, probeResponse) = try await URLSession.shared.data(for: request(["action": "qa_completion_fixture"]))
        guard (probeResponse as? HTTPURLResponse)?.statusCode == 200,
              let probe = try? JSONSerialization.jsonObject(with: probeData) as? [String: Any], probe["fixture"] as? String == "completion-circle" else { throw XCTSkip("Requires the isolated completion delay/failure fixture.") }
        let group = URL(fileURLWithPath: "/Users/corymccabe/Library/Developer/CoreSimulator/Devices/F2368C08-6127-4D79-A918-A691D4CB6C4D/data/Containers/Shared/AppGroup/D913C308-6E70-4B9F-B744-64D99606CAE8")
        let evidence = URL(fileURLWithPath: "/tmp/followthrough-xctest-evidence")
        try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
        for name in ["outbox", "workspace"] {
            let data = try Data(contentsOf: group.appendingPathComponent(name + ".json"))
            try data.write(to: evidence.appendingPathComponent("completion-" + name + ".original.json"))
        }
        func queue() throws -> [[String: Any]] {
            let data = try Data(contentsOf: group.appendingPathComponent("outbox.json"))
            let value = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(value["identity"] as? String, "http://localhost:4318:local_seedy")
            return try XCTUnwrap(value["operations"] as? [[String: Any]])
        }
        XCTAssertTrue(try queue().isEmpty)
        let initial = try await workspace()
        try JSONSerialization.data(withJSONObject: initial).write(to: evidence.appendingPathComponent("completion-initial-workspace.json"))
        let marker = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
        let prefix = "Completion QA " + marker + " "
        var ids: [String] = []
        let names = ["Today edge", "Double tap", "Offline", "Outstanding"].map { prefix + $0 }
        for name in names {
            let response = try await workspace(["action": "create_task", "task": ["title": name, "source": name, "priority": "top", "status": "ready", "estimateMinutes": 5, "remainingMinutes": 5, "dueDate": initial["currentDate"]!]])
            ids.append(try XCTUnwrap(((response["result"] as? [String: Any])?["task"] as? [String: Any])?["id"] as? String))
        }
        try JSONSerialization.data(withJSONObject: ["marker": marker, "ids": ids, "names": names], options: [.prettyPrinted]).write(to: evidence.appendingPathComponent("completion-fixtures.json"))
        _ = try await workspace(["action": "qa_completion_fixture", "ids": ids, "delayMs": 12000, "failures": 0])
        try launchAuthenticated()
        func control(_ index: Int) -> XCUIElement { app.buttons["completeTask_" + ids[index]] }
        func revealToday(_ element: XCUIElement) {
            for _ in 0..<8 {
                if element.exists && element.isHittable && element.frame.maxY < app.buttons["newTask"].frame.minY - 8 { break }
                app.swipeUp()
            }
            XCTAssertTrue(element.isHittable)
        }
        revealToday(control(0))
        XCTAssertGreaterThanOrEqual(control(0).frame.width, 44)
        XCTAssertGreaterThanOrEqual(control(0).frame.height, 44)
        let edgeFrame = control(0).frame
        record("Completion 01 Today expanded completion target")
        // Tap inside the enlarged rectangle, outside the 24pt centered glyph.
        control(0).coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 1, dy: edgeFrame.height / 2)).tap()
        XCTAssertFalse(app.navigationBars["Task details"].exists)
        XCTAssertTrue(control(0).waitForNonExistence(timeout: 5), "Today removes the completed row after local feedback, before the network result.")
        let duringToday = try await workspace()
        let duringTodayTask = try XCTUnwrap((duringToday["tasks"] as? [[String: Any]])?.first { $0["id"] as? String == ids[0] })
        XCTAssertEqual(duringTodayTask["status"] as? String, "ready", "The fixture still holds the response while local completion has already taken effect.")
        XCTAssertEqual(try queue().count, 1)
        record("Completion 02 Today removed while save still pending")
        func waitQuiet() {
            let idle = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !self.app.buttons["workspaceSaveStatus"].exists && !self.app.descendants(matching: .any)["workspaceSavingProgress"].firstMatch.exists }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [idle], timeout: 35), .completed)
        }
        waitQuiet()
        tapTab("Tasks")
        func showCompleted() {
            app.buttons["tasksFilter"].tap()
            let show = app.buttons["Show completed"]
            XCTAssertTrue(show.waitForExistence(timeout: 5))
            show.tap()
        }
        func searchFixtures() {
            let search = app.searchFields["Search"]
            if !search.exists { app.swipeDown() }
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            search.tap()
            search.typeText(prefix + "\n")
        }
        showCompleted()
        searchFixtures()
        XCTAssertTrue(control(1).waitForExistence(timeout: 5))
        control(1).doubleTap()
        XCTAssertFalse(app.navigationBars["Task details"].exists)
        XCTAssertEqual(control(1).value as? String, "Completed")
        let pendingDouble = try queue()
        XCTAssertEqual(pendingDouble.count, 1)
        XCTAssertEqual((pendingDouble[0]["body"] as? [String: Any])?["id"] as? String, ids[1])
        XCTAssertEqual(((pendingDouble[0]["body"] as? [String: Any])?["task"] as? [String: Any])?["status"] as? String, "done")
        let delayed = try await workspace()
        XCTAssertEqual((delayed["tasks"] as? [[String: Any]])?.first { $0["id"] as? String == ids[1] }?["status"] as? String, "ready")
        record("Completion 03 checked immediately despite double tap and slow response")
        for _ in 0..<35 { if try queue().isEmpty { break }; try await Task.sleep(for: .seconds(1)) }
        XCTAssertTrue(try queue().isEmpty)
        let doubleSaved = try await workspace(["action": "qa_completion_fixture", "delayMs": 0, "failures": 99])
        let doubleAttempts = try XCTUnwrap(doubleSaved["attempts"] as? [[String: Any]]).filter { $0["taskId"] as? String == ids[1] }
        XCTAssertEqual(doubleAttempts.count, 1, "A double tap must produce only one completion operation.")
        control(2).tap()
        XCTAssertEqual(control(2).value as? String, "Completed")
        XCTAssertEqual(try queue().count, 1)
        record("Completion 04 offline pending remains checked")
        app.terminate()
        try launchAuthenticated()
        tapTab("Tasks")
        showCompleted()
        searchFixtures()
        XCTAssertTrue(control(2).waitForExistence(timeout: 5))
        XCTAssertEqual(control(2).value as? String, "Completed", "Pending completion remains projected after relaunch.")
        XCTAssertEqual(try queue().count, 1)
        record("Completion 05 relaunched offline check restored")
        app.buttons["Close"].tap()
        let warning = app.buttons["workspaceSaveStatus"]
        XCTAssertTrue(warning.waitForExistence(timeout: 10))
        warning.tap()
        let retry = app.buttons["Retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        _ = try await workspace(["action": "qa_completion_fixture", "delayMs": 1000, "failures": 0])
        retry.tap()
        if app.otherElements["PopoverDismissRegion"].exists { app.otherElements["PopoverDismissRegion"].tap() }
        waitQuiet()
        XCTAssertTrue(try queue().isEmpty)
        searchFixtures()
        for i in 0..<4 { XCTAssertTrue(control(i).waitForExistence(timeout: 5)) }
        XCTAssertEqual(control(3).value as? String, "Not completed")
        for i in 0..<3 { XCTAssertEqual(control(i).value as? String, "Completed") }
        XCTAssertLessThan(control(3).frame.minY, control(2).frame.minY)
        XCTAssertLessThan(control(2).frame.minY, control(1).frame.minY)
        XCTAssertLessThan(control(1).frame.minY, control(0).frame.minY)
        record("Completion 06 outstanding first then newest completion order")
        let final = try await workspace()
        let finalTasks = try XCTUnwrap(final["tasks"] as? [[String: Any]])
        for i in 0..<3 { XCTAssertEqual(finalTasks.first { $0["id"] as? String == ids[i] }?["status"] as? String, "done") }
        let fixture = try await workspace(["action": "qa_completion_fixture", "delayMs": 0, "failures": 0])
        let attempts = try XCTUnwrap(fixture["attempts"] as? [[String: Any]])
        let offlineAttempts = attempts.filter { $0["taskId"] as? String == ids[2] }
        XCTAssertEqual(Set(offlineAttempts.compactMap { $0["requestId"] as? String }).count, 1)
        XCTAssertFalse(attempts.contains { $0["status"] as? String == "ready" })
        for id in ids { _ = try await workspace(["action": "delete_task", "id": id]) }
        let restored = try await workspace()
        XCTAssertTrue(NSArray(array: try XCTUnwrap(restored["projects"] as? [[String: Any]])).isEqual(to: try XCTUnwrap(initial["projects"] as? [[String: Any]])))
        XCTAssertTrue(NSArray(array: try XCTUnwrap(restored["tasks"] as? [[String: Any]]).filter { !ids.contains($0["id"] as? String ?? "") }).isEqual(to: try XCTUnwrap(initial["tasks"] as? [[String: Any]])))
        XCTAssertTrue(NSDictionary(dictionary: try XCTUnwrap(restored["settings"] as? [String: Any])).isEqual(to: try XCTUnwrap(initial["settings"] as? [String: Any])))
        try JSONSerialization.data(withJSONObject: ["ids": ids, "completionTargetFrame": NSCoder.string(for: edgeFrame), "doubleTapAttempts": doubleAttempts, "attempts": attempts, "offlineRelaunchChecked": true, "outstandingThenCompletionOrder": true, "allOriginalObjectsPreserved": true], options: [.prettyPrinted,.sortedKeys]).write(to: evidence.appendingPathComponent("completion-readback.json"))
    }

    func testSavedTaskReviewConfirmationAppearance() throws {
        let path = URL(fileURLWithPath: "/tmp/followthrough-xctest-evidence/sync-recovery-appearance.fixture.json")
        guard let data = try? Data(contentsOf: path),
              let fixture = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              fixture["identity"] == "http://localhost:4318:local_seedy", let title = fixture["title"], let appearance = fixture["appearance"] else { throw XCTSkip("Requires the isolated read-only appearance fixture.") }
        try launchAuthenticated()
        let warning = app.buttons["workspaceSaveStatus"]
        XCTAssertTrue(warning.waitForExistence(timeout: 20))
        warning.tap()
        let review = app.buttons["reviewSavedTask"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.tap()
        XCTAssertTrue(app.navigationBars["Review saved task"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[title].exists)
        let apply = app.buttons["applySavedTaskChanges"]
        XCTAssertTrue(apply.exists)
        XCTAssertTrue(apply.isEnabled)
        XCTAssertTrue(apply.isHittable)
        record("Sync recovery confirmation " + appearance)
        app.buttons["Cancel"].tap()
    }

    func testSavedTaskReviewPreservesQueueAndSafelyRebasesIndependentEdits() async throws {
        let endpoint = URL(string: "http://localhost:4318/api/workspace")!
        func workspace(_ mutation: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: endpoint)
            request.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
            if var body = mutation {
                body["requestId"] = UUID().uuidString
                request.httpMethod = "POST"
                request.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        // This dedicated simulator is authenticated to disposable loopback data.
        // Never refresh its Keychain session from a second API client.
        let group = URL(fileURLWithPath: "/Users/corymccabe/Library/Developer/CoreSimulator/Devices/F2368C08-6127-4D79-A918-A691D4CB6C4D/data/Containers/Shared/AppGroup/D913C308-6E70-4B9F-B744-64D99606CAE8")
        let queueURL = group.appendingPathComponent("outbox.json")
        let cacheURL = group.appendingPathComponent("workspace.json")
        guard let originalQueue = try? Data(contentsOf: queueURL), let originalCache = try? Data(contentsOf: cacheURL),
              let queue = try? JSONSerialization.jsonObject(with: originalQueue) as? [String: Any],
              queue["identity"] as? String == "http://localhost:4318:local_seedy", (queue["operations"] as? [Any])?.isEmpty == true else { throw XCTSkip("Requires the dedicated isolated simulator with an empty local queue.") }
        let evidence = URL(fileURLWithPath: "/tmp/followthrough-xctest-evidence")
        try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
        try originalQueue.write(to: evidence.appendingPathComponent("sync-recovery-outbox.original.json"))
        try originalCache.write(to: evidence.appendingPathComponent("sync-recovery-cache.original.json"))
        let initial = try await workspace()
        try JSONSerialization.data(withJSONObject: initial).write(to: evidence.appendingPathComponent("sync-recovery-initial-workspace.json"))
        let marker = String(UUID().uuidString.prefix(8))
        var tasks: [[String: Any]] = []
        for label in ["Legacy", "Independent", "Applied"] {
            let response = try await workspace(["action": "create_task", "task": ["title": "Sync recovery QA " + marker + " " + label, "source": "Isolated sync recovery fixture", "notes": "Original " + label, "priority": "high", "status": "ready", "estimateMinutes": 30, "remainingMinutes": 30]])
            tasks.append(try XCTUnwrap((response["result"] as? [String: Any])?["task"] as? [String: Any]))
        }
        let ids = try tasks.map { try XCTUnwrap($0["id"] as? String) }
        try JSONSerialization.data(withJSONObject: ["marker": marker, "ids": ids], options: [.prettyPrinted]).write(to: evidence.appendingPathComponent("sync-recovery-fixtures.json"))
        func operation(_ index: Int, patch: [String: Any], modern: Bool, stale: Bool = false) -> [String: Any] {
            var patch = patch
            patch["expectedUpdatedAt"] = stale ? "2000-01-01T00:00:00.000Z" : tasks[index]["updatedAt"]
            var result: [String: Any] = ["id": UUID().uuidString, "endpoint": "api/native/workspace", "body": ["action": "update_task", "id": ids[index], "task": patch], "title": tasks[index]["title"]!, "createdAt": Date().timeIntervalSinceReferenceDate]
            if modern { result["baseTask"] = tasks[index] }
            return result
        }
        func inject(_ operations: [[String: Any]]) async throws {
            app.terminate()
            let latest = try await workspace()
            try JSONSerialization.data(withJSONObject: ["identity": "http://localhost:4318:local_seedy", "workspace": latest]).write(to: cacheURL, options: .atomic)
            try JSONSerialization.data(withJSONObject: ["identity": "http://localhost:4318:local_seedy", "operations": operations]).write(to: queueURL, options: .atomic)
            try launchAuthenticated()
        }
        func savedOperations() throws -> [[String: Any]] {
            let data = try Data(contentsOf: queueURL)
            return try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["operations"] as? [[String: Any]])
        }
        func review() {
            let warning = app.buttons["workspaceSaveStatus"]
            XCTAssertTrue(warning.waitForExistence(timeout: 20))
            warning.tap()
            let button = app.buttons["reviewSavedTask"]
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
            XCTAssertTrue(app.navigationBars["Review saved task"].waitForExistence(timeout: 5))
        }
        func waitQuiet() {
            let idle = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !self.app.buttons["workspaceSaveStatus"].exists && !self.app.descendants(matching: .any)["workspaceSavingProgress"].firstMatch.exists }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [idle], timeout: 30), .completed)
        }
        _ = try await workspace(["action": "update_task", "id": ids[0], "task": ["notes": "Current server Legacy", "priority": "medium"]])
        let independentTitle = "Sync recovery QA " + marker + " Independently renamed"
        _ = try await workspace(["action": "update_task", "id": ids[1], "task": ["title": independentTitle]])
        _ = try await workspace(["action": "update_task", "id": ids[2], "task": ["notes": "Already applied intent"]])
        let firstQueue = [operation(0, patch: ["notes": "Saved Legacy intent", "priority": "top"], modern: false, stale: true), operation(1, patch: ["notes": "Saved Independent intent"], modern: true), operation(2, patch: ["notes": "Already applied intent"], modern: false, stale: true)]
        try await inject(firstQueue)
        review()
        XCTAssertTrue(app.switches["resolveField_notes"].exists)
        XCTAssertTrue(app.switches["resolveField_priority"].exists)
        record("Sync recovery 01 unrelated edits save while legacy edit waits")
        let beforeCancel = try savedOperations()
        XCTAssertEqual(beforeCancel.map { $0["id"] as? String }, [firstQueue[0]["id"] as? String])
        XCTAssertEqual(beforeCancel.first?["needsTaskReview"] as? Bool, true)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(NSArray(array: try savedOperations()).isEqual(to: beforeCancel), "Cancel preserves every queued edit.")
        record("Sync recovery 02 cancelled review preserves queue")
        if app.buttons["reviewSavedTask"].exists { app.buttons["reviewSavedTask"].tap() } else { review() }
        let priority = app.switches["resolveField_priority"]
        XCTAssertEqual(priority.value as? String, "1")
        let priorityControl = priority.switches.firstMatch
        XCTAssertTrue(priorityControl.exists)
        priorityControl.tap()
        XCTAssertEqual(priority.value as? String, "0", "The actual nested switch must turn off before applying selected fields.")
        record("Sync recovery 03 apply only selected intended notes")
        app.buttons["applySavedTaskChanges"].tap()
        if app.otherElements["PopoverDismissRegion"].exists { app.otherElements["PopoverDismissRegion"].tap() }
        waitQuiet()
        XCTAssertTrue(try savedOperations().isEmpty)
        let firstSaved = try await workspace()
        let savedTasks = try XCTUnwrap(firstSaved["tasks"] as? [[String: Any]])
        func task(_ collection: [[String: Any]], _ index: Int) throws -> [String: Any] { try XCTUnwrap(collection.first { $0["id"] as? String == ids[index] }) }
        XCTAssertEqual(try task(savedTasks, 0)["notes"] as? String, "Saved Legacy intent")
        XCTAssertEqual(try task(savedTasks, 0)["priority"] as? String, "medium")
        XCTAssertEqual(try task(savedTasks, 1)["notes"] as? String, "Saved Independent intent")
        XCTAssertEqual(try task(savedTasks, 1)["title"] as? String, independentTitle)
        XCTAssertEqual(try task(savedTasks, 2)["notes"] as? String, "Already applied intent")
        record("Sync recovery 04 queue drained independent edit preserved")
        tasks = try (0..<3).map { try task(savedTasks, $0) }
        _ = try await workspace(["action": "update_task", "id": ids[0], "task": ["notes": "Concurrent same-field value"]])
        let secondQueue = [operation(0, patch: ["notes": "Second saved intent"], modern: true),
                           operation(0, patch: ["priority": "top"], modern: true),
                           operation(1, patch: ["remainingMinutes": 25], modern: true),
                           operation(2, patch: ["priority": "low"], modern: true)]
        try await inject(secondQueue)
        review()
        XCTAssertEqual(try savedOperations().map { $0["id"] as? String }, secondQueue.prefix(2).map { $0["id"] as? String })
        app.terminate()
        try launchAuthenticated()
        review()
        XCTAssertEqual(try savedOperations().count, 2)
        let blocked = try await workspace()
        let blockedTasks = try XCTUnwrap(blocked["tasks"] as? [[String: Any]])
        XCTAssertEqual(try task(blockedTasks, 0)["notes"] as? String, "Concurrent same-field value")
        XCTAssertEqual(try task(blockedTasks, 0)["priority"] as? String, "medium")
        XCTAssertEqual(try task(blockedTasks, 1)["remainingMinutes"] as? Int, 25)
        XCTAssertEqual(try task(blockedTasks, 2)["priority"] as? String, "low")
        record("Sync recovery 05 same-task edits survive restart while others save")
        app.buttons["applySavedTaskChanges"].tap()
        if app.otherElements["PopoverDismissRegion"].exists { app.otherElements["PopoverDismissRegion"].tap() }
        waitQuiet()
        XCTAssertTrue(try savedOperations().isEmpty)
        let final = try await workspace()
        let finalTasks = try XCTUnwrap(final["tasks"] as? [[String: Any]])
        XCTAssertEqual(try task(finalTasks, 0)["notes"] as? String, "Second saved intent")
        XCTAssertEqual(try task(finalTasks, 0)["priority"] as? String, "top")
        XCTAssertEqual(try task(finalTasks, 1)["remainingMinutes"] as? Int, 25)
        XCTAssertEqual(try task(finalTasks, 2)["priority"] as? String, "low")
        record("Sync recovery 06 explicit resolution drains remaining edits")
        for id in ids { _ = try await workspace(["action": "delete_task", "id": id]) }
        let restored = try await workspace()
        XCTAssertTrue(NSArray(array: try XCTUnwrap(restored["projects"] as? [[String: Any]])).isEqual(to: try XCTUnwrap(initial["projects"] as? [[String: Any]])))
        let originals = try XCTUnwrap(initial["tasks"] as? [[String: Any]])
        XCTAssertTrue(NSArray(array: try XCTUnwrap(restored["tasks"] as? [[String: Any]]).filter { !ids.contains($0["id"] as? String ?? "") }).isEqual(to: originals))
        XCTAssertTrue(NSDictionary(dictionary: try XCTUnwrap(restored["settings"] as? [String: Any])).isEqual(to: try XCTUnwrap(initial["settings"] as? [String: Any])))
        try JSONSerialization.data(withJSONObject: ["ids": ids, "firstQueueCount": firstQueue.count, "secondQueueCount": secondQueue.count, "cancelPreservedExactQueue": true, "selectiveApplyPreservedServerPriority": true, "independentRebasePreservedConcurrentTitle": true, "alreadyAppliedDrained": true, "sameFieldConflictRequiredReview": true, "allOriginalObjectsPreserved": true], options: [.prettyPrinted, .sortedKeys]).write(to: evidence.appendingPathComponent("sync-recovery-readback.json"))
    }

    func testSearchExcerptAndQuietSaveStatusKeepLayoutStable() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://localhost:4318/api/workspace"))
        func request(_ mutation: [String: Any]? = nil) throws -> URLRequest {
            var request = URLRequest(url: endpoint)
            request.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
            if var body = mutation {
                body["requestId"] = UUID().uuidString
                request.httpMethod = "POST"
                request.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            return request
        }
        func workspace(_ mutation: [String: Any]? = nil) async throws -> [String: Any] {
            let (data, response) = try await URLSession.shared.data(for: request(mutation))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let (probeData, probeResponse) = try await URLSession.shared.data(for: request(["action": "qa_search_status"]))
        guard (probeResponse as? HTTPURLResponse)?.statusCode == 200,
              let probe = try? JSONSerialization.jsonObject(with: probeData) as? [String: Any],
              probe["fixture"] as? String == "search-status-ux" else { throw XCTSkip("Requires the authenticated isolated search/status fixture.") }
        let initial = try await workspace()
        let marker = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
        let title = "Search status QA " + marker
        let needle = "CaféNeedle" + marker
        let query = "CAFENEEDLE" + marker
        let source = "STARTSENTINEL " + String(repeating: "Background detail for a request. ", count: 35) + needle + " is the important original request. " + String(repeating: "More unrelated context. ", count: 35) + " ENDSENTINEL"
        let created = try await workspace(["action": "create_task", "task": ["title": title, "source": source, "notes": "Unrelated notes", "priority": "top", "status": "ready", "estimateMinutes": 15, "remainingMinutes": 15]])
        let id = try XCTUnwrap(((created["result"] as? [String: Any])?["task"] as? [String: Any])?["id"] as? String)
        let evidence = URL(fileURLWithPath: "/tmp/followthrough-xctest-evidence")
        try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["taskId": id, "title": title, "marker": marker], options: [.prettyPrinted]).write(to: evidence.appendingPathComponent("search-status-fixture.json"))
        _ = try await workspace(["action": "qa_search_status", "taskId": id, "delayMs": 10000, "failures": 0])
        try launchAuthenticated()
        func waitQuiet(_ timeout: TimeInterval = 30) {
            let idle = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                !self.app.buttons["workspaceSaveStatus"].exists && !self.app.descendants(matching: .any)["workspaceSavingProgress"].firstMatch.exists
            }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [idle], timeout: timeout), .completed)
        }
        waitQuiet()
        tapTab("Tasks")
        let search = app.searchFields["Search"]
        if !search.isHittable { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(query + "\n")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT label BEGINSWITH 'Complete '", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let excerpt = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS[cd] %@", "taskSearchExcerpt_" + id, needle)).firstMatch
        XCTAssertTrue(excerpt.exists)
        XCTAssertLessThanOrEqual(excerpt.label.count, 190, "Combined accessibility label includes the field name and bounded excerpt.")
        XCTAssertFalse(excerpt.label.contains("STARTSENTINEL"))
        XCTAssertFalse(excerpt.label.contains("ENDSENTINEL"))
        XCTAssertTrue(excerpt.label.hasPrefix("Original input"))
        record("Search status 01 original-only excerpt and quiet toolbar")
        // Native iPhone search mode replaces toolbar items with Search/Close.
        // Leave that system presentation before measuring the regular toolbar.
        app.buttons["Close"].tap()
        for _ in 0..<8 {
            if row.exists && row.isHittable && row.frame.maxY < app.frame.maxY - 100 { break }
            app.swipeUp()
        }
        let filter = app.buttons["tasksFilter"]
        XCTAssertTrue(filter.exists)
        XCTAssertTrue(row.isHittable)
        func geometry() -> [String: CGRect] {
            var result = ["filter": filter.frame, "row": row.frame, "navigation": app.navigationBars.firstMatch.frame]
            if search.exists { result["search"] = search.frame }
            return result
        }
        let before = geometry()
        func stationary(_ stage: String) {
            let after = geometry()
            for (name, frame) in before {
                let now = after[name] ?? .zero
                XCTAssertEqual(frame.minX, now.minX, accuracy: 0.5, name + " x " + stage)
                XCTAssertEqual(frame.minY, now.minY, accuracy: 0.5, name + " y " + stage)
                XCTAssertEqual(frame.width, now.width, accuracy: 0.5, name + " width " + stage)
                XCTAssertEqual(frame.height, now.height, accuracy: 0.5, name + " height " + stage)
            }
        }
        func editNotes(_ text: String) -> String {
            row.tap()
            XCTAssertTrue(app.navigationBars["Task details"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["taskAddTime"].exists)
            let notes = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ AND (elementType == %d OR elementType == %d)", "taskNotes", XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)).firstMatch
            let editorScroll = app.scrollViews["taskEditorScroll"]
            XCTAssertTrue(editorScroll.exists)
            for _ in 0..<12 {
                if notes.exists && notes.isHittable { break }
                if notes.exists && notes.frame.midY < editorScroll.frame.minY {
                    editorScroll.swipeDown()
                } else {
                    editorScroll.swipeUp()
                }
            }
            XCTAssertTrue(notes.isHittable)
            notes.tap()
            notes.typeText(text)
            let edited = notes.value as? String ?? ""
            XCTAssertTrue(edited.contains(text))
            app.buttons["closeTask"].tap()
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            return edited.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let firstNotes = editNotes("Saved once. ")
        let progress = app.descendants(matching: .any)["workspaceSavingProgress"].firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["workspaceSavingProgress"].exists)
        XCTAssertFalse(app.buttons["workspaceSaveStatus"].exists)
        stationary("saving")
        record("Search status 02 noninteractive spinner no movement")
        waitQuiet()
        stationary("saved")
        let saved = try await workspace()
        let savedTask = try XCTUnwrap((saved["tasks"] as? [[String: Any]])?.first { $0["id"] as? String == id })
        XCTAssertEqual(savedTask["estimateMinutes"] as? Int, 15)
        XCTAssertEqual(savedTask["remainingMinutes"] as? Int, 15)
        XCTAssertEqual(savedTask["notes"] as? String, firstNotes)
        record("Search status 03 saved toolbar empty")
        _ = try await workspace(["action": "qa_search_status", "delayMs": 1000, "failures": 99])
        let secondNotes = editNotes("Saved twice. ")
        let warning = app.buttons["workspaceSaveStatus"]
        XCTAssertTrue(warning.waitForExistence(timeout: 12))
        XCTAssertEqual(warning.label, "Sync needs attention")
        XCTAssertGreaterThanOrEqual(warning.frame.width, 44)
        XCTAssertGreaterThanOrEqual(warning.frame.height, 44)
        stationary("failure")
        XCTAssertFalse(app.staticTexts["QA temporary save failure. Please retry."].exists)
        record("Search status 04 warning no inline banner")
        warning.tap()
        XCTAssertTrue(app.staticTexts["QA temporary save failure. Please retry."].waitForExistence(timeout: 5))
        let retry = app.buttons["Retry"]
        XCTAssertTrue(retry.exists)
        record("Search status 05 warning recovery popover")
        _ = try await workspace(["action": "qa_search_status", "delayMs": 1000, "failures": 0])
        retry.tap()
        if app.otherElements["PopoverDismissRegion"].exists { app.otherElements["PopoverDismissRegion"].tap() }
        waitQuiet()
        stationary("retry saved")
        let retried = try await workspace()
        let retriedTask = try XCTUnwrap((retried["tasks"] as? [[String: Any]])?.first { $0["id"] as? String == id })
        XCTAssertEqual(retriedTask["estimateMinutes"] as? Int, 15)
        XCTAssertEqual(retriedTask["remainingMinutes"] as? Int, 15)
        XCTAssertEqual(retriedTask["notes"] as? String, secondNotes)
        let fixture = try await workspace(["action": "qa_search_status", "delayMs": 0, "failures": 0, "refreshDelayMs": 5000])
        let attempts = try XCTUnwrap(fixture["attempts"] as? [[String: Any]])
        let failed = try XCTUnwrap(attempts.first { $0["outcome"] as? String == "503 before commit" })
        let failedID = try XCTUnwrap(failed["requestId"] as? String)
        XCTAssertTrue(attempts.contains { $0["requestId"] as? String == failedID && $0["outcome"] as? String == "saved" })
        XCUIDevice.shared.press(.home)
        app.activate()
        var fetching: [String: Any] = [:]
        for _ in 0..<30 {
            fetching = try await workspace(["action": "qa_search_status"])
            if fetching["pendingFetches"] as? Int ?? 0 > 0 { break }
            try await Task.sleep(for: .seconds(1))
        }
        XCTAssertGreaterThan(fetching["pendingFetches"] as? Int ?? 0, 0)
        XCTAssertFalse(progress.exists)
        XCTAssertFalse(warning.exists)
        record("Search status 06 background refresh remains invisible")
        _ = try await workspace(["action": "qa_search_status", "refreshDelayMs": 0])
        try await Task.sleep(for: .seconds(5))
        _ = try await workspace(["action": "delete_task", "id": id])
        let restored = try await workspace()
        XCTAssertTrue(NSArray(array: try XCTUnwrap(restored["projects"] as? [[String: Any]])).isEqual(to: try XCTUnwrap(initial["projects"] as? [[String: Any]])))
        let originalTasks = try XCTUnwrap(initial["tasks"] as? [[String: Any]])
        let restoredOriginals = try XCTUnwrap(restored["tasks"] as? [[String: Any]]).filter { $0["id"] as? String != id }
        XCTAssertTrue(NSArray(array: restoredOriginals).isEqual(to: originalTasks))
        XCTAssertTrue(NSDictionary(dictionary: try XCTUnwrap(restored["settings"] as? [String: Any])).isEqual(to: try XCTUnwrap(initial["settings"] as? [String: Any])))
        let proof: [String: Any] = ["taskId": id, "attempts": attempts, "frames": before.mapValues { NSCoder.string(for: $0) }, "originalProjectsTasksSettingsPreserved": true]
        try JSONSerialization.data(withJSONObject: proof, options: [.prettyPrinted, .sortedKeys]).write(to: evidence.appendingPathComponent("search-status-readback.json"))
        record("Search status 07 final quiet toolbar")
    }


    func testQuietBackgroundRefreshAndSearchAppearanceContinuation() async throws {
        let file = URL(fileURLWithPath: "/tmp/followthrough-xctest-evidence/search-status-fixture.json")
        guard let recordedData = try? Data(contentsOf: file),
              let recorded = try? JSONSerialization.jsonObject(with: recordedData) as? [String: String],
              let id = recorded["taskId"], let title = recorded["title"], let marker = recorded["marker"] else { throw XCTSkip("Requires an exact recorded isolated fixture.") }
        func workspace(_ mutation: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: URL(string: "http://localhost:4318/api/workspace")!)
            request.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
            if var body = mutation {
                body["requestId"] = UUID().uuidString
                request.httpMethod = "POST"
                request.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let state = try await workspace()
        guard let task = (state["tasks"] as? [[String: Any]])?.first(where: { $0["id"] as? String == id }), task["deletedAt"] as? String == nil, task["title"] as? String == title else { throw XCTSkip("The recorded fixture is no longer active.") }
        XCTAssertEqual(task["estimateMinutes"] as? Int, 15)
        _ = try await workspace(["action": "qa_search_status", "taskId": id, "delayMs": 0, "failures": 0, "refreshDelayMs": 10000])
        try launchAuthenticated()
        tapTab("Tasks")
        let filter = app.buttons["tasksFilter"]
        XCTAssertTrue(filter.exists)
        let before = filter.frame
        var fixture: [String: Any] = [:]
        for _ in 0..<30 {
            fixture = try await workspace(["action": "qa_search_status"])
            if fixture["pendingFetches"] as? Int ?? 0 > 0 { break }
            try await Task.sleep(for: .seconds(1))
        }
        XCTAssertGreaterThan(fixture["pendingFetches"] as? Int ?? 0, 0)
        XCTAssertFalse(app.buttons["workspaceSaveStatus"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["workspaceSavingProgress"].firstMatch.exists)
        XCTAssertEqual(filter.frame, before)
        record("Search status 06 dark background refresh remains invisible")
        _ = try await workspace(["action": "qa_search_status", "refreshDelayMs": 0])
        let attempts = try XCTUnwrap(fixture["attempts"] as? [[String: Any]])
        let failed = try XCTUnwrap(attempts.first { $0["outcome"] as? String == "503 before commit" })
        let failedID = try XCTUnwrap(failed["requestId"] as? String)
        XCTAssertTrue(attempts.contains { $0["requestId"] as? String == failedID && $0["outcome"] as? String == "saved" })
        let search = app.searchFields["Search"]
        if !search.exists { app.swipeDown() }
        search.tap()
        search.typeText("CAFENEEDLE" + marker + "\n")
        let excerpt = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS[cd] %@", "taskSearchExcerpt_" + id, "CafeNeedle" + marker)).firstMatch
        XCTAssertTrue(excerpt.waitForExistence(timeout: 5))
        record("Search status 08 dark original-input highlight")
        app.buttons["Close"].tap()
        _ = try await workspace(["action": "delete_task", "id": id])
        let proof: [String: Any] = ["taskId": id, "taskEstimateAfterBothSaves": 15, "attempts": attempts, "backgroundRefreshObserved": true, "filterFrameBeforeAndDuring": NSCoder.string(for: before)]
        try JSONSerialization.data(withJSONObject: proof, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: "/tmp/followthrough-xctest-evidence/search-status-readback.json"))
    }

    func testSaveStatusKeepsSettingsStationaryWhileSavingAndRetrying() async throws {
        // A temporary authenticated localhost wrapper supplies deterministic
        // delays/errors. No connected production session is used by this test.
        let workspaceURL = try XCTUnwrap(URL(string: "http://localhost:4318/api/workspace"))
        func api(_ body: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: workspaceURL)
            request.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
            request.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
            if let body {
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        var probe = URLRequest(url: workspaceURL)
        probe.httpMethod = "POST"
        probe.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
        probe.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
        probe.setValue("application/json", forHTTPHeaderField: "Content-Type")
        probe.httpBody = try JSONSerialization.data(withJSONObject: ["action": "qa_status_fixture", "delayMs": 0, "failures": 0])
        let (probeData, probeResponse) = try await URLSession.shared.data(for: probe)
        guard (probeResponse as? HTTPURLResponse)?.statusCode == 200,
              let check = try? JSONSerialization.jsonObject(with: probeData) as? [String: Any],
              check["fixture"] as? String == "stable-save-status"
        else { throw XCTSkip("Requires temporary local save-status wrapper.") }
        let initialResponse = try await api()
        let initial = try XCTUnwrap(initialResponse["settings"] as? [String: Any])
        let initialDays = try XCTUnwrap(initial["workDays"] as? [Int])
        XCTAssertEqual(initialDays, Array(0...6), "This focused local fixture starts with every weekday selected.")
        try launchAuthenticated()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))
        tapTab("Settings")
        let status = app.buttons["workspaceSaveStatus"]
        func waitStatus(_ value: String, timeout: TimeInterval = 40) {
            let progress = app.descendants(matching: .any)["workspaceSavingProgress"].firstMatch
            let predicate = NSPredicate { _, _ in
                if value == "All changes saved" { return !status.exists && !progress.exists }
                if value == "Saving changes…" { return progress.exists && !status.exists }
                return status.exists
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app)], timeout: timeout), .completed)
        }
        waitStatus("All changes saved")
        let rows = ["workStartPicker", "workEndPicker", "workDay_1", "workDay_2", "workSessionPicker", "breakLengthPicker"]
        func frames() -> [String: CGRect] {
            var result: [String: CGRect] = [:]
            for id in rows { result[id] = app.descendants(matching: .any)[id].firstMatch.frame }
            result["navigationBar"] = app.navigationBars.firstMatch.frame
            return result
        }
        let before = frames()
        func stationary(_ stage: String) {
            let after = frames()
            for (id, frame) in before {
                let now = after[id] ?? .zero
                XCTAssertEqual(now.minY, frame.minY, accuracy: 0.5, "\(id) moved vertically during \(stage)")
                XCTAssertEqual(now.minX, frame.minX, accuracy: 0.5, "\(id) moved horizontally during \(stage)")
                XCTAssertEqual(now.width, frame.width, accuracy: 0.5, "\(id) changed width during \(stage)")
                XCTAssertEqual(now.height, frame.height, accuracy: 0.5, "\(id) changed height during \(stage)")
            }
        }
        record("Stable save 01 idle settings")
        _ = try await api(["action": "qa_status_fixture", "delayMs": 8000, "failures": 0])
        app.buttons["workDay_1"].tap()
        waitStatus("Saving changes…", timeout: 5)
        stationary("first pending save")
        record("Stable save 02 saving settings stay stationary")
        app.buttons["workDay_2"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["workspaceSavingProgress"].firstMatch.exists, "The second weekday edit must occur while the first request is pending.")
        XCTAssertEqual(app.buttons["workDay_1"].value as? String, "Not selected")
        XCTAssertEqual(app.buttons["workDay_2"].value as? String, "Not selected")
        stationary("second tap while first save pending")
        record("Stable save 03 two weekday edits pending")
        waitStatus("All changes saved")
        stationary("both saves completed")
        let savedResponse = try await api()
        let savedDays = try XCTUnwrap(savedResponse["settings"] as? [String: Any])["workDays"] as? [Int]
        XCTAssertEqual(savedDays, [0, 3, 4, 5, 6])
        record("Stable save 04 both weekday edits saved")

        _ = try await api(["action": "qa_status_fixture", "delayMs": 2000, "failures": 1])
        app.buttons["workDay_3"].tap()
        waitStatus("Changes need attention", timeout: 10)
        stationary("failed save")
        XCTAssertFalse(app.staticTexts["QA simulated connection failure. Please retry."].exists, "The error must remain out of inline page content.")
        record("Stable save 05 attention without inline banner")
        status.tap()
        let error = app.staticTexts["QA simulated connection failure. Please retry."]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["1 change is saved on this device and waiting to sync."].exists)
        let retry = app.buttons["Retry"]
        XCTAssertTrue(retry.exists)
        let canRetry = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: retry)
        XCTAssertEqual(XCTWaiter.wait(for: [canRetry], timeout: 6), .completed)
        record("Stable save 06 error details and retry popover")
        _ = try await api(["action": "qa_status_fixture", "delayMs": 2000, "failures": 0])
        retry.tap()
        app.otherElements["PopoverDismissRegion"].tap()
        waitStatus("All changes saved", timeout: 15)
        stationary("retry completed")
        _ = try await api(["action": "qa_status_fixture", "delayMs": 2000, "failures": 0])
        for day in [1, 2, 3] { app.buttons["workDay_\(day)"].tap() }
        waitStatus("All changes saved", timeout: 15)
        stationary("initial settings restored")
        let restoredResponse = try await api()
        let restored = try XCTUnwrap(restoredResponse["settings"] as? [String: Any])
        XCTAssertEqual(restored["workDays"] as? [Int], initialDays)
        XCTAssertEqual(restored["workStart"] as? String, initial["workStart"] as? String)
        XCTAssertEqual(restored["workEnd"] as? String, initial["workEnd"] as? String)
        XCTAssertEqual(restored["maxBlockMinutes"] as? Int, initial["maxBlockMinutes"] as? Int)
        XCTAssertEqual(restored["breakMinutes"] as? Int, initial["breakMinutes"] as? Int)
        _ = try await api(["action": "qa_status_fixture", "delayMs": 0, "failures": 0])
        record("Stable save 07 restored idle settings")
    }

    func testConflictCalendarChecklistAndEventScope() async throws {
        // Use only the ignored, isolated loopback fixture credentials.
        let fixtureURL = URL(fileURLWithPath: "/Users/corymccabe/Documents/Codex/2026-09-08/https-app-usemotion-com-web-calendar/work/followthrough-native-local/native/local-session-ios.json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else { throw XCTSkip("Requires the isolated loopback calendar fixture.") }
        let fixtureSession = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as? [String: Any])
        let endpoint = try XCTUnwrap(URL(string: "http://localhost:4318/api/native/session"))
        var refresh = URLRequest(url: endpoint)
        refresh.httpMethod = "POST"
        refresh.setValue("application/json", forHTTPHeaderField: "Content-Type")
        refresh.httpBody = try JSONSerialization.data(withJSONObject: ["refreshToken": try XCTUnwrap(fixtureSession["refreshToken"] as? String)])
        let (sessionData, response) = try await URLSession.shared.data(for: refresh)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let session = try XCTUnwrap(JSONSerialization.jsonObject(with: sessionData) as? [String: Any])
        let token = try XCTUnwrap(session["accessToken"] as? String)
        var fixtureCheck = URLRequest(url: try XCTUnwrap(URL(string: "http://localhost:4318/api/native/calendars")))
        fixtureCheck.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (calendarData, _) = try await URLSession.shared.data(for: fixtureCheck)
        let calendarFixture = try XCTUnwrap(JSONSerialization.jsonObject(with: calendarData) as? [String: Any])
        guard (calendarFixture["outputCalendarId"] as? String) == "qa_primary" else { throw XCTSkip("Requires the temporary authenticated loopback calendar fixture.") }
        app.launchArguments += ["-AppleInterfaceStyle", "Dark"]
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = sessionData.base64EncodedString()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))
        tapTab("Settings")
        let conflicts = app.buttons["conflictCalendarPicker"]
        func reveal(_ element: XCUIElement) {
            for _ in 0..<12 {
                let bar = app.navigationBars.firstMatch
                if element.exists && element.isHittable && element.frame.minY >= bar.frame.maxY && element.frame.maxY < app.frame.maxY - 100 { return }
                app.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(element.isHittable)
        }
        reveal(conflicts)
        conflicts.tap()
        let selected = app.buttons["blockingCalendar_qa_google"]
        XCTAssertTrue(selected.waitForExistence(timeout: 10))
        XCTAssertEqual(app.switches.count, 0, "Calendar selection should use the readable checklist, not stacked switches.")
        XCTAssertFalse(app.buttons["newTask"].exists, "Pushed Settings pages should be free of the floating app tab bar.")
        XCTAssertTrue(app.staticTexts["calendar.qa@example.test"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["blockingCalendar_qa_primary"].firstMatch.exists)
        XCTAssertFalse(app.buttons["blockingCalendar_qa_primary"].exists, "Required primary must be a noninteractive selected row.")
        XCTAssertEqual(selected.value as? String, "Selected")
        record("Conflict calendars top checklist")

        func status() async throws -> [String: Any] {
            var request = URLRequest(url: try XCTUnwrap(URL(string: "http://localhost:4318/api/native/calendars")))
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        func waitForSelection(_ key: String, id: String, contains: Bool) async throws {
            for _ in 0..<40 {
                let values = try await status()[key] as? [String] ?? []
                if values.contains(id) == contains { return }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            XCTFail("The isolated server did not save the calendar choice.")
        }
        selected.tap()
        try await waitForSelection("selectedGoogle", id: "qa_google", contains: false)
        XCTAssertEqual(selected.value as? String, "Not selected")
        XCTAssertFalse(app.buttons["calendarOptions_qa_google"].exists)
        selected.tap()
        try await waitForSelection("selectedGoogle", id: "qa_google", contains: true)
        let options = app.buttons["calendarOptions_qa_google"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        XCTAssertTrue(app.buttons["Timed events only"].waitForExistence(timeout: 5))
        record("Conflict calendars scope menu")
        app.buttons["Timed events only"].tap()
        try await waitForSelection("ignoreAllDayGoogle", id: "qa_google", contains: true)
        XCTAssertEqual(options.value as? String, "Timed events only")
        options.tap()
        XCTAssertTrue(app.buttons["Timed & all-day events"].waitForExistence(timeout: 5))
        app.buttons["Timed & all-day events"].tap()
        try await waitForSelection("ignoreAllDayGoogle", id: "qa_google", contains: false)
        record("Conflict calendars scope saved")

        let failure = app.buttons["blockingCalendar_qa_failure"]
        reveal(failure)
        failure.tap()
        let error = app.staticTexts["QA simulated save failed. Try again."]
        XCTAssertTrue(error.waitForExistence(timeout: 8))
        XCTAssertEqual(failure.value as? String, "Not selected", "Failed saves must roll back the optimistic checkmark.")
        let final = app.buttons["blockingCalendar_qa_final"]
        reveal(final)
        XCTAssertTrue(final.isHittable)
        XCTAssertLessThan(final.frame.maxY, app.frame.maxY - 32)
        XCTAssertFalse(app.buttons["newTask"].exists)
        record("Conflict calendars bottom clear and failure rollback")
        final.tap()
        try await waitForSelection("selectedZoho", id: "qa_final", contains: true)
        final.tap()
        try await waitForSelection("selectedZoho", id: "qa_final", contains: false)
        let saved = try await status()
        XCTAssertTrue((saved["selectedGoogle"] as? [String] ?? []).contains("qa_primary"))
        record("Conflict calendars final selection restored")
    }

    func testCaptureEditingOriginalInputAndNavigation() throws {
        try launchAuthenticated()
        let marker = "Native UI proof " + String(UUID().uuidString.prefix(8))
        let original = marker + " for Local Studio. Keep this original sentence intact."
        let input = app.descendants(matching: .any)["captureInput"].firstMatch
        XCTAssertTrue(input.exists)
        input.tap()
        input.typeText(original)
        record("02 Capture entered")
        let submit = app.buttons["captureSubmit"]
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        record("03 Capture submitted")

        app.terminate()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))
        record("03b Capture persisted after relaunch")

        tapTab("Tasks")
        let search = app.searchFields.firstMatch
        if !search.exists {
            app.swipeDown()
            record("04 Search drawer revealed")
        }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(marker)
        record("04 Search original input")
        let task = app.buttons.matching(NSPredicate(format: "(label CONTAINS %@ OR label BEGINSWITH 'Review captured request,') AND NOT label BEGINSWITH 'Complete '", marker)).firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 20), "Captured task must appear in the server-backed task list.")
        record("04 Captured task")
        task.tap()
        XCTAssertTrue(app.navigationBars["Task details"].waitForExistence(timeout: 5))
        record("05 Task details")

        let title = app.descendants(matching: .any)["taskTitle"].firstMatch
        XCTAssertTrue(title.exists)
        title.tap()
        title.typeText("UI edit ")
        let editedTitle = (title.value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(editedTitle.contains("UI edit"))
        record("06 Edited title")
        app.buttons["closeTask"].tap()
        record("07 Edit saved")

        let editedTask = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT label BEGINSWITH 'Complete '", "UI edit")).firstMatch
        XCTAssertTrue(editedTask.waitForExistence(timeout: 20))
        editedTask.tap()
        XCTAssertEqual(app.descendants(matching: .any)["taskTitle"].firstMatch.value as? String, editedTitle)
        record("08 Reopened edited task")
        let source = app.staticTexts[original]
        scrollTo(source)
        XCTAssertEqual(source.label, original, "Task editing must retain the complete original input.")
        record("09 Original input retained")
        app.buttons["closeTask"].tap()
        record("10 Editor dismissed")

        tapTab("Projects")
        XCTAssertTrue(app.navigationBars["Your projects"].waitForExistence(timeout: 5))
        let project = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Local Studio")).firstMatch
        XCTAssertTrue(project.exists)
        project.tap()
        XCTAssertTrue(app.navigationBars["Local Studio"].waitForExistence(timeout: 5))
        record("11 Project tasks")

        tapTab("Settings")
        XCTAssertTrue(app.descendants(matching: .any)["workStartPicker"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["workEndPicker"].firstMatch.exists)
        XCTAssertFalse(app.buttons["Edit work hours"].exists)
        record("12 Inline work hours")

        tapTab("Today")
        app.buttons["New task"].tap()
        assertCaptureFocused()
        XCTAssertFalse(app.navigationBars["Quick capture"].exists)
        record("14 Focused Today capture")
        dismissCaptureByTappingOutside()
        record("15 Today restored")
    }

    func testProjectKeywordsAreEditableOptionalAndPersisted() async throws {
        try await verifyProjectKeywords(resumeExisting: false)
    }

    func testProjectKeywordPersistenceAndCaptureRouting() async throws {
        try await verifyProjectKeywords(resumeExisting: true)
    }

    private func verifyProjectKeywords(resumeExisting: Bool) async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://localhost:4318/api/workspace"))
        func workspace(_ mutation: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: endpoint)
            request.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
            if var body = mutation {
                body["requestId"] = UUID().uuidString
                request.httpMethod = "POST"
                request.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        var cleanupProbe = URLRequest(url: endpoint)
        cleanupProbe.httpMethod = "POST"
        cleanupProbe.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
        cleanupProbe.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
        cleanupProbe.setValue("application/json", forHTTPHeaderField: "Content-Type")
        cleanupProbe.httpBody = try JSONSerialization.data(withJSONObject: ["action": "delete_project", "id": "nonexistent_qa_" + UUID().uuidString, "requestId": UUID().uuidString])
        let (_, cleanupResponse) = try await URLSession.shared.data(for: cleanupProbe)
        guard (cleanupResponse as? HTTPURLResponse)?.statusCode == 200 else { throw XCTSkip("Requires isolated server with reversible project cleanup.") }
        let initial = try await workspace()
        let allProjects = try XCTUnwrap(initial["projects"] as? [[String: Any]])
        let existingFixture = allProjects.first { $0["name"] as? String == "Meta Note" }
        let marker: String
        if resumeExisting {
            guard let aliases = existingFixture?["aliases"] as? [String],
                  let custom = aliases.first(where: { $0.hasPrefix("Native keyword QA ") }),
                  custom.range(of: "^Native keyword QA [A-F0-9]{8}$", options: .regularExpression) != nil else { throw XCTSkip("Requires the uniquely marked unfinished keyword fixture.") }
            marker = String(custom.suffix(8))
        } else {
            guard existingFixture == nil else { throw XCTSkip("The exact Meta Note fixture name must be absent from the isolated workspace.") }
            marker = String(UUID().uuidString.prefix(8))
        }
        let initialProjects = resumeExisting ? allProjects.filter { $0["id"] as? String != existingFixture?["id"] as? String } : allProjects
        let defaults = ["MetaNote", "M N", "Minnow", "Meta Notes", "Metta Note"]
        try launchAuthenticated()
        tapTab("Projects")
        func keyword(_ value: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'projectKeyword_' AND value == %@", value)).firstMatch
        }
        func reveal(_ element: XCUIElement) {
            for _ in 0..<10 {
                // Keyboard AX bounds exclude the 44pt QuickType accessory.
                let keyboardTop = app.keyboards.allElementsBoundByIndex.first { $0.frame.height > 100 && $0.frame.minY >= 0 && $0.frame.minY < app.frame.maxY - 100 }.map { $0.frame.minY - 64 } ?? app.frame.maxY - 24
                if element.exists && element.isHittable && element.frame.minY >= 110 && element.frame.maxY <= keyboardTop - 8 { return }
                let top = max(app.frame.minY + 160, app.navigationBars.firstMatch.frame.maxY + 12)
                let bottom = keyboardTop - 24
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let high = origin.withOffset(CGVector(dx: app.frame.width / 2, dy: top + 12))
                let low = origin.withOffset(CGVector(dx: app.frame.width / 2, dy: bottom - 12))
                if element.exists && element.frame.minY < 110 { high.press(forDuration: 0.05, thenDragTo: low) }
                else { low.press(forDuration: 0.05, thenDragTo: high) }
            }
            record("Project keywords reveal failure")
            XCTAssertTrue(element.isHittable, "Keyword control must remain accessible above the keyboard.")
        }
        func newMetaNote() {
            app.buttons["projectOptions"].tap()
            app.buttons["newProject"].tap()
            let field = app.textFields["projectName"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["saveProject"].isEnabled)
            field.tap()
            field.typeText("Meta Note")
            for value in defaults {
                reveal(keyword(value))
                XCTAssertTrue(keyword(value).exists, "New projects should prefill the editable suggestion " + value)
            }
            reveal(keyword("Minnow"))
            XCTAssertTrue(app.staticTexts["Suggested"].firstMatch.exists)
        }
        func aliases(_ expected: [String], ordered: Bool = true) async throws -> [String: Any] {
            for _ in 0..<40 {
                let current = try await workspace()
                if let project = (current["projects"] as? [[String: Any]])?.first(where: { $0["name"] as? String == "Meta Note" }),
                   let saved = project["aliases"] as? [String],
                   ordered ? saved == expected : (saved.count == expected.count && Set(saved) == Set(expected)) { return project }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            XCTFail("The isolated server did not persist the exact keyword list.")
            return [:]
        }
        var project: [String: Any]
        let expected: [String]
        let exactSavedAliases: [String]
        if resumeExisting {
            project = try XCTUnwrap(existingFixture)
            exactSavedAliases = try XCTUnwrap(project["aliases"] as? [String])
            expected = exactSavedAliases
        } else {
        newMetaNote()
        record("Project keywords 01 new editable suggested defaults")
        app.buttons["cancelProject"].tap()
        app.buttons["Discard changes"].tap()
        let afterCancel = try await workspace()
        XCTAssertEqual((afterCancel["projects"] as? [[String: Any]])?.count, initialProjects.count)
        XCTAssertFalse((afterCancel["projects"] as? [[String: Any]] ?? []).contains { $0["name"] as? String == "Meta Note" })

        newMetaNote()
        let minnow = keyword("Minnow")
        reveal(minnow)
        let minnowID = minnow.identifier
        minnow.tap()
        minnow.typeText(" voice " + marker)
        let edited = try XCTUnwrap(app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", minnowID)).firstMatch.value as? String).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertNotEqual(edited, "Minnow")
        XCTAssertTrue(edited.contains(marker))
        let removeMetta = app.buttons["Remove keyword Metta Note"]
        reveal(removeMetta)
        removeMetta.tap()
        XCTAssertFalse(keyword("Metta Note").exists)
        let input = app.textFields["projectKeywordInput"]
        reveal(input)
        input.tap()
        let custom = "Native keyword QA " + marker
        input.typeText(custom)
        let add = app.buttons["projectKeywordAdd"]
        XCTAssertTrue(add.isEnabled)
        reveal(add)
        add.tap()
        XCTAssertTrue(keyword(custom).exists)
        reveal(input)
        input.tap()
        let pending = "Pending keyword QA " + marker
        input.typeText(pending)
        XCTAssertTrue(app.buttons["saveProject"].isEnabled, "A typed pending keyword is included when saving.")
        XCTAssertTrue(app.buttons["saveProject"].isHittable)
        let keyboard = try XCTUnwrap(app.keyboards.allElementsBoundByIndex.first { $0.frame.minY >= 0 && $0.frame.minY < app.frame.maxY - 100 })
        XCTAssertLessThan(input.frame.maxY, keyboard.frame.minY)
        record("Project keywords 02 edited removed custom and pending")
        app.buttons["saveProject"].tap()
        expected = ["MetaNote", "M N", edited, "Meta Notes", custom, pending]
        project = try await aliases(expected, ordered: false)
        exactSavedAliases = try XCTUnwrap(project["aliases"] as? [String])
        }
        let projectID = try XCTUnwrap(project["id"] as? String)
        let projectButton = app.buttons["openProject_" + projectID]
        reveal(projectButton)
        projectButton.tap()
        XCTAssertTrue(app.buttons["projectSettings"].waitForExistence(timeout: 5))
        func editProject() {
            app.buttons["projectSettings"].tap()
            XCTAssertTrue(app.buttons["editProject"].waitForExistence(timeout: 5))
            app.buttons["editProject"].tap()
            XCTAssertTrue(app.textFields["projectName"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["saveProject"].isEnabled, "Existing suggestions must not dirty the project on open.")
        }
        editProject()
        for value in expected { reveal(keyword(value)); XCTAssertTrue(keyword(value).exists) }
        XCTAssertFalse(keyword("Metta Note").exists, "A removed suggestion must stay removed after reopening.")
        reveal(keyword("Native keyword QA " + marker))
        record("Project keywords 03 exact aliases reopened")
        for value in expected {
            let remove = app.buttons["Remove keyword " + value]
            reveal(remove)
            remove.tap()
        }
        app.buttons["saveProject"].tap()
        project = try await aliases([])
        editProject()
        XCTAssertFalse(keyword("Minnow").exists)
        let suggestion = app.buttons["Add suggested keyword Minnow"]
        reveal(suggestion)
        XCTAssertFalse(app.buttons["saveProject"].isEnabled)
        record("Project keywords 04 existing empty suggestions optional")
        suggestion.tap()
        XCTAssertTrue(keyword("Minnow").exists)
        XCTAssertTrue(app.buttons["saveProject"].isEnabled)
        record("Project keywords 05 selected suggestion enables save")
        app.buttons["saveProject"].tap()
        project = try await aliases(["Minnow"])

        var capturedIDs: [String] = []
        func capture(_ source: String, expectedProject: String?) async throws {
            var request = URLRequest(url: try XCTUnwrap(URL(string: "http://localhost:4318/api/inbox")))
            request.httpMethod = "POST"
            request.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
            request.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["source": source, "requestId": UUID().uuidString])
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let result = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let tasks = try XCTUnwrap((result["result"] as? [String: Any])?["tasks"] as? [[String: Any]])
            XCTAssertEqual(tasks.count, 1)
            let task = try XCTUnwrap(tasks.first)
            XCTAssertEqual(task["projectId"] as? String, expectedProject)
            XCTAssertEqual(task["source"] as? String, source)
            capturedIDs.append(try XCTUnwrap(task["id"] as? String))
        }
        try await capture("Fix Minnow submission. Keyword routing QA " + marker, expectedProject: projectID)
        editProject()
        let removeMinnow = app.buttons["Remove keyword Minnow"]
        reveal(removeMinnow)
        removeMinnow.tap()
        app.buttons["saveProject"].tap()
        project = try await aliases([])
        editProject()
        XCTAssertFalse(keyword("Minnow").exists)
        reveal(app.buttons["Add suggested keyword Minnow"])
        XCTAssertFalse(app.buttons["saveProject"].isEnabled)
        record("Project keywords 06 removed suggestion stays optional")
        app.buttons["cancelProject"].tap()
        try await capture("Fix Minnow submission after removal. Keyword routing QA " + marker, expectedProject: nil)
        for id in capturedIDs { _ = try await workspace(["action": "delete_task", "id": id]) }
        _ = try await workspace(["action": "delete_project", "id": projectID, "expectedProject": project])
        let restored = try await workspace()
        XCTAssertTrue(NSArray(array: try XCTUnwrap(restored["projects"] as? [[String: Any]])).isEqual(to: initialProjects))
        let proof: [String: Any] = ["marker": marker, "projectID": projectID, "savedAliases": exactSavedAliases, "capturedTaskIDs": capturedIDs, "allOriginalProjectsPreserved": true, "fixtureRemoved": true]
        try JSONSerialization.data(withJSONObject: proof, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: "/tmp/followthrough-xctest-evidence/project-keywords-readback.json"))
        tapTab("Today")
    }

    func testCaptureFeedbackConfirmsBatchAndRecoversSafely() async throws {
        // Fixture control has its own PKCE session. Refreshing the app's session
        // from a second client would invalidate the token stored in its Keychain.
        let fixtureDirectory = URL(fileURLWithPath: "/Users/corymccabe/Documents/Codex/2026-09-08/https-app-usemotion-com-web-calendar/work/followthrough-project-tasks/04-capture-feedback")
        guard let controlData = try? Data(contentsOf: fixtureDirectory.appendingPathComponent("local-session-control.private.json")),
              let sessionData = try? Data(contentsOf: fixtureDirectory.appendingPathComponent("local-session-app.private.json")) else { throw XCTSkip("Requires separate isolated PKCE sessions for app and fixture control.") }
        let session = try XCTUnwrap(JSONSerialization.jsonObject(with: controlData) as? [String: Any])
        let token = try XCTUnwrap(session["accessToken"] as? String)
        let inboxURL = try XCTUnwrap(URL(string: "http://localhost:4318/api/native/inbox"))
        func fixture(_ config: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: inboxURL)
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            if let config {
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: ["qaCaptureFixture": config])
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        var probe = URLRequest(url: inboxURL)
        probe.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (probeData, probeResponse) = try await URLSession.shared.data(for: probe)
        guard (probeResponse as? HTTPURLResponse)?.statusCode == 200,
              let marker = try? JSONSerialization.jsonObject(with: probeData) as? [String: Any],
              marker["fixture"] as? String == "capture-receipt" else { throw XCTSkip("Requires temporary authenticated localhost capture fixture.") }
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = sessionData.base64EncodedString()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))
        let savedStatus = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !self.app.buttons["workspaceSaveStatus"].exists && !self.app.descendants(matching: .any)["workspaceSavingProgress"].firstMatch.exists
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [savedStatus], timeout: 30), .completed)
        tapTab("Tasks")
        let prefix = "Capture receipt QA " + String(UUID().uuidString.prefix(8)) + " "
        let input = app.descendants(matching: .any)["captureInput"].firstMatch
        func submitButton() -> XCUIElement {
            let query = app.buttons.matching(NSPredicate(format: "identifier == 'captureSubmit'"))
            return query.allElementsBoundByIndex.first { $0.isHittable } ?? query.firstMatch
        }
        func stabilizeInput() async throws {
            input.tap()
            var previous = CGRect.zero
            var stable = 0
            for _ in 0..<30 {
                let keyboard = app.keyboards.allElementsBoundByIndex.first { $0.frame.height > 100 && $0.frame.minY >= 0 && $0.frame.minY < app.frame.maxY - 100 }
                let frame = submitButton().frame
                if keyboard != nil && frame == previous { stable += 1 } else { stable = 0 }
                if stable >= 2 { return }
                previous = frame
                try await Task.sleep(nanoseconds: 300_000_000)
            }
            XCTFail("Capture controls did not settle above the software keyboard.")
        }
        func begin(_ source: String, mode: String, delay: Int) async throws {
            _ = try await fixture(["source": source, "mode": mode, "delayMs": delay])
            app.buttons["newTask"].tap()
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Close capture"].exists, "iOS dismisses capture by tapping outside the card.")
            try await stabilizeInput()
            XCTAssertFalse(submitButton().isEnabled, "An empty request must not submit.")
            input.typeText(source)
            try await stabilizeInput()
            XCTAssertTrue(submitButton().isEnabled)
            submitButton().tap()
            XCTAssertTrue(app.staticTexts[source].waitForExistence(timeout: 5), "The original request must remain visible during capture.")
            XCTAssertTrue(app.descendants(matching: .any)["captureReceipt"].firstMatch.exists, "Submission must keep the overlay over the current page.")
            XCTAssertFalse(app.navigationBars["Task details"].exists)
        }
        func confirmed(_ source: String) async throws -> [String: Any] {
            XCTAssertTrue(app.staticTexts["3 tasks added"].waitForExistence(timeout: 20))
            XCTAssertEqual(app.buttons["captureReview"].label, "Review all 3 tasks")
            XCTAssertFalse(app.navigationBars["Task details"].exists, "Review must stay optional.")
            XCTAssertTrue(app.staticTexts[source].exists)
            let state = try await fixture()
            let attempts = try XCTUnwrap(state["attempts"] as? [[String: Any]]).filter { $0["source"] as? String == source }
            XCTAssertFalse(attempts.isEmpty)
            let requestIDs = Set(attempts.compactMap { $0["requestId"] as? String })
            XCTAssertEqual(requestIDs.count, 1, "Every retry must reuse the durable request ID.")
            let group = try XCTUnwrap(attempts.first?["group"] as? String)
            let tasks = try XCTUnwrap(state["tasks"] as? [[String: Any]]).filter { $0["source"] as? String == source }
            XCTAssertEqual(tasks.count, 4, "Three captured tasks plus one unrelated same-source decoy must exist once each.")
            let batch = tasks.filter { $0["captureGroupId"] as? String == group }
            XCTAssertEqual(batch.count, 3)
            XCTAssertEqual(batch.compactMap { $0["captureIndex"] as? Int }.sorted(), [0, 1, 2])
            return ["source": source, "attempts": attempts, "tasks": tasks]
        }
        var evidence: [[String: Any]] = []
        let success = prefix + "success"
        try await begin(success, mode: "success", delay: 8000)
        XCTAssertTrue(app.staticTexts["Adding to your plan…"].exists)
        record("Capture receipt 01 sending retains request")
        evidence.append(try await confirmed(success))
        record("Capture receipt 02 exact batch count optional review")
        app.buttons["captureReview"].tap()
        let firstBatch = try XCTUnwrap(evidence.last?["tasks"] as? [[String: Any]])
        let group = try XCTUnwrap((evidence.last?["attempts"] as? [[String: Any]])?.first?["group"] as? String)
        for task in firstBatch where task["captureGroupId"] as? String == group {
            XCTAssertTrue(app.buttons["capturedTask_" + (task["id"] as? String ?? "")].exists)
        }
        XCTAssertTrue(app.buttons["captureDone"].isHittable)
        XCTAssertGreaterThanOrEqual(app.buttons["captureDone"].frame.minY, app.frame.minY)
        XCTAssertLessThanOrEqual(app.buttons["captureDone"].frame.maxY, app.frame.maxY - 24)
        record("Capture receipt 03 optional review list")
        app.buttons["captureReview"].tap()
        app.buttons["captureAnother"].tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        try await stabilizeInput()
        XCTAssertFalse(submitButton().isEnabled)
        dismissCaptureByTappingOutside()
        XCTAssertTrue(app.navigationBars["Your tasks"].exists)

        for mode in ["network", "partial", "missing"] {
            let source = prefix + mode
            try await begin(source, mode: mode, delay: 1000)
            XCTAssertTrue(app.staticTexts["Saved on this device"].waitForExistence(timeout: 15))
            XCTAssertFalse(app.staticTexts["3 tasks added"].exists, "An unconfirmed or failed response must never report success.")
            XCTAssertTrue(app.staticTexts[source].exists)
            XCTAssertTrue(app.buttons["captureRetry"].exists)
            record("Capture receipt 04 queued " + mode)
            _ = try await fixture(["source": source, "mode": "success", "delayMs": 1000])
            app.buttons["captureRetry"].tap()
            evidence.append(try await confirmed(source))
            record("Capture receipt 05 safe retry " + mode)
            app.buttons["captureDone"].tap()
            waitForCaptureDismissal()
            XCTAssertTrue(app.navigationBars["Your tasks"].exists, "Done must return to the same underlying page.")
        }
        let rejected = prefix + "rejected"
        try await begin(rejected, mode: "rejected", delay: 1000)
        XCTAssertTrue(app.buttons["captureEdit"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts[rejected].exists)
        XCTAssertFalse(app.staticTexts["3 tasks added"].exists)
        record("Capture receipt 06 rejected request offers edit")
        app.buttons["captureEdit"].tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        try await stabilizeInput()
        XCTAssertEqual(input.value as? String, rejected)
        record("Capture receipt 07 edit preserves original source")
        dismissCaptureByTappingOutside()
        let finalFixture = try await fixture()
        let finalTasks = try XCTUnwrap(finalFixture["tasks"] as? [[String: Any]])
        XCTAssertFalse(finalTasks.contains { $0["source"] as? String == rejected })
        let directory = URL(fileURLWithPath: "/tmp/followthrough-xctest-evidence")
        try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("capture-receipt-readback.json"))
        for task in finalTasks where (task["source"] as? String)?.hasPrefix(prefix) == true {
            var request = URLRequest(url: try XCTUnwrap(URL(string: "http://localhost:4318/api/workspace")))
            request.httpMethod = "POST"
            request.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
            request.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["action": "delete_task", "id": try XCTUnwrap(task["id"] as? String), "requestId": UUID().uuidString])
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }
        app.terminate()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))
    }

    func testProjectsAreAlphabeticalAcrossGridListAndPickers() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://localhost:4318/api/workspace"))
        func workspace(_ mutation: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: endpoint)
            request.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
            if var body = mutation {
                body["requestId"] = UUID().uuidString
                request.httpMethod = "POST"
                request.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        // This isolated regression requires reversible fixture cleanup. Older
        // local server builds predate delete_project and must skip before seeding.
        var cleanupProbe = URLRequest(url: endpoint)
        cleanupProbe.httpMethod = "POST"
        cleanupProbe.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
        cleanupProbe.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
        cleanupProbe.setValue("application/json", forHTTPHeaderField: "Content-Type")
        cleanupProbe.httpBody = try JSONSerialization.data(withJSONObject: ["action": "delete_project", "id": "nonexistent_qa_" + UUID().uuidString, "requestId": UUID().uuidString])
        let (_, cleanupResponse) = try await URLSession.shared.data(for: cleanupProbe)
        guard (cleanupResponse as? HTTPURLResponse)?.statusCode == 200 else {
            throw XCTSkip("Requires isolated server with project-deletion support for reversible fixture cleanup.")
        }
        let initial = try await workspace()
        let originalProjects = try XCTUnwrap(initial["projects"] as? [[String: Any]])
        let marker = String(UUID().uuidString.prefix(8))
        let names = ["Aardvark QA " + marker, "birch QA " + marker, "Cedar QA " + marker, "dahlia QA " + marker]
        var ids = Array(repeating: "", count: names.count)
        // Deliberately insert in a different order from either alphabetic case ordering.
        for index in [3, 1, 2, 0] {
            let response = try await workspace(["action": "create_project", "project": ["name": names[index], "color": "#4169FF"]])
            let result = try XCTUnwrap(response["result"] as? [String: Any])
            ids[index] = try XCTUnwrap((result["project"] as? [String: Any])?["id"] as? String)
        }
        let taskName = "Alphabetical project QA " + marker
        let createdTask = try await workspace(["action": "create_task", "task": ["title": taskName, "source": taskName, "priority": "top", "status": "ready", "estimateMinutes": 30, "remainingMinutes": 30, "projectId": ids[2]]])
        let taskResult = try XCTUnwrap(createdTask["result"] as? [String: Any])
        let taskID = try XCTUnwrap((taskResult["task"] as? [String: Any])?["id"] as? String)
        try launchAuthenticated()
        tapTab("Projects")
        let wasList = app.descendants(matching: .any)["projectsList"].firstMatch.exists
        func layout(_ name: String) {
            app.buttons["projectOptions"].tap()
            app.buttons[name].tap()
        }
        func verifyProjectFrames(_ expectedIDs: [String], grid: Bool) {
            let buttons = expectedIDs.map { app.buttons["openProject_" + $0] }
            for button in buttons { XCTAssertTrue(button.waitForExistence(timeout: 5)); XCTAssertTrue(button.isHittable) }
            for index in 1..<buttons.count {
                let previous = buttons[index - 1].frame, current = buttons[index].frame
                if grid && abs(previous.minY - current.minY) < 2 {
                    XCTAssertLessThan(previous.minX, current.minX)
                } else { XCTAssertLessThan(previous.minY, current.minY) }
            }
        }
        func verifyMenuOrder(_ expectedNames: [String]) {
            let buttons = expectedNames.map { app.buttons[$0] }
            for button in buttons { XCTAssertTrue(button.waitForExistence(timeout: 5)); XCTAssertTrue(button.isHittable) }
            for index in 1..<buttons.count { XCTAssertLessThan(buttons[index - 1].frame.minY, buttons[index].frame.minY) }
        }
        layout("Grid")
        verifyProjectFrames(ids, grid: true)
        record("Alphabetical projects 01 grid mixed case")
        layout("List")
        verifyProjectFrames(ids, grid: false)
        record("Alphabetical projects 02 list mixed case")
        tapTab("Tasks")
        app.buttons["tasksFilter"].tap()
        verifyMenuOrder(names)
        record("Alphabetical projects 03 task filter order")
        app.buttons[names[2]].tap()
        let task = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT label BEGINSWITH 'Complete '", taskName)).firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 10), "The selected project filter must show its assigned task.")
        task.tap()
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Project, Project'")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        verifyMenuOrder(names)
        record("Alphabetical projects 04 task assignment order")
        app.buttons[names[2]].tap()
        app.buttons["closeTask"].tap()

        // The selected filter is ID based: a server rename must reorder its label,
        // retain that selection, and keep the existing task assigned to the same ID.
        let renamed = "Acacia QA " + marker
        _ = try await workspace(["action": "update_project", "id": ids[2], "project": ["name": renamed]])
        tapTab("Projects")
        let renamedLabel = app.staticTexts[renamed]
        XCTAssertTrue(renamedLabel.waitForExistence(timeout: 30))
        let renamedIDs = [ids[0], ids[2], ids[1], ids[3]]
        verifyProjectFrames(renamedIDs, grid: false)
        record("Alphabetical projects 05 rename reorders live list")
        layout("Grid")
        verifyProjectFrames(renamedIDs, grid: true)
        record("Alphabetical projects 06 rename reorders grid")
        tapTab("Tasks")
        XCTAssertTrue(task.waitForExistence(timeout: 5), "Renaming the selected project must preserve its task filter.")
        app.buttons["tasksFilter"].tap()
        verifyMenuOrder([names[0], renamed, names[1], names[3]])
        record("Alphabetical projects 07 renamed filter remains selected")
        app.buttons[renamed].tap()
        task.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[renamed].exists)
        picker.tap()
        verifyMenuOrder([names[0], renamed, names[1], names[3]])
        record("Alphabetical projects 08 renamed assignment remains selected")
        app.buttons[renamed].tap()
        app.buttons["closeTask"].tap()
        let finalState = try await workspace()
        let finalTask = try XCTUnwrap((finalState["tasks"] as? [[String: Any]])?.first { $0["id"] as? String == taskID })
        XCTAssertEqual(finalTask["projectId"] as? String, ids[2])
        app.buttons["tasksFilter"].tap()
        app.buttons["All projects"].tap()
        tapTab("Projects")
        if wasList { layout("List") }
        _ = try await workspace(["action": "delete_task", "id": taskID])
        for id in ids { _ = try await workspace(["action": "delete_project", "id": id]) }
        let restored = try await workspace()
        let restoredProjects = try XCTUnwrap(restored["projects"] as? [[String: Any]])
        XCTAssertTrue(NSArray(array: restoredProjects).isEqual(to: originalProjects), "The isolated workspace's pre-existing projects must remain unchanged.")
        record("Alphabetical projects 09 fixture cleanup")
    }

    func testProjectDraftProtectionAndTaskAutosave() async throws {
        try await verifyEditorControls(includeProjects: true)
    }

    func testTaskEditorAutosavesWhileOpen() async throws {
        try await verifyEditorControls(includeProjects: false)
    }

    func testTaskEditorPreservesNonPresetDurationsUntilEdited() async throws {
        for (estimate, remaining) in [(90, 45), (75, 30), (120, 17)] {
            app.terminate()
            try await verifyEditorControls(includeProjects: false, estimate: estimate, remaining: remaining)
        }
    }

    private func verifyEditorControls(includeProjects: Bool, estimate: Int = 30, remaining: Int = 30) async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://localhost:4318/api/workspace"))
        func workspace(_ mutation: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: endpoint)
            request.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
            if var body = mutation {
                body["requestId"] = UUID().uuidString
                request.httpMethod = "POST"
                request.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let initial = try await workspace()
        let initialProjects = try XCTUnwrap(initial["projects"] as? [[String: Any]])
        let originalProject = try XCTUnwrap(initialProjects.first { $0["name"] as? String == "Local Studio" })
        let projectID = try XCTUnwrap(originalProject["id"] as? String)
        let originalName = try XCTUnwrap(originalProject["name"] as? String)
        let marker = String(UUID().uuidString.prefix(8))
        let taskName = "Editor controls QA " + marker
        let created = try await workspace(["action": "create_task", "task": ["title": taskName, "source": taskName, "priority": "top", "status": "ready", "estimateMinutes": estimate, "remainingMinutes": remaining]])
        let result = try XCTUnwrap(created["result"] as? [String: Any])
        let taskID = try XCTUnwrap((result["task"] as? [String: Any])?["id"] as? String)
        let originalTask = try XCTUnwrap(result["task"] as? [String: Any])
        XCTAssertEqual(originalTask["estimateMinutes"] as? Int, estimate)
        XCTAssertEqual(originalTask["remainingMinutes"] as? Int, remaining)
        func project() async throws -> [String: Any] {
            let current = try await workspace()
            return try XCTUnwrap((current["projects"] as? [[String: Any]])?.first { $0["id"] as? String == projectID })
        }
        func waitProjectName(_ expected: String) async throws {
            for _ in 0..<40 {
                if try await project()["name"] as? String == expected { return }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            XCTFail("Project name was not saved exactly to the isolated server.")
        }
        func task() async throws -> [String: Any] {
            let current = try await workspace()
            return try XCTUnwrap((current["tasks"] as? [[String: Any]])?.first { $0["id"] as? String == taskID })
        }
        func waitTaskName(_ expected: String) async throws {
            for _ in 0..<40 {
                if try await task()["title"] as? String == expected { return }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            XCTFail("Task title was not saved exactly to the isolated server.")
        }
        func append(_ suffix: String, to field: XCUIElement) -> String {
            field.tap()
            field.typeText(suffix)
            let value = field.value as? String ?? ""
            XCTAssertTrue(value.contains(marker))
            return value
        }
        try launchAuthenticated()
        if includeProjects {
        tapTab("Projects")
        app.buttons["openProject_" + projectID].tap()
        XCTAssertTrue(app.buttons["projectSettings"].waitForExistence(timeout: 5))
        app.buttons["projectSettings"].tap()
        XCTAssertTrue(app.buttons["editProject"].waitForExistence(timeout: 5))
        app.buttons["editProject"].tap()
        let projectField = app.textFields["projectName"]
        let saveProject = app.buttons["saveProject"]
        let cancelProject = app.buttons["cancelProject"]
        XCTAssertTrue(projectField.waitForExistence(timeout: 5))
        XCTAssertEqual(projectField.value as? String, originalName)
        XCTAssertFalse(saveProject.isEnabled)
        record("Editor controls 01 existing project unchanged")
        let draftName = append(" QA " + marker, to: projectField)
        XCTAssertTrue(saveProject.isEnabled)
        record("Editor controls 02 project check enabled")
        cancelProject.tap()
        XCTAssertTrue(app.alerts["Discard your changes?"].waitForExistence(timeout: 5))
        app.buttons["Keep editing"].tap()
        XCTAssertEqual(projectField.value as? String, draftName)
        record("Editor controls 03 project keep editing retained")
        cancelProject.tap()
        app.buttons["Discard changes"].tap()
        XCTAssertTrue(projectField.waitForNonExistence(timeout: 5))
        let discardedProject = try await project()
        XCTAssertEqual(discardedProject["name"] as? String, originalName)
        app.buttons["projectSettings"].tap()
        XCTAssertTrue(app.buttons["editProject"].waitForExistence(timeout: 5))
        app.buttons["editProject"].tap()
        XCTAssertTrue(projectField.waitForExistence(timeout: 5))
        XCTAssertFalse(saveProject.isEnabled)
        let savedName = append(" saved " + marker, to: projectField)
        XCTAssertTrue(saveProject.isEnabled)
        saveProject.tap()
        XCTAssertTrue(projectField.waitForNonExistence(timeout: 5))
        try await waitProjectName(savedName)
        app.buttons["projectSettings"].tap()
        XCTAssertTrue(app.buttons["editProject"].waitForExistence(timeout: 5))
        app.buttons["editProject"].tap()
        XCTAssertTrue(projectField.waitForExistence(timeout: 5))
        XCTAssertEqual(projectField.value as? String, savedName)
        XCTAssertFalse(saveProject.isEnabled)
        record("Editor controls 04 project saved and reopened unchanged")
        cancelProject.tap()
        _ = try await workspace(["action": "update_project", "id": projectID, "project": ["name": originalName]])
        let restoredProject = try await project()
        XCTAssertTrue(NSDictionary(dictionary: restoredProject).isEqual(to: originalProject), "Restore every fixture project field exactly.")
        app.navigationBars.firstMatch.buttons["BackButton"].tap()
        XCTAssertTrue(app.buttons["projectOptions"].waitForExistence(timeout: 5))
        app.buttons["projectOptions"].tap()
        app.buttons["newProject"].tap()
        XCTAssertTrue(app.navigationBars["New project"].waitForExistence(timeout: 5))
        XCTAssertFalse(saveProject.isEnabled)
        record("Editor controls 05 new project empty check disabled")
        projectField.tap()
        let newName = "Do not create QA " + marker
        projectField.typeText(newName)
        XCTAssertTrue(saveProject.isEnabled)
        record("Editor controls 06 new project valid check enabled")
        cancelProject.tap()
        app.buttons["Discard changes"].tap()
        XCTAssertTrue(app.navigationBars["New project"].waitForNonExistence(timeout: 5))
        let afterNew = try await workspace()
        let projects = try XCTUnwrap(afterNew["projects"] as? [[String: Any]])
        XCTAssertEqual(projects.count, initialProjects.count)
        XCTAssertFalse(projects.contains { $0["name"] as? String == newName })

        }

        tapTab("Tasks")
        func taskRow(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND NOT label BEGINSWITH 'Complete '", name)).firstMatch
        }
        XCTAssertTrue(taskRow(taskName).waitForExistence(timeout: 20))
        taskRow(taskName).tap()
        let titleField = app.descendants(matching: .any)["taskTitle"].firstMatch
        let close = app.buttons["closeTask"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["saveTask"].exists)
        record("Editor controls 07 task unchanged")
        close.tap()
        XCTAssertTrue(titleField.waitForNonExistence(timeout: 5))
        let viewedTask = try await task()
        XCTAssertTrue(NSDictionary(dictionary: viewedTask).isEqual(to: originalTask), "Viewing details must not write any task fields.")

        taskRow(taskName).tap()
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        titleField.tap()
        titleField.typeText("x")
        let temporary = try XCTUnwrap(titleField.value as? String)
        try await waitTaskName(temporary)
        XCTAssertTrue(titleField.exists)
        titleField.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(titleField.value as? String, taskName)
        try await waitTaskName(taskName)
        let savedTitle = append(" saved " + marker, to: titleField).trimmingCharacters(in: .whitespacesAndNewlines)
        close.tap()
        XCTAssertTrue(titleField.waitForNonExistence(timeout: 5))
        try await waitTaskName(savedTitle)
        XCTAssertTrue(taskRow(savedTitle).waitForExistence(timeout: 5))
        taskRow(savedTitle).tap()
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        XCTAssertEqual(titleField.value as? String, savedTitle)
        record("Editor controls 08 task autosaved and reopened")
        close.tap()
        let savedTask = try await task()
        XCTAssertEqual(savedTask["estimateMinutes"] as? Int, estimate, "Saving a title edit must preserve the estimate.")
        XCTAssertEqual(savedTask["remainingMinutes"] as? Int, remaining, "Saving a title edit must preserve logged progress.")
        _ = try await workspace(["action": "update_task", "id": taskID, "task": ["title": taskName, "expectedUpdatedAt": try XCTUnwrap(savedTask["updatedAt"] as? String)]])
        _ = try await workspace(["action": "delete_task", "id": taskID])
        record("Editor controls 09 fixtures restored")
    }

    func testCaptureOverCurrentPagePreservesNavigationAndDraft() async throws {
        try await verifyCaptureNavigation(tabs: true)
    }

    func testInlineTodayCapturePreservesDraftAndSubmission() async throws {
        try await verifyCaptureNavigation(tabs: false)
    }

    private func verifyCaptureNavigation(tabs: Bool) async throws {
        // Capture and readback use only the authenticated isolated loopback
        // workspace. Remove only the uniquely marked QA tasks after validation.
        let endpoint = try XCTUnwrap(URL(string: "http://localhost:4318/api/workspace"))
        func workspace(_ mutation: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: endpoint)
            request.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
            if var body = mutation {
                body["requestId"] = UUID().uuidString
                request.httpMethod = "POST"
                request.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let initial = try await workspace()
        let localStudio = try XCTUnwrap((initial["projects"] as? [[String: Any]])?.first { $0["name"] as? String == "Local Studio" })
        let studioID = try XCTUnwrap(localStudio["id"] as? String)
        try launchAuthenticated()
        let prefix = "Capture over current page " + String(UUID().uuidString.prefix(8))
        let input = app.descendants(matching: .any)["captureInput"].firstMatch

        func validateAndRemove(_ source: String) async throws {
            var matches: [[String: Any]] = []
            for _ in 0..<40 {
                let current = try await workspace()
                matches = (current["tasks"] as? [[String: Any]] ?? []).filter { $0["source"] as? String == source }
                if matches.count == 1 { break }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            XCTAssertEqual(matches.count, 1, "Each UI submission must reach the isolated server exactly once.")
            let id = try XCTUnwrap(matches.first?["id"] as? String)
            _ = try await workspace(["action": "delete_task", "id": id])
        }

        func captureSubmit() -> XCUIElement {
            let query = app.buttons.matching(NSPredicate(format: "identifier == %@", "captureSubmit"))
            return query.allElementsBoundByIndex.first { $0.isHittable } ?? query.firstMatch
        }
        func visibleKeyboard() -> XCUIElement? {
            app.keyboards.allElementsBoundByIndex.first { keyboard in
                let frame = keyboard.frame
                return frame.height > 100 && frame.minY >= 0 && frame.minY < app.frame.maxY - 100
            }
        }
        func stabilizeCapture() async throws {
            input.tap()
            for _ in 0..<40 {
                if visibleKeyboard() != nil { break }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            XCTAssertNotNil(visibleKeyboard(), "A keyboard preview outside the screen is insufficient for a stable tap target.")
            var previous: [CGRect] = []
            var stableObservations = 0
            for _ in 0..<10 {
                let frames = [input.frame, captureSubmit().frame]
                if frames == previous { stableObservations += 1 } else { stableObservations = 0 }
                if stableObservations >= 2 { return }
                previous = frames
                try await Task.sleep(nanoseconds: 300_000_000)
            }
            XCTFail("Capture control frames did not stabilize after the keyboard appeared.")
        }
        func tapCenter(_ target: XCUIElement) {
            let frame = target.frame
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        }
        func capture(_ name: String, title: String, inline: Bool = false) async throws {
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
            record("Capture page 01 before " + name)
            if inline { input.tap() } else { app.buttons["newTask"].tap() }
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Close capture"].exists, "iOS dismisses capture by tapping outside the card.")
            try await stabilizeCapture()
            XCTAssertFalse(app.navigationBars["Quick capture"].exists)
            let source = prefix + " — " + name + ". This is isolated UI verification."
            input.typeText(source)
            XCTAssertEqual(input.value as? String, source)
            try await stabilizeCapture()
            let submit = captureSubmit()
            XCTAssertTrue(submit.isHittable && submit.isEnabled)
            XCTAssertLessThanOrEqual(submit.frame.maxY, try XCTUnwrap(visibleKeyboard()).frame.minY, "Submit must remain above the keyboard.")
            record("Capture page 02 overlay " + name)
            try await stabilizeCapture()
            dismissCaptureByTappingOutside()
            record("Capture page 02b after close tap " + name)
            waitForCaptureDismissal()
            XCTAssertTrue(app.navigationBars[title].exists, "Cancel must return to the same page, including a pushed project.")
            let afterCancel = try await workspace()
            XCTAssertFalse((afterCancel["tasks"] as? [[String: Any]] ?? []).contains { $0["source"] as? String == source }, "Closing capture must not submit its draft.")
            record("Capture page 03 cancelled " + name)
            if inline { input.tap() } else { app.buttons["newTask"].tap() }
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Close capture"].exists, "iOS dismisses capture by tapping outside the card.")
            try await stabilizeCapture()
            XCTAssertEqual(input.value as? String, source, "Cancel must preserve the draft when the capture is reopened.")
            tapCenter(captureSubmit())
            XCTAssertTrue(app.buttons["captureDone"].waitForExistence(timeout: 20))
            app.buttons["captureDone"].tap()
            waitForCaptureDismissal()
            XCTAssertTrue(app.navigationBars[title].exists, "Successful capture must keep the same underlying page.")
            XCTAssertFalse(app.navigationBars["Task details"].exists, "Adding a task must not force task review.")
            record("Capture page 04 submitted " + name)
            try await validateAndRemove(source)
        }
        if tabs {
            tapTab("Tasks")
            try await capture("Tasks", title: "Your tasks")
            tapTab("Projects")
            try await capture("Projects", title: "Your projects")
            tapTab("Settings")
            try await capture("Settings", title: "Settings")
            tapTab("Projects")
            let project = app.buttons["openProject_" + studioID]
            XCTAssertTrue(project.waitForExistence(timeout: 5))
            project.tap()
            try await capture("Pushed project", title: "Local Studio")
        } else {
            tapTab("Today")
            let todayTitle = app.navigationBars.firstMatch.identifier
            try await capture("Inline Today", title: todayTitle, inline: true)
        }
    }

    func testFocusedCaptureFiltersInlineSettingsAndInvalidTaskEdit() throws {
        try launchAuthenticated()
        let input = app.descendants(matching: .any)["captureInput"].firstMatch
        for attempt in 1...2 {
            input.tap()
            assertCaptureFocused()
            record("Repeated inline capture focus \(attempt)")
            dismissCaptureByTappingOutside()
            waitForCaptureDismissal()
            XCTAssertTrue(input.isHittable)
        }
        tapTab("Settings")
        let localWorkspace = app.staticTexts["Local test workspace"]
        scrollTo(localWorkspace)
        XCTAssertTrue(localWorkspace.exists)

        app.buttons["newTask"].tap()
        assertCaptureFocused()
        XCTAssertFalse(app.navigationBars["Quick capture"].exists)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "The shared capture overlay must receive keyboard focus.")
        let draft = "Unsaved focus draft " + String(UUID().uuidString.prefix(8))
        input.typeText(draft)
        record("Focus capture from Settings")
        dismissCaptureByTappingOutside()
        XCTAssertTrue(app.buttons["newTask"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Settings"].exists, "Closing global capture must preserve the current Settings page.")
        XCTAssertFalse(input.exists, "Capture should close over Settings rather than reveal Today.")

        tapTab("Tasks")
        app.buttons["newTask"].tap()
        assertCaptureFocused()
        XCTAssertEqual(input.value as? String, draft, "Capture from another page must reuse the same draft.")
        record("Focus capture draft retained")
        dismissCaptureByTappingOutside()
        XCTAssertTrue(app.navigationBars["Your tasks"].exists, "Capture must return to the same Tasks page.")
        // Discard this view-local QA draft without submitting or changing a task.
        app.terminate()
        app.launch()
        XCTAssertTrue(input.waitForExistence(timeout: 20))

        tapTab("Tasks")
        let filter = app.buttons["tasksFilter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["taskProjectFilter"].firstMatch.exists, "Project filtering must live inside the toolbar menu.")
        XCTAssertFalse(app.switches["Show completed"].exists)
        filter.tap()
        let completed = app.buttons["Show completed"]
        XCTAssertTrue(completed.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["All projects"].exists)
        XCTAssertTrue(app.buttons["No project"].exists)
        XCTAssertTrue(app.buttons["Local Studio"].exists)
        completed.tap()
        filter.tap()
        XCTAssertTrue(completed.waitForExistence(timeout: 5))
        XCTAssertTrue(completed.isSelected || ["1", "On"].contains(completed.value as? String ?? ""), "Show completed must use a checked menu choice.")
        record("Tasks checked filter menu")
        completed.tap()
        for name in ["No project", "Local Studio", "All projects"] {
            filter.tap()
            XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 5))
            app.buttons[name].tap()
        }

        tapTab("Settings")
        let start = app.descendants(matching: .any)["workStartPicker"].firstMatch
        let end = app.descendants(matching: .any)["workEndPicker"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(end.exists)
        for picker in [start, end] {
            XCTAssertNotNil(picker.debugDescription.range(of: "\\b(AM|PM)\\b", options: .regularExpression), "Work hours must display AM/PM in the inline picker.")
        }
        XCTAssertTrue(app.descendants(matching: .any)["workSessionPicker"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["breakLengthPicker"].firstMatch.exists)
        XCTAssertFalse(app.buttons["Edit work hours"].exists)
        XCTAssertFalse(app.navigationBars["Work hours"].exists)
        XCTAssertFalse(app.staticTexts["Time zone"].exists)
        XCTAssertFalse(app.staticTexts["Synchronization"].exists)
        record("Settings inline AM PM work hours")
        let disconnect = app.buttons["Disconnect this device"]
        scrollTo(disconnect)
        XCTAssertLessThanOrEqual(disconnect.frame.maxY, app.buttons["newTask"].frame.minY - 8, "Settings content must scroll above the bottom bar.")
        record("Settings final row above navigation")

        tapTab("Tasks")
        let task = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Review native Followthrough,'")).firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 10), "The isolated local fixture must include its native review task.")
        task.tap()
        let close = app.buttons["closeTask"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let title = app.descendants(matching: .any)["taskTitle"].firstMatch
        title.tap()
        title.typeText(String(repeating: "x", count: 201))
        XCTAssertTrue(app.descendants(matching: .any)["taskSaveProblem"].firstMatch.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(app.buttons["Keep editing"].waitForExistence(timeout: 5))
        app.buttons["Keep editing"].tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(app.buttons["Discard changes"].waitForExistence(timeout: 5))
        app.buttons["Discard changes"].tap()
        XCTAssertTrue(app.navigationBars["Task details"].waitForNonExistence(timeout: 5))
        record("Invalid task edit safely discarded")
    }

    func testWorkHoursHalfHourChoices() async throws {
        // Read and mutate only the authenticated, isolated loopback workspace.
        let endpoint = try XCTUnwrap(URL(string: "http://localhost:4318/api/workspace"))
        func settings() async throws -> [String: Any] {
            var request = URLRequest(url: endpoint)
            request.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let workspace = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(workspace["settings"] as? [String: Any])
        }
        let initialSettings = try await settings()
        XCTAssertEqual(initialSettings["workStart"] as? String, "09:00")
        try launchAuthenticated()
        tapTab("Settings")
        let start = app.descendants(matching: .any)["workStartPicker"].firstMatch
        let end = app.descendants(matching: .any)["workEndPicker"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        XCTAssertTrue(app.buttons["9:00 AM"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["9:30 AM"].exists)
        XCTAssertTrue(app.buttons["10:00 AM"].exists)
        XCTAssertFalse(app.buttons["9:15 AM"].exists)
        XCTAssertFalse(app.buttons["9:45 AM"].exists)
        record("Half hour start choices")
        app.buttons["9:30 AM"].tap()
        XCTAssertTrue(start.label.contains("9:30 AM") || (start.value as? String ?? "").contains("9:30 AM"))
        var savedStart: String?
        for _ in 0..<40 {
            savedStart = try await settings()["workStart"] as? String
            if savedStart == "09:30" { break }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        XCTAssertEqual(savedStart, "09:30", "The chosen half hour must save to the isolated server.")
        record("Half hour start saved")
        start.tap()
        XCTAssertTrue(app.buttons["9:00 AM"].waitForExistence(timeout: 5))
        app.buttons["9:00 AM"].tap()
        for _ in 0..<40 {
            savedStart = try await settings()["workStart"] as? String
            if savedStart == "09:00" { break }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        XCTAssertEqual(savedStart, "09:00", "Restore the isolated fixture work hours after checking persistence.")
        end.tap()
        XCTAssertTrue(app.buttons["10:00 PM"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["9:30 PM"].exists)
        XCTAssertTrue(app.buttons["10:30 PM"].exists)
        XCTAssertFalse(app.buttons["10:15 PM"].exists)
        record("Half hour end choices")
        app.buttons["10:00 PM"].tap()
        let finalSettings = try await settings()
        XCTAssertEqual(finalSettings["workEnd"] as? String, "22:00")
        record("Half hour settings restored")
    }

    func testCompletedTasksFollowOutstandingInCompletionOrder() async throws {
        // Seed only the isolated loopback workspace. Never use a device's
        // connected production credentials or an externally hosted endpoint.
        let endpoint = try XCTUnwrap(URL(string: "http://localhost:4318/api/workspace"))
        func mutate(_ action: String, fields: [String: Any]) async throws -> [String: Any] {
            var body = fields
            body["action"] = action
            body["requestId"] = UUID().uuidString
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("http://localhost:4318", forHTTPHeaderField: "Origin")
            request.setValue("__sites_local_auth=1", forHTTPHeaderField: "Cookie")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = try XCTUnwrap(response as? HTTPURLResponse)
            XCTAssertEqual(http.statusCode, 200, "Loopback fixture mutation failed: " + (String(data: data, encoding: .utf8) ?? ""))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        let prefix = "Completion order " + String(UUID().uuidString.prefix(8))
        let outstandingName = prefix + " Outstanding"
        let completedNames = [prefix + " A", prefix + " B", prefix + " C"]
        var completedIDs: [String] = []
        for (name, priority) in zip(completedNames, ["medium", "top", "high"]) {
            let response = try await mutate("create_task", fields: ["task": ["title": name, "priority": priority, "status": "ready"]])
            let result = try XCTUnwrap(response["result"] as? [String: Any])
            let task = try XCTUnwrap(result["task"] as? [String: Any])
            completedIDs.append(try XCTUnwrap(task["id"] as? String))
        }
        _ = try await mutate("create_task", fields: ["task": ["title": outstandingName, "priority": "low", "status": "ready"]])
        for index in [1, 2, 0] {
            _ = try await mutate("update_task", fields: ["id": completedIDs[index], "task": ["status": "done"]])
            // Keep the server's millisecond completion timestamps distinct.
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        try launchAuthenticated()
        tapTab("Tasks")
        let search = app.searchFields.firstMatch
        if !search.exists { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(prefix + "\n")
        let filter = app.buttons["tasksFilter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        filter.tap()
        let showCompleted = app.buttons["Show completed"]
        XCTAssertTrue(showCompleted.waitForExistence(timeout: 5))
        showCompleted.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Compare task rows only after the keyboard is dismissed.")

        let expectedNames = [outstandingName, completedNames[0], completedNames[2], completedNames[1]]
        let rows = expectedNames.map { name in
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND NOT label BEGINSWITH 'Complete '", name)).firstMatch
        }
        for row in rows {
            XCTAssertTrue(row.waitForExistence(timeout: 20), "Every seeded task must appear when Show completed is enabled.")
            XCTAssertTrue(row.isHittable, "All four filtered task rows must be visible before comparing their order.")
        }
        record("Completed tasks follow outstanding by completion time")
        for index in 1..<rows.count {
            XCTAssertLessThan(rows[index - 1].frame.minY, rows[index].frame.minY, "Outstanding tasks must precede completed tasks, with newest completion first regardless of priority or creation order.")
        }

        filter.tap()
        XCTAssertTrue(showCompleted.waitForExistence(timeout: 5))
        showCompleted.tap()
        XCTAssertTrue(rows[0].waitForExistence(timeout: 5))
        for row in rows.dropFirst() {
            XCTAssertTrue(row.waitForNonExistence(timeout: 5), "Disabling Show completed must hide completed tasks.")
        }
        record("Completed tasks hidden with filter disabled")
    }

    func testProjectsTabLoadsAfterRefreshAndTabSwitches() throws {
        // Use a separate loopback session, preserving any existing localhost
        // simulator account and its cached workspace.
        app.launchArguments = ["-server", "http://127.0.0.1:4318", "-followthrough.projects.layout", "grid"]
        try launchAuthenticated()
        tapTab("Projects")

        for layout in ["Grid", "List"] {
            app.buttons["projectOptions"].tap()
            app.buttons[layout].tap()
            let project = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Local Studio")).firstMatch
            XCTAssertTrue(project.waitForExistence(timeout: 10))
            record("Projects regression " + layout)
            project.tap()

            let title = app.navigationBars["Local Studio"]
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            let task = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Studio: Review native Followthrough")).firstMatch
            XCTAssertTrue(task.waitForExistence(timeout: 10), "The selected project's tasks must load.")
            XCTAssertGreaterThanOrEqual(task.frame.minY, title.frame.maxY, "Task content must remain below the navigation title.")
            XCTAssertLessThan(task.frame.maxY, app.buttons["newTask"].frame.minY, "Task content must remain above the bottom navigation.")
            record("Projects regression populated " + layout)

            app.swipeDown()
            XCTAssertTrue(task.waitForExistence(timeout: 10))
            tapTab("Today")
            tapTab("Projects")
            XCTAssertTrue(title.waitForExistence(timeout: 10), "Returning to Projects must retain the selected project.")
            XCTAssertTrue(task.exists)
            app.buttons["newTask"].tap()
            assertCaptureFocused()
            dismissCaptureByTappingOutside()
            XCTAssertTrue(task.exists)
            record("Projects regression restored " + layout)

            let back = app.buttons["BackButton"]
            if back.exists { back.tap() } else { app.navigationBars.buttons.firstMatch.tap() }
            XCTAssertTrue(app.navigationBars["Your projects"].waitForExistence(timeout: 5))
        }

        app.terminate()
        app.launch()
        tapTab("Projects")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Local Studio")).firstMatch.waitForExistence(timeout: 10))
        record("Projects regression fresh launch")
    }

    func testProjectSwipeActionsAndNavigation() throws {
        // Use only the already-connected loopback simulator workspace; do not
        // inject, export, or change a production account session.
        app.launch()
        XCTAssertTrue(app.buttons["New task"].waitForExistence(timeout: 20))
        tapTab("Settings")
        let localWorkspace = app.staticTexts["Local test workspace"]
        scrollTo(localWorkspace)
        XCTAssertTrue(localWorkspace.exists)

        tapTab("Projects")
        app.buttons["projectOptions"].tap()
        app.buttons["List"].tap()
        let project = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Local Studio'")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        project.swipeLeft()
        record("Parity project swipe actions")
        XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Delete"].exists)
        app.buttons["Edit"].tap()
        XCTAssertTrue(app.navigationBars["Edit project"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["View tasks"].exists)
        record("Parity project edit")
        app.buttons["Cancel"].tap()

        project.swipeLeft()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["Its tasks will be kept under No project."].waitForExistence(timeout: 5))
        record("Parity delete confirmation")
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            // Regular-width iPhone layouts present a popover dismissed outside.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).tap()
        }
        // Dismiss the revealed swipe controls before checking normal row taps.
        if app.buttons["Delete"].exists { project.swipeRight() }
        project.tap()
        XCTAssertTrue(app.navigationBars["Local Studio"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Edit project"].exists)
        record("Parity list opens project tasks")

        tapTab("Tasks")
        let filter = app.buttons["tasksFilter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        filter.tap()
        XCTAssertTrue(app.buttons["No project"].waitForExistence(timeout: 5))
        app.buttons["No project"].tap()
        record("Parity no project filter")
        filter.tap()
        app.buttons["Local Studio"].tap()
        record("Parity selected project filter")
        filter.tap()
        app.buttons["All projects"].tap()
        record("Parity all projects filter")
    }

    func testProjectScrollEndsAboveNavigation() throws {
        // Scroll-only projects live in the isolated loopback workspace.
        app.launchArguments = ["-server", "http://127.0.0.1:4318"]
        try launchAuthenticated()
        tapTab("Projects")
        let finalProjectName = "Scroll QA 22 Final Project"
        let project = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", finalProjectName)).firstMatch

        for layout in ["List", "Grid"] {
            app.buttons["projectOptions"].tap()
            app.buttons[layout].tap()
            let capture = app.buttons["New task"]
            for _ in 0..<20 {
                if project.exists && project.isHittable && project.frame.maxY <= capture.frame.minY - 7 { break }
                app.swipeUp()
            }
            record("Project scroll bottom " + layout)
            XCTAssertTrue(project.exists && project.isHittable, "The final project must be reachable in " + layout)
            XCTAssertLessThanOrEqual(project.frame.maxY, capture.frame.minY - 7, "The final project must fit above the glass bar in " + layout)
            project.tap()
            XCTAssertTrue(app.navigationBars[finalProjectName].waitForExistence(timeout: 5))
            XCTAssertTrue(capture.exists, "Navigation must remain available on project tasks")
            record("Final project opens " + layout)
            let back = app.buttons["BackButton"]
            if back.exists { back.tap() } else { app.navigationBars.buttons.firstMatch.tap() }
            XCTAssertTrue(app.navigationBars["Your projects"].waitForExistence(timeout: 5))
        }
    }

    func testLocalBrowserApprovalFromDisconnectedState() throws {
        app.launchEnvironment.removeValue(forKey: "FOLLOWTHROUGH_SESSION")
        app.launch()
        record("Browser approval starting state")
        if app.buttons["New task"].waitForExistence(timeout: 5) {
            tapTab("Settings")
            let disconnect = app.buttons["Disconnect this device"]
            scrollTo(disconnect)
            XCTAssertTrue(app.staticTexts["Local test workspace"].exists, "Only the isolated local workspace may be disconnected by this test.")
            record("Local workspace before disconnect")
            disconnect.tap()
            record("Local disconnect confirmation")
            app.buttons["Disconnect"].tap()
            record("Local device disconnected")
        }
        let connect = app.buttons["Connect your workspace"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        record("Browser approval opened")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.buttons["Continue"].waitForExistence(timeout: 3) {
            record("Local browser permission", application: springboard)
            springboard.buttons["Continue"].tap()
        }
        let approval = app.buttons["Connect this device"]
        XCTAssertTrue(approval.waitForExistence(timeout: 15), "The local browser approval must appear without a production account.")
        record("Local browser approval")
        approval.tap()
        record("Browser approval response")
        let connected = app.buttons["New task"].waitForExistence(timeout: 20)
        record("Browser approval final state")
        XCTAssertTrue(connected)
        tapTab("Today")
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 5))
        record("Browser approval completed")
    }

    // Run only while the coordinating verifier has stopped the isolated server.
    func testOfflineCaptureSurvivesRestart() throws {
        guard (try? String(contentsOfFile: "/tmp/followthrough-ui-offline-stage", encoding: .utf8)) == "capture" else {
            throw XCTSkip("Offline capture requires the verifier to stop the isolated server and set the capture stage.")
        }
        app.launch()
        let input = app.descendants(matching: .any)["captureInput"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 20))
        record("Offline cached workspace")
        tapTab("Settings")
        XCTAssertTrue(app.navigationBars["Settings"].exists)
        record("Settings heading fits")
        XCTAssertTrue(app.descendants(matching: .any)["workStartPicker"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["workEndPicker"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Time zone"].exists)
        XCTAssertFalse(app.buttons["Edit work hours"].exists)
        record("Inline work hours labels and work days")
        tapTab("Today")
        let source = "Offline native proof " + UUID().uuidString + ". Preserve this exact local input."
        try source.write(toFile: "/tmp/followthrough-offline-source.txt", atomically: true, encoding: .utf8)
        input.tap()
        input.typeText(source)
        record("Offline capture entered")
        app.buttons["captureSubmit"].tap()
        let saved = app.staticTexts["1 change is saved on this device and waiting to sync."]
        let status = app.buttons["workspaceSaveStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 20))
        status.tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 20))
        record("Offline capture saved on device")
        app.terminate()
        app.launch()
        XCTAssertTrue(status.waitForExistence(timeout: 20))
        status.tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 20))
        record("Offline capture survived restart")
    }

    // Run after the coordinating verifier has restarted the isolated server.
    func testOfflineCaptureRecoversExactlyOnce() throws {
        guard (try? String(contentsOfFile: "/tmp/followthrough-ui-offline-stage", encoding: .utf8)) == "recover" else {
            throw XCTSkip("Offline recovery requires the verifier to restart the isolated server and set the recovery stage.")
        }
        let source = try String(contentsOfFile: "/tmp/followthrough-offline-source.txt", encoding: .utf8)
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))
        record("Recovery workspace")
        tapTab("Tasks")
        let search = app.searchFields.firstMatch
        if !search.exists {
            app.swipeDown()
            record("Recovery search drawer revealed")
        }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(source)
        record("Recovery searched original input")
        let tasks = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Review captured request,'"))
        XCTAssertTrue(tasks.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(tasks.count, 1, "The recovered original input must yield exactly one task.")
        record("Recovery exactly one task")
        tasks.firstMatch.tap()
        let original = app.staticTexts[source]
        scrollTo(original)
        XCTAssertEqual(original.label, source)
        record("Recovery original input retained")
    }

    private func openLocalShareEditor() -> XCUIApplication {
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.activate()
        record("Share Safari entry", application: safari)
        if !safari.buttons["Save"].exists {
            let extensionEntry = safari.descendants(matching: .any).matching(NSPredicate(format: "label == 'Followthrough Local'")).firstMatch
            if !extensionEntry.exists {
                if !safari.buttons["ShareButton"].exists {
                    XCTAssertTrue(safari.buttons["MoreMenuButton"].exists)
                    safari.buttons["MoreMenuButton"].tap()
                }
                record("Share Page menu", application: safari)
                XCTAssertTrue(safari.buttons["ShareButton"].exists)
                safari.buttons["ShareButton"].tap()
            }
            XCTAssertTrue(extensionEntry.waitForExistence(timeout: 15))
            record("Share system sheet", application: safari)
            extensionEntry.tap()
        }
        XCTAssertTrue(safari.buttons["Save"].waitForExistence(timeout: 15))
        record("Share extension editor", application: safari)
        return safari
    }

    func testShareCaptureImportsOriginalInput() throws {
        guard (try? String(contentsOfFile: "/tmp/followthrough-ui-extension-stage", encoding: .utf8)) == "share" else {
            throw XCTSkip("Share verification requires the isolated localhost page in the dedicated simulator's Safari.")
        }
        let safari = openLocalShareEditor()
        let editor = safari.textViews.matching(NSPredicate(format: "value CONTAINS 'http://localhost:4318'")).firstMatch
        XCTAssertTrue(editor.exists)
        let marker = "Share native proof " + UUID().uuidString
        editor.tap()
        editor.typeText("\n\n" + marker)
        let source = try XCTUnwrap(editor.value as? String).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(source.contains(marker))
        XCTAssertTrue(source.contains("http://localhost:4318"))
        record("Share draft ready to save", application: safari)
        safari.buttons["Save"].tap()
        XCTAssertTrue(safari.buttons["Save"].waitForNonExistence(timeout: 10))
        record("Share saved to device", application: safari)

        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))
        record("Share import workspace")
        tapTab("Tasks")
        let search = app.searchFields.firstMatch
        if !search.exists { app.swipeDown(); record("Share search drawer revealed") }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(marker)
        let tasks = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Review captured request,'"))
        XCTAssertTrue(tasks.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(tasks.count, 1)
        record("Share imported exactly one task")
        tasks.firstMatch.tap()
        let original = app.staticTexts[source]
        scrollTo(original)
        XCTAssertEqual(original.label, source)
        record("Share original input retained")
    }

    func testShareDraftWording() throws {
        guard (try? String(contentsOfFile: "/tmp/followthrough-ui-extension-stage", encoding: .utf8)) == "share-copy" else {
            throw XCTSkip("Share copy verification requires the isolated local Safari page.")
        }
        let safari = openLocalShareEditor()
        XCTAssertTrue(safari.staticTexts["Save on this device, then open Followthrough to add it to your plan."].waitForExistence(timeout: 5))
        record("Share draft wording corrected", application: safari)
        safari.buttons["Cancel"].tap()
        record("Share draft cancelled", application: safari)
    }

    func testWidgetDisplaysSyncedTask() throws {
        guard (try? String(contentsOfFile: "/tmp/followthrough-ui-extension-stage", encoding: .utf8)) == "widget" else {
            throw XCTSkip("Widget verification only modifies the dedicated test simulator's Home screen.")
        }
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))
        record("Widget synced workspace")
        app.terminate()
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        record("Widget Home entry", application: springboard)
        let icon = springboard.icons["Followthrough Local"]
        if !icon.isHittable {
            springboard.swipeLeft()
            record("Widget Home second page", application: springboard)
        }
        XCTAssertTrue(icon.isHittable)
        icon.press(forDuration: 1)
        record("Widget icon context menu", application: springboard)
        XCTAssertTrue(springboard.buttons["Small widget"].exists)
        springboard.buttons["Small widget"].tap()
        record("Widget installed on Home", application: springboard)
        XCTAssertTrue(springboard.staticTexts["Next up"].waitForExistence(timeout: 15))
        let visibleTask = springboard.staticTexts["Review native Followthrough"]
        XCTAssertTrue(visibleTask.waitForExistence(timeout: 15))
        XCTAssertGreaterThan(visibleTask.frame.height, 30, "The small widget task title must wrap instead of truncating to one line.")
        record("Widget synced task visible", application: springboard)
    }

    func testWidgetColdTaskAndMediumCaptureLinks() throws {
        guard (try? String(contentsOfFile: "/tmp/followthrough-ui-extension-stage", encoding: .utf8)) == "widget-links" else {
            throw XCTSkip("Widget link verification requires the installed widget on the dedicated simulator.")
        }
        app.terminate()
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        record("Widget cold launch Home", application: springboard)
        let widget = springboard.icons["Followthrough Local"]
        if !widget.isHittable { springboard.swipeLeft(); record("Widget cold launch second page", application: springboard) }
        let task = springboard.staticTexts["Review native Followthrough"]
        XCTAssertTrue(task.waitForExistence(timeout: 10))
        record("Widget before cold task link", application: springboard)
        task.tap()
        XCTAssertTrue(app.navigationBars["Task details"].waitForExistence(timeout: 20))
        XCTAssertEqual(app.descendants(matching: .any)["taskTitle"].firstMatch.value as? String, "Review native Followthrough")
        record("Widget cold task link opened")
        app.buttons["closeTask"].tap()
        app.terminate()
        XCUIDevice.shared.press(.home)
        record("Widget before medium conversion", application: springboard)
        if !widget.isHittable { springboard.swipeLeft(); record("Widget medium second page", application: springboard) }
        widget.press(forDuration: 1)
        record("Widget size menu", application: springboard)
        XCTAssertTrue(springboard.buttons["Medium-sized widget"].exists)
        springboard.buttons["Medium-sized widget"].tap()
        XCTAssertTrue(widget.buttons["Add"].waitForExistence(timeout: 10))
        record("Widget medium with capture link", application: springboard)
        widget.buttons["Add"].tap()
        assertCaptureFocused()
        XCTAssertFalse(app.navigationBars["Quick capture"].exists)
        record("Widget capture link opened")
        dismissCaptureByTappingOutside()
    }

    func testClosedAppReplanAndRevokedCalendarPermission() throws {
        guard (try? String(contentsOfFile: "/tmp/followthrough-ui-extension-stage", encoding: .utf8)) == "calendar-denial" else {
            throw XCTSkip("Requires the isolated server busy-change fixture and revoked calendar permission on the dedicated simulator.")
        }
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))
        record("Closed-app replan reopened Today")
        let busy = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Local calendar change while apps closed")).firstMatch
        scrollTo(busy)
        XCTAssertTrue(busy.label.contains("6:30"))
        XCTAssertTrue(busy.label.contains("7:15"))
        XCTAssertTrue(busy.label.contains("Busy time"))
        record("Closed-app replan busy time")
        let shifted = app.buttons.matching(NSPredicate(format: "label CONTAINS '7:15' AND label CONTAINS '8:00' AND label CONTAINS 'Work session'")).firstMatch
        scrollTo(shifted)
        record("Closed-app replan shifted work session")

        tapTab("Settings")
        let check = app.buttons["deviceCalendarAccess"]
        scrollTo(check)
        record("Device calendar revoked before check")
        check.tap()
        let privacySettings = app.buttons["Open privacy settings"]
        XCTAssertTrue(privacySettings.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Off"].exists)
        XCTAssertFalse(app.staticTexts["US Holidays"].exists)
        record("Device calendar revoked recovery guidance")
        tapTab("Today")
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.exists)
    }

    func testLocalCalendarAccessReadOnly() throws {
        guard (try? String(contentsOfFile: "/tmp/followthrough-ui-extension-stage", encoding: .utf8)) == "calendar" else {
            throw XCTSkip("Calendar access is limited to the fresh simulator without real calendar accounts.")
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow Full Access"]
        if allow.exists {
            record("Device calendar permission", application: springboard)
            allow.tap()
            record("Device calendar permission accepted", application: springboard)
        }
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 20))
        record("Device calendar starting state")
        tapTab("Settings")
        let check = app.buttons["deviceCalendarAccess"]
        scrollTo(check)
        record("Device calendars before permission")
        check.tap()
        let request = app.buttons["Allow calendar access"]
        if request.waitForExistence(timeout: 3) { request.tap() }
        if allow.waitForExistence(timeout: 3) {
            record("Device calendar permission", application: springboard)
            allow.tap()
        }
        let result = app.staticTexts["Allowed"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        record("Device calendar read-only result")
    }

    func testSuggestedTaskSourceUsesFullWidthOnIPhone17() throws {
        let native = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        guard let data = try? Data(contentsOf: native.appendingPathComponent("local-session-ios.json")),
              let fixture = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              fixture["ownerId"] as? String == "local_seedy" else {
            throw XCTSkip("Source layout verification requires the isolated synthetic owner.")
        }
        app.terminate()
        app.launchArguments = ["-server", "http://localhost:4319"]
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = data.base64EncodedString()
        app.launch()
        let disclosure = app.buttons["suggestionsDisclosure"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 45))
        if disclosure.value as? String != "Expanded" { disclosure.tap() }
        record("iPhone17 Suggested tasks 09 full width top")
        let distance = max(0, disclosure.frame.midY - app.frame.height * 0.15)
        if distance > 0 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(disclosure.isHittable)
        record("iPhone17 Suggested tasks 10 full width cards")
        let sources = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Based on: Gmail")).allElementsBoundByIndex.filter { $0.isHittable }
        XCTAssertEqual(sources.count, 2, "Both linked Gmail tasks must retain their source context.")
        let trailingAction = app.buttons["Dismiss linked suggestions"].firstMatch
        XCTAssertTrue(trailingAction.exists)
        for source in sources {
            XCTAssertEqual(source.frame.maxX, trailingAction.frame.maxX, accuracy: 1, "Source evidence must use the card width beneath the trailing actions.")
        }
    }

    func testSuggestedTasksNativeParityOnIPhone17() throws {
        let native = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        guard let data = try? Data(contentsOf: native.appendingPathComponent("local-session-ios.json")),
              let fixture = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              fixture["ownerId"] as? String == "local_seedy" else {
            throw XCTSkip("Suggestion UI verification requires the isolated synthetic owner.")
        }
        app.terminate()
        app.launchArguments = ["-server", "http://localhost:4319"]
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = data.base64EncodedString()
        app.launch()
        let disclosure = app.buttons["suggestionsDisclosure"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 45))
        if disclosure.value as? String == "Expanded" { disclosure.tap() }
        XCTAssertEqual(disclosure.value as? String, "Collapsed")
        record("iPhone17 Suggested tasks 01 collapsed")

        disclosure.tap()
        XCTAssertEqual(disclosure.value as? String, "Expanded")
        let more = app.buttons.matching(NSPredicate(format: "label == %@", "Suggest more like this")).firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        // A short drag avoids swiping past the Gmail footer when the source
        // paragraph gains a line near the bottom toolbar.
        let initialDistance = max(0, disclosure.frame.midY - app.frame.height * 0.15)
        if initialDistance > 0 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -initialDistance)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(more.isHittable)
        record("iPhone17 Suggested tasks 02 expanded cards")
        let evidence = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Based on:")).allElementsBoundByIndex.filter { $0.isHittable }
        XCTAssertFalse(evidence.isEmpty, "At least one visible card must explain its source.")
        XCTAssertTrue(evidence.contains { $0.label.contains("“") }, "A full source label must name the original task or email subject.")
        for label in evidence {
            XCTAssertGreaterThan(label.frame.width, 0)
            XCTAssertGreaterThanOrEqual(label.frame.minX, app.frame.minX)
            XCTAssertLessThanOrEqual(label.frame.maxX, app.frame.maxX)
        }
        let gmailRows = evidence.filter { $0.label.contains("Gmail") }
        XCTAssertFalse(gmailRows.isEmpty, "The synthetic Gmail source row must be visible for its width check.")
        let trailingAction = app.buttons["Dismiss linked suggestions"].firstMatch
        XCTAssertTrue(trailingAction.exists)
        for row in gmailRows {
            XCTAssertEqual(row.frame.maxX, trailingAction.frame.maxX, accuracy: 1, "Source evidence must use the card width beneath the trailing actions.")
        }

        for vote in ["more", "less"] {
            let label = "Suggest \(vote) like this"
            let feedback = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
            scrollTo(feedback)
            feedback.tap()
            let heading = app.staticTexts[label + "?"]
            XCTAssertTrue(heading.waitForExistence(timeout: 10))
            let cancel = app.buttons["Cancel"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 10))
            XCTAssertTrue(cancel.isHittable, "Feedback cancellation must be visible on iPhone 17.")
            let confirm = try XCTUnwrap(app.buttons.matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex.first { $0.isHittable })
            XCTAssertLessThanOrEqual(confirm.frame.maxX, app.frame.maxX)
            XCTAssertLessThanOrEqual(confirm.frame.maxY, app.frame.maxY)
            record("iPhone17 Suggested tasks 03 feedback " + vote)
            cancel.tap()
            XCTAssertTrue(heading.waitForNonExistence(timeout: 10))
        }

        for _ in 0..<8 {
            if disclosure.isHittable { break }
            app.swipeDown()
        }
        XCTAssertTrue(disclosure.isHittable)
        disclosure.tap()
        XCTAssertEqual(disclosure.value as? String, "Collapsed")
        app.terminate()
        app.launch()
        XCTAssertTrue(disclosure.waitForExistence(timeout: 30))
        XCTAssertEqual(disclosure.value as? String, "Collapsed")
        record("iPhone17 Suggested tasks 04 collapsed after relaunch")
        disclosure.tap()
        XCTAssertEqual(disclosure.value as? String, "Expanded")
        record("iPhone17 Suggested tasks 07 final expanded top")
        let desiredHeadingY = app.frame.height * 0.15
        let distance = max(0, disclosure.frame.midY - desiredHeadingY)
        if distance > 0 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            let end = start.withOffset(CGVector(dx: 0, dy: -distance))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(disclosure.isHittable, "The source cards should remain below the visible Suggested tasks heading.")
        record("iPhone17 Suggested tasks 08 final cards focused")
    }


    func testSuggestedTaskCheckAcceptsDirectlyOnIPhone17() async throws {
        let native = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        guard let data = try? Data(contentsOf: native.appendingPathComponent("local-session-ios.json")),
              let fixture = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              fixture["ownerId"] as? String == "local_seedy",
              let token = fixture["accessToken"] as? String,
              FileManager.default.fileExists(atPath: "/private/tmp/followthrough-iphone17-before-directaccept.sqlite") else {
            throw XCTSkip("Direct acceptance requires the synthetic owner and its explicit local backup.")
        }
        func tasks() async throws -> [[String: Any]] {
            var request = URLRequest(url: URL(string: "http://localhost:4319/api/native/workspace")!)
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            let (responseData, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let workspace = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
            return try XCTUnwrap(workspace["tasks"] as? [[String: Any]])
        }
        let before = try await tasks()
        let beforeIDs = Set(before.compactMap { $0["id"] as? String })
        XCTAssertEqual(beforeIDs.count, before.count)
        XCTAssertFalse(before.contains { ($0["title"] as? String) == "Check the mail" && ($0["status"] as? String) != "done" && ($0["status"] as? String) != "archived" && ($0["deletedAt"] == nil || $0["deletedAt"] is NSNull) }, "The synthetic task must not already be active.")

        app.terminate()
        app.launchArguments = ["-server", "http://localhost:4319"]
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = data.base64EncodedString()
        app.launch()
        let disclosure = app.buttons["suggestionsDisclosure"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 30))
        if disclosure.value as? String != "Expanded" { disclosure.tap() }
        let accept = app.buttons["acceptSuggestion_Check the mail"]
        if !accept.exists {
            let showMore = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Show ")).firstMatch
            scrollTo(showMore)
            showMore.tap()
        }
        XCTAssertTrue(accept.waitForExistence(timeout: 10))
        scrollTo(accept)
        record("iPhone17 Suggested tasks 05 direct accept before")
        accept.tap()
        XCTAssertTrue(accept.waitForNonExistence(timeout: 20))
        XCTAssertFalse(app.navigationBars["Review"].exists, "The checkmark must accept directly without a review sheet.")
        let after = try await tasks()
        let added = after.filter { task in !beforeIDs.contains(task["id"] as? String ?? "") }
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(added.first?["title"] as? String, "Check the mail")
        record("iPhone17 Suggested tasks 06 direct accept result")
        let result: [String: Any] = ["beforeTaskCount": before.count, "afterTaskCount": after.count, "addedTaskIds": added.compactMap { $0["id"] as? String }]
        try JSONSerialization.data(withJSONObject: result, options: .prettyPrinted).write(to: URL(fileURLWithPath: "/private/tmp/followthrough-iphone17-direct-accept-result.json"), options: .atomic)
    }


    func testSuggestedTasksDisclosureKeepsAccessibleControlsBounded() throws {
        continueAfterFailure = false
        let native = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        guard let data = try? Data(contentsOf: native.appendingPathComponent("local-session-ios.json")),
              let fixture = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              fixture["ownerId"] as? String == "local_seedy" else {
            throw XCTSkip("Requires the isolated synthetic loopback workspace.")
        }
        let app = XCUIApplication(bundleIdentifier: "dev.ethosapps.followthrough.local")
        app.launchArguments = ["-server", "http://127.0.0.1:4319"]
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = data.base64EncodedString()
        app.launch()
        let header = app.buttons["suggestionsDisclosure"]
        XCTAssertTrue(header.waitForExistence(timeout: 30), app.debugDescription)
        let accept = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "acceptSuggestion_"))

        if header.value as? String == "Expanded" { header.tap() }
        for _ in 0..<2 {
            XCTAssertEqual(header.value as? String, "Collapsed")
            XCTAssertTrue(accept.allElementsBoundByIndex.allSatisfy { !$0.isEnabled },
                "Collapsed suggestion controls must be disabled.")
            XCTAssertEqual(header.frame.height, 44, accuracy: 1)

            header.tap()
            XCTAssertEqual(header.value as? String, "Expanded")
            XCTAssertTrue(accept.firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(accept.firstMatch.isEnabled)
            XCTAssertTrue(accept.firstMatch.isHittable)
            XCTAssertEqual(header.elementType, .button)
            XCTAssertEqual(header.frame.height, 44, accuracy: 1)
            XCTAssertLessThanOrEqual(header.frame.maxY, accept.firstMatch.frame.minY,
                "The disclosure's accessibility bounds must end above the card actions.")
            header.tap()
        }
        XCTAssertEqual(header.value as? String, "Collapsed")
        XCTAssertTrue(accept.allElementsBoundByIndex.allSatisfy { !$0.isEnabled })
    }


    @discardableResult private func launchPhotoFixture(requiresConversationPhoto: Bool = false) throws -> [String: Any] {
        let fixtureURL = URL(fileURLWithPath: "/tmp/ft-photo-capture-fixture.json")
        guard let data = try? Data(contentsOf: fixtureURL),
              let fixture = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let server = fixture["server"] as? String,
              ["127.0.0.1", "localhost"].contains(URL(string: server)?.host ?? ""),
              let session = fixture["session"] as? [String: Any] else {
            throw XCTSkip("Requires the isolated photo capture fixture and a dedicated simulator with a synthetic photo.")
        }
        if requiresConversationPhoto && fixture["conversationPhotoImported"] as? Bool != true {
            throw XCTSkip("Import the fictional details-toggle conversation as the newest photo and set conversationPhotoImported in the photo fixture.")
        }
        app.launchArguments = ["-server", server]
        app.launchEnvironment["FOLLOWTHROUGH_SESSION"] = try JSONSerialization.data(withJSONObject: session).base64EncodedString()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 25))
        record("Photo 01 workspace")
        return fixture
    }

    private func photoFixture(_ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:4539" + path)!)
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    private func waitForPhotoFixtureState(_ condition: ([String: Any]) -> Bool) async throws -> [String: Any] {
        var state = try await photoFixture("/__fixture/state")
        for _ in 0..<30 {
            if condition(state) { return state }
            try await Task.sleep(for: .milliseconds(300))
            state = try await photoFixture("/__fixture/state")
        }
        return state
    }

    private func fixturePhotoTasks(_ state: [String: Any]) -> [[String: Any]] {
        (state["workspace"] as? [String: Any])?["tasks"] as? [[String: Any]] ?? []
    }

    private func photoInboxDirectory() throws -> URL? {
        let file = URL(fileURLWithPath: "/tmp/ft-photo-capture-fixture.json")
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        guard let path = fixture?["photoInboxPath"] as? String else { return nil }
        guard path.contains("/CoreSimulator/Devices/"), path.hasSuffix("/PhotoInbox") else {
            XCTFail("Storage checks must target an explicitly configured dedicated simulator PhotoInbox.")
            return nil
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    @discardableResult private func assertSavedPhotoImages(_ count: Int, phase: String, suggestions: [String]? = nil,
                                                          visualSubjectTerms: [String] = [], approved: Bool? = nil) throws -> String? {
        guard let directory = try photoInboxDirectory() else { return nil }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        XCTAssertEqual(files.count, 1, "This dedicated test should have exactly one unconsumed photo intake.")
        guard let file = files.first,
              let intake = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
              let id = intake["id"] as? String, let names = intake["imageNames"] as? [String] else {
            XCTFail("The saved intake must reference actual image files."); return nil
        }
        XCTAssertEqual(names.count, count)
        XCTAssertEqual(intake["imageCount"] as? Int, count)
        if let suggestions {
            let drafts = intake["drafts"] as? [[String: Any]] ?? []
            XCTAssertEqual(drafts.compactMap { $0["title"] as? String }, suggestions)
            if !suggestions.isEmpty { XCTAssertEqual(intake["draftOrigin"] as? String, "appleIntelligence") }
        }
        if !visualSubjectTerms.isEmpty {
            let interpretation = intake["interpretation"] as? String ?? ""
            XCTAssertTrue(visualSubjectTerms.contains { interpretation.localizedCaseInsensitiveContains($0) }, interpretation)
        }
        if let approved { XCTAssertEqual(intake["approvedInShareSheet"] as? Bool == true, approved) }
        var evidence = ["Intake: \(id)", "Phase: \(phase)"]
        for name in names {
            let image = directory.appendingPathComponent("Images").appendingPathComponent(id).appendingPathComponent(name)
            let data = try Data(contentsOf: image)
            XCTAssertGreaterThan(data.count, 1000)
            XCTAssertEqual(Array(data.prefix(2)), [0xff, 0xd8], "Sidecars must contain JPEG image data, not OCR strings.")
            evidence.append("\(name): \(data.count) JPEG bytes")
        }
        let attachment = XCTAttachment(string: evidence.joined(separator: "\n"))
        attachment.name = "Photo storage " + phase; attachment.lifetime = .keepAlways; add(attachment)
        return id
    }

    private func assertPhotoImagesRemoved(_ id: String?) throws {
        guard let id, let directory = try photoInboxDirectory() else { return }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(id + ".json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Images").appendingPathComponent(id).path))
    }

    private func assertApprovedPhotoSyncs(_ suggestions: [String], intakeID: String?, evidence: String) async throws {
        app.activate()
        let state = try await waitForPhotoFixtureState { self.fixturePhotoTasks($0).count >= suggestions.count }
        XCTAssertEqual(fixturePhotoTasks(state).compactMap { $0["title"] as? String }.sorted(), suggestions.sorted())
        XCTAssertEqual((state["generations"] as? [Any])?.count, 0)
        XCTAssertFalse(app.buttons["reviewSharedPhotos"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["photoDraftTitle0"].firstMatch.exists)
        try assertPhotoImagesRemoved(intakeID)
        record(evidence)
    }

    private func openPhotoLibrary(_ name: String) -> XCUIApplication {
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.terminate()
        photos.launch()
        record(name + " Photos initial", application: photos)
        if photos.buttons["Continue"].firstMatch.waitForExistence(timeout: 3) {
            photos.buttons["Continue"].firstMatch.tap()
            record(name + " Photos continued", application: photos)
        }
        if photos.buttons["BackButton"].exists {
            photos.buttons["BackButton"].tap()
            record(name + " Back to library", application: photos)
        }
        if photos.buttons["Cancel"].exists && !photos.buttons["Select"].exists {
            photos.buttons["Cancel"].tap()
            record(name + " End selection", application: photos)
        }
        return photos
    }

    private func openPhotoShareExtension(_ name: String, imageIndex: Int? = nil) -> XCUIApplication {
        let photos = openPhotoLibrary(name)
        let images = photos.images.matching(identifier: "PXGGridLayout-Info").allElementsBoundByIndex
        let index = imageIndex ?? images.indices.last ?? 0
        let share = photos.buttons["PUOneUpBarButtonItemIdentifierShare"].firstMatch
        XCTAssertTrue(images.indices.contains(index), "Import the synthetic photo into this dedicated simulator first.")
        if images.indices.contains(index) {
            let image = images[index]
            image.tap()
            record(name + " Selected photo detail", application: photos)
            if !share.waitForExistence(timeout: 3) && image.isHittable {
                image.tap()
                record(name + " Opened photo after scrolling", application: photos)
            }
        }
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        share.tap()
        record(name + " System share sheet", application: photos)
        let follow = photos.collectionViews["activityCollectionView"].cells.matching(NSPredicate(format: "label BEGINSWITH %@", "Followthrough")).firstMatch
        XCTAssertTrue(follow.waitForExistence(timeout: 10))
        follow.tap()
        record(name + " Extension loading", application: photos)
        return photos
    }

    private func checkPhotoSharePreview(_ photos: XCUIApplication, name: String, hasContext: Bool = false) -> [String] {
        let save = photos.buttons["shareSave"].firstMatch
        let empty = photos.staticTexts["No tasks could be determined"]
        let unavailable = photos.staticTexts["Suggestions unavailable"]
        let tasks = photos.staticTexts.matching(identifier: "shareSuggestedTask")
        let error = photos.staticTexts["shareError"].firstMatch
        let ready = photos.buttons.matching(NSPredicate(format: "identifier == 'shareSave' AND enabled == true")).firstMatch
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            error.exists || empty.exists || unavailable.exists || (tasks.firstMatch.exists && ready.exists)
        }, object: nil)
        let result = XCTWaiter.wait(for: [settled], timeout: 90)
        record(name, application: photos)
        XCTAssertEqual(result, .completed)
        XCTAssertFalse(error.exists, error.exists ? error.label : "")
        XCTAssertFalse(photos.descendants(matching: .any)["shareSource"].firstMatch.exists)
        XCTAssertFalse(photos.staticTexts["Context & supporting OCR"].exists)
        XCTAssertFalse(photos.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Photo 1:\n")).firstMatch.exists)
        let titles = tasks.allElementsBoundByIndex.map(\.label)
        let review = photos.buttons["shareSaveForReview"].firstMatch
        XCTAssertEqual(review.exists, hasContext && titles.isEmpty)
        if titles.isEmpty {
            XCTAssertFalse(save.exists)
            if hasContext { XCTAssertTrue(review.isHittable && review.isEnabled) }
            XCTAssertFalse(photos.staticTexts["Suggested tasks"].exists)
            if empty.exists {
                XCTAssertTrue(photos.staticTexts["Try adding more context"].exists)
            }
        } else {
            XCTAssertTrue(save.isHittable)
            XCTAssertEqual(save.label, titles.count == 1 ? "Add" : "Add all")
            XCTAssertTrue(photos.staticTexts["Suggested tasks"].exists)
            XCTAssertTrue(photos.staticTexts["Syncs when you open Followthrough."].exists)
            XCTAssertTrue(titles.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        }
        return titles
    }

    private func photoScrollTo(_ element: XCUIElement, name: String) {
        for index in 0..<8 {
            if element.exists && element.isHittable && element.frame.minY > 100 && element.frame.maxY < app.frame.maxY - 30 { return }
            if element.exists && element.frame.minY < 100 { app.swipeDown() }
            else { app.swipeUp() }
            record(name + " scroll \(index + 1)")
        }
        XCTAssertTrue(element.exists && element.isHittable)
    }

    private func seedLegacyPhotoIntake() throws {
        guard let inbox = try photoInboxDirectory() else {
            throw XCTSkip("Requires the dedicated simulator PhotoInbox path for legacy intake testing.")
        }
        let identity = try String(contentsOf: inbox.deletingLastPathComponent().appendingPathComponent("identity"), encoding: .utf8)
        let id = UUID().uuidString
        let images = inbox.appendingPathComponent("Images").appendingPathComponent(id)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        let size = CGSize(width: 640, height: 480)
        let photo = UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        try photo.write(to: images.appendingPathComponent("1.jpg"))
        let intake: [String: Any] = [
            "id": id, "identity": identity, "source": "Send the invoice to Alex", "imageCount": 1,
            "warnings": [], "createdAt": Date().timeIntervalSinceReferenceDate, "imageNames": ["1.jpg"]
        ]
        try JSONSerialization.data(withJSONObject: intake).write(to: inbox.appendingPathComponent(id + ".json"), options: .atomic)
    }

    func testPhotoShareLegacyReviewPersistsAndSavesOnlyAfterApproval() async throws {
        _ = try await photoFixture("/__fixture/reset", body: [:])
        try launchPhotoFixture()
        let photos = openPhotoShareExtension("Photo 02 Cancel")
        _ = checkPhotoSharePreview(photos, name: "Photo 02 Cancel preview")
        photos.buttons["Cancel"].firstMatch.tap()
        record("Photo 03 Cancelled extension", application: photos)
        app.activate()
        XCTAssertFalse(app.buttons["reviewSharedPhotos"].exists)
        var state = try await photoFixture("/__fixture/state")
        XCTAssertEqual((state["generations"] as? [Any])?.count, 0)
        XCTAssertEqual((state["saves"] as? [Any])?.count, 0)

        app.terminate()
        try seedLegacyPhotoIntake()
        app.launch()
        let review = app.buttons["reviewSharedPhotos"]
        XCTAssertTrue(review.waitForExistence(timeout: 20))
        record("Photo 06 Review banner")
        let imageIntakeID = try assertSavedPhotoImages(1, phase: "legacy intake", suggestions: [], approved: false)
        state = try await photoFixture("/__fixture/state")
        XCTAssertEqual((state["generations"] as? [Any])?.count, 0)
        XCTAssertEqual((state["saves"] as? [Any])?.count, 0)
        review.tap()
        let source = app.descendants(matching: .any)["photoSource"].firstMatch
        let title = app.descendants(matching: .any)["photoDraftTitle0"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        if (source.value as? String ?? "").isEmpty {
            source.tap()
            source.typeText("Send the invoice to Alex")
        }
        XCTAssertTrue((source.value as? String ?? "").localizedCaseInsensitiveContains("invoice"))
        record("Photo 07 Initial review")
        app.buttons["photoReviewClose"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(review.waitForExistence(timeout: 15))
        record("Photo 08 Intake survived relaunch")
        XCTAssertEqual(try assertSavedPhotoImages(1, phase: "source survived relaunch"), imageIntakeID)
        review.tap()
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        let generate = app.buttons["photoOCRFallback"]
        photoScrollTo(generate, name: "Photo 09 Generate")
        generate.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        record("Photo 10 Draft review")
        state = try await photoFixture("/__fixture/state")
        XCTAssertEqual((state["generations"] as? [Any])?.count, 1)
        XCTAssertEqual((state["saves"] as? [Any])?.count, 0)
        photoScrollTo(title, name: "Photo 11 Edit")
        title.tap()
        title.typeText(" QA")
        record("Photo 12 Edited draft")
        app.buttons["photoReviewClose"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(review.waitForExistence(timeout: 15))
        review.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue((title.value as? String ?? "").contains("QA"))
        record("Photo 13 Edited draft survived relaunch")
        XCTAssertEqual(try assertSavedPhotoImages(1, phase: "edited draft survived relaunch"), imageIntakeID)
        XCTAssertTrue(app.staticTexts["Drafts from extracted text"].exists)
        let add = app.buttons["photoAddToPlan"]
        photoScrollTo(add, name: "Photo 14 Add")
        XCTAssertTrue(add.isEnabled)
        add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["photoSaveConfirmed"].firstMatch.waitForExistence(timeout: 15))
        record("Photo 15 Confirmed save")
        try assertPhotoImagesRemoved(imageIntakeID)
        state = try await photoFixture("/__fixture/state")
        let tasks = (state["workspace"] as? [String: Any])?["tasks"] as? [[String: Any]]
        XCTAssertEqual(tasks?.count, 1)
        XCTAssertTrue(tasks?.contains { ($0["title"] as? String ?? "").contains("QA") } == true)
        XCTAssertTrue((tasks?.first?["source"] as? String ?? "").localizedCaseInsensitiveContains("invoice"))
        app.buttons["photoReviewClose"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(review.exists)
        record("Photo 16 Consumed intake after relaunch")
    }

    func testPhotoShareLegacyOfflineBasicDraftAndDurableRetry() async throws {
        _ = try await photoFixture("/__fixture/reset", body: [:])
        _ = try await photoFixture("/__fixture/mode", body: ["mode": "offline"])
        try launchPhotoFixture()
        app.terminate()
        try seedLegacyPhotoIntake()
        app.launch()
        let review = app.buttons["reviewSharedPhotos"]
        XCTAssertTrue(review.waitForExistence(timeout: 20))
        let imageIntakeID = try assertSavedPhotoImages(1, phase: "legacy offline intake", suggestions: [], approved: false)
        review.tap()
        let unavailable = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "OCR is a text-only fallback.")).firstMatch
        let available = app.staticTexts["Apple Intelligence can interpret these images on this device."]
        XCTAssertTrue(unavailable.exists || available.exists, "The image model's availability must be stated clearly.")
        record("Photo intelligence 01 Availability")
        if unavailable.exists {
            let understand = app.buttons["photoGenerateDrafts"]
            photoScrollTo(understand, name: "Photo intelligence 02 Understand")
            understand.tap()
            let modelError = app.descendants(matching: .any)["photoReviewError"].firstMatch
            photoScrollTo(modelError, name: "Photo intelligence 03 Action result")
            record("Photo intelligence 03 Visual action result")
            XCTAssertTrue(modelError.waitForExistence(timeout: 15))
            record("Photo intelligence 03 Unavailable model kept photos")
            XCTAssertFalse(app.descendants(matching: .any)["photoInterpretation"].firstMatch.exists)
            XCTAssertFalse(app.descendants(matching: .any)["photoDraftTitle0"].firstMatch.exists)
            let state = try await photoFixture("/__fixture/state")
            XCTAssertEqual((state["generations"] as? [Any])?.count, 0, "The visual action must not silently invoke OCR-only generation.")
        }
        let generate = app.buttons["photoOCRFallback"]
        let source = app.descendants(matching: .any)["photoSource"].firstMatch
        if (source.value as? String ?? "").isEmpty {
            photoScrollTo(source, name: "Photo offline 03 Context")
            source.tap()
            source.typeText("Send the invoice to Alex")
            app.buttons["photoReviewClose"].tap()
            review.tap()
        }
        photoScrollTo(generate, name: "Photo offline 03 Generate")
        generate.tap()
        let generationError = app.descendants(matching: .any)["photoReviewError"].firstMatch
        photoScrollTo(generationError, name: "Photo offline 04 OCR action result")
        XCTAssertTrue(generationError.waitForExistence(timeout: 15))
        let fallbackError = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            generationError.label.contains("Fictional task generation unavailable")
        }, object: nil)
        await fulfillment(of: [fallbackError], timeout: 15)
        record("Photo offline 04 Generation error preserved source")
        var state = try await photoFixture("/__fixture/state")
        XCTAssertEqual((state["saves"] as? [Any])?.count, 0)
        let basic = app.buttons["photoBasicDraft"]
        photoScrollTo(basic, name: "Photo offline 05 Basic")
        basic.tap()
        let title = app.descendants(matching: .any)["photoDraftTitle0"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Review shared photo")
        record("Photo offline 05 Basic draft")
        let add = app.buttons["photoAddToPlan"]
        photoScrollTo(add, name: "Photo offline 06 Add")
        add.tap()
        XCTAssertTrue(app.staticTexts["Saved on this device"].firstMatch.waitForExistence(timeout: 15))
        record("Photo offline 07 Durable queued save")
        state = try await photoFixture("/__fixture/state")
        XCTAssertEqual(((state["workspace"] as? [String: Any])?["tasks"] as? [Any])?.count, 0)
        app.buttons["photoReviewClose"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 15))
        record("Photo offline 08 Queued save survived relaunch")
        XCTAssertEqual(try assertSavedPhotoImages(1, phase: "approved offline queue survived relaunch"), imageIntakeID)
        _ = try await photoFixture("/__fixture/mode", body: ["mode": "online"])
        app.terminate()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 15))
        for _ in 0..<20 {
            state = try await photoFixture("/__fixture/state")
            if ((state["workspace"] as? [String: Any])?["tasks"] as? [Any])?.count == 1 { break }
            try await Task.sleep(for: .milliseconds(300))
        }
        let tasks = (state["workspace"] as? [String: Any])?["tasks"] as? [[String: Any]]
        XCTAssertEqual(tasks?.count, 1)
        XCTAssertEqual(tasks?.first?["captureMode"] as? String, "basic")
        try assertPhotoImagesRemoved(imageIntakeID)
        let saves = state["saves"] as? [[String: Any]] ?? []
        XCTAssertGreaterThan(saves.count, 1)
        XCTAssertEqual(Set(saves.compactMap { $0["requestId"] as? String }).count, 1)
        XCTAssertFalse(review.exists)
        tapTab("Tasks")
        XCTAssertTrue(app.staticTexts["Review shared photo"].firstMatch.waitForExistence(timeout: 10))
        record("Photo offline 09 Exactly one confirmed task after retry")
    }

    func testPhotoShareTwoImagesRemainSeparateUntilReview() async throws {
        _ = try await photoFixture("/__fixture/reset", body: [:])
        let fixture = try launchPhotoFixture()
        let photos = openPhotoLibrary("Photo multiple 01")
        XCTAssertTrue(photos.buttons["Select"].firstMatch.waitForExistence(timeout: 10))
        photos.buttons["Select"].firstMatch.tap()
        record("Photo multiple 03 Selection", application: photos)
        let images = photos.images.matching(identifier: "PXGGridLayout-Info").allElementsBoundByIndex
        XCTAssertGreaterThanOrEqual(images.count, 2, "Import two synthetic photos into this dedicated simulator first.")
        for image in images.suffix(2) {
            image.tap()
            record("Photo multiple 04 Selected image", application: photos)
        }
        let share = photos.buttons["Share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        share.tap()
        record("Photo multiple 05 Share sheet", application: photos)
        let follow = photos.collectionViews["activityCollectionView"].cells.matching(NSPredicate(format: "label BEGINSWITH %@", "Followthrough")).firstMatch
        XCTAssertTrue(follow.waitForExistence(timeout: 10))
        follow.tap()
        record("Photo multiple 06 Extracting", application: photos)
        let suggestions = checkPhotoSharePreview(photos, name: "Photo multiple 07 Share preview without OCR")
        if let expectedTerms = fixture["independentPhotoTaskTitleTerms"] as? [[String]] {
            XCTAssertEqual(suggestions.count, expectedTerms.count, "Independent photo tasks must stay separate.")
            for terms in expectedTerms {
                XCTAssertTrue(suggestions.contains { title in terms.contains { title.localizedCaseInsensitiveContains($0) } },
                              "Expected a separate task for \(terms.joined(separator: " or ")); suggestions: \(suggestions)")
            }
        }
        if suggestions.isEmpty {
            try await assertEmptyPhotoShareCloses(photos)
        } else {
            photos.buttons["shareSave"].tap()
            record("Photo multiple 07 Tasks approved", application: photos)
            let imageIntakeID = try assertSavedPhotoImages(2, phase: "two-photo share", suggestions: suggestions, approved: true)
            try await assertApprovedPhotoSyncs(suggestions, intakeID: imageIntakeID, evidence: "Photo multiple 08 Synced independent drafts")
        }
    }

    private func assertEmptyPhotoShareCloses(_ photos: XCUIApplication) async throws {
        photos.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(photos.buttons["Cancel"].firstMatch.waitForNonExistence(timeout: 10))
        XCTAssertFalse(photos.buttons["shareSave"].exists)
        if let inbox = try photoInboxDirectory(), FileManager.default.fileExists(atPath: inbox.path) {
            let files = try FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)
            XCTAssertFalse(files.contains { $0.pathExtension == "json" })
        }
        app.activate()
        XCTAssertFalse(app.buttons["reviewSharedPhotos"].exists)
        let state = try await photoFixture("/__fixture/state")
        XCTAssertTrue(fixturePhotoTasks(state).isEmpty)
        XCTAssertEqual((state["generations"] as? [Any])?.count, 0)
        XCTAssertEqual((state["saves"] as? [Any])?.count, 0)
    }

    func testPhotoShareWithoutAddedContext() async throws {
        try await verifyPhotoShareContext("neither")
    }

    func testPhotoShareWithProjectOnly() async throws {
        try await verifyPhotoShareContext("project", selectProject: true)
    }

    func testPhotoShareWithNoteOnly() async throws {
        try await verifyPhotoShareContext("note", note: "For Photo Studio by Friday")
    }

    func testPhotoShareWithBothProjectAndNote() async throws {
        try await verifyPhotoShareContext("both", selectProject: true, note: "For Photo Studio by Friday")
    }

    func testPhotoShareRegeneratesWhenProjectChanges() async throws {
        try launchPhotoFixture()
        _ = try await photoFixture("/__fixture/reset", body: [:])
        let photos = openPhotoShareExtension("Project refresh")
        let initial = checkPhotoSharePreview(photos, name: "Initial automatic suggestions")
        guard !initial.isEmpty else {
            try await assertEmptyPhotoShareCloses(photos)
            throw XCTSkip("Requires image suggestions and the synthetic task list.")
        }
        let picker = photos.buttons["shareProject"].firstMatch
        let finding = photos.activityIndicators["shareReading"].firstMatch
        var sawRefresh = false
        for choice in ["Editorial", "Photo Studio", "Automatic"] {
            picker.tap()
            let item = photos.buttons[choice].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            item.tap()
            if finding.exists {
                sawRefresh = true
                record(choice + " finding tasks", application: photos)
            }
            let results = checkPhotoSharePreview(photos, name: choice + " refreshed", hasContext: choice != "Automatic")
            XCTAssertFalse(results.isEmpty)
            XCTAssertTrue(picker.label.contains(choice))
            if choice == "Automatic" {
                XCTAssertFalse(photos.staticTexts["Suggested project: Photo Studio"].firstMatch.exists)
            } else {
                XCTAssertTrue(photos.staticTexts["Suggested project: " + choice].firstMatch.exists)
            }
        }
        XCTAssertTrue(sawRefresh, "Changing just the project should run image analysis again.")
        try await assertEmptyPhotoShareCloses(photos)
    }

    private func selectEditorialProject(in photos: XCUIApplication, name: String) {
        let picker = photos.buttons["shareProject"].firstMatch
        XCTAssertTrue(picker.isHittable && picker.label.contains("Automatic"))
        picker.tap()
        let project = photos.buttons["Editorial"].firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        record(name + " menu", application: photos)
        project.tap()
        record(name + " selected", application: photos)
        XCTAssertTrue(picker.label.contains("Editorial"))
        XCTAssertFalse(photos.keyboards.firstMatch.exists)
    }

    // Import a synthetic screenshot containing a legible task list as the latest photo.
    private func verifyPhotoShareContext(_ scenario: String, selectProject: Bool = false, note: String? = nil) async throws {
        try launchPhotoFixture()
        _ = try await photoFixture("/__fixture/reset", body: [:])
        let name = "Photo context " + scenario
        let photos = openPhotoShareExtension(name)
        let picker = photos.buttons["shareProject"].firstMatch
        let context = photos.descendants(matching: .any)["shareContext"].firstMatch
        let loaded = context.waitForExistence(timeout: 60)
        record(name + " initial", application: photos)
        XCTAssertTrue(loaded && context.isHittable)
        XCTAssertFalse(photos.keyboards.firstMatch.exists)
        XCTAssertTrue(picker.label.contains("Automatic"))
        if selectProject { selectEditorialProject(in: photos, name: name) }
        if let note {
            context.tap()
            record(name + " focused", application: photos)
            context.typeText(note)
            record(name + " typed", application: photos)
            XCTAssertEqual(context.value as? String, note)
            if photos.keyboards.firstMatch.exists {
                let done = photos.buttons.matching(NSPredicate(format: "label == %@", "Done"))
                XCTAssertTrue(done.firstMatch.waitForExistence(timeout: 5))
                XCTAssertEqual(done.count, 1, "The keyboard should offer a single Done button.")
                done.firstMatch.tap()
                XCTAssertTrue(photos.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            }
        }
        let hasContext = selectProject || note != nil
        let suggestions = checkPhotoSharePreview(photos, name: name + " preview", hasContext: hasContext)
        XCTAssertTrue(picker.label.contains(selectProject ? "Editorial" : "Automatic"))
        if suggestions.isEmpty && !hasContext {
            try await assertEmptyPhotoShareCloses(photos)
            return
        }
        if hasContext && !suggestions.isEmpty {
            let expectedProject = selectProject ? "Editorial" : "Photo Studio"
            XCTAssertTrue(photos.staticTexts["Suggested project: " + expectedProject].firstMatch.exists)
        }
        let action = photos.buttons[suggestions.isEmpty ? "shareSaveForReview" : "shareSave"].firstMatch
        action.tap()
        XCTAssertTrue(action.waitForNonExistence(timeout: 10))
        let id = try assertSavedPhotoImages(1, phase: name, suggestions: suggestions, approved: !suggestions.isEmpty)
        if suggestions.isEmpty {
            app.activate()
            let review = app.buttons["reviewSharedPhotos"]
            XCTAssertTrue(review.waitForExistence(timeout: 15))
            review.tap()
            let project = app.buttons["photoReviewProject"]
            XCTAssertTrue(project.waitForExistence(timeout: 5))
            XCTAssertTrue(project.label.contains(selectProject ? "Editorial" : "Automatic"))
            let source = app.descendants(matching: .any)["photoSource"].firstMatch
            if let note { XCTAssertTrue((source.value as? String)?.hasPrefix(note) == true) }
            record(name + " review")
            let generate = app.buttons["photoOCRFallback"]
            photoScrollTo(generate, name: name)
            generate.tap()
            let add = app.buttons["photoAddToPlan"]
            XCTAssertTrue(add.waitForExistence(timeout: 15))
            photoScrollTo(add, name: name)
            let beforeApproval = try await photoFixture("/__fixture/state")
            XCTAssertTrue(fixturePhotoTasks(beforeApproval).isEmpty)
            add.tap()
            XCTAssertTrue(app.descendants(matching: .any)["photoSaveConfirmed"].firstMatch.waitForExistence(timeout: 15))
            try assertPhotoImagesRemoved(id)
            record(name + " approved")
        } else {
            try await assertApprovedPhotoSyncs(suggestions, intakeID: id, evidence: name + " synced")
        }
        let state = try await photoFixture("/__fixture/state")
        let saved = fixturePhotoTasks(state)
        XCTAssertEqual(saved.count, max(1, suggestions.count))
        for task in saved {
            if hasContext {
                XCTAssertEqual(task["projectId"] as? String, selectProject ? "editorial" : "navigation-project")
            }
            let source = try XCTUnwrap(task["source"] as? String)
            if let note {
                XCTAssertTrue(source.hasPrefix(note + "\n\n"))
                XCTAssertEqual(source.components(separatedBy: note).count, 2, "Store the note once alongside the screenshot text.")
            }
        }
        let evidence = XCTAttachment(data: try JSONSerialization.data(withJSONObject: saved), uniformTypeIdentifier: "public.json")
        evidence.name = name + " workspace"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    func testPhotoShareWithoutClearTaskHasNoAddAction() async throws {
        _ = try await photoFixture("/__fixture/reset", body: [:])
        try launchPhotoFixture()
        let photos = openPhotoShareExtension("No-task photo")
        let suggestions = checkPhotoSharePreview(photos, name: "No-task photo preview")
        XCTAssertTrue(suggestions.isEmpty, "Use a blank synthetic image as the newest photo.")
        XCTAssertFalse(photos.keyboards.firstMatch.exists)
        XCTAssertTrue(photos.descendants(matching: .any)["shareContext"].firstMatch.isHittable)
        selectEditorialProject(in: photos, name: "No-task photo")
        XCTAssertTrue(checkPhotoSharePreview(photos, name: "No-task photo review option", hasContext: true).isEmpty)
        try await assertEmptyPhotoShareCloses(photos)
    }

    func testPhotoShareConversationKeepsOneDesignChange() async throws {
        try launchPhotoFixture(requiresConversationPhoto: true)
        _ = try await photoFixture("/__fixture/reset", body: [:])
        let photos = openPhotoShareExtension("Photo conversation 01 Intake")
        let suggestions = checkPhotoSharePreview(photos, name: "Photo conversation 02 Suggested design change")
        XCTAssertEqual(suggestions.count, 1, "The label and two states belong to one design change.")
        let suggestedTitle = try XCTUnwrap(suggestions.first)
        let title = suggestedTitle.lowercased()
        XCTAssertTrue(title.contains("toggle") || title.contains("control") || title.contains("button"))
        XCTAssertNotEqual(title, "show details")
        XCTAssertNotEqual(title, "hide details")
        var state = try await photoFixture("/__fixture/state")
        XCTAssertEqual((state["generations"] as? [Any])?.count, 0)
        XCTAssertEqual((state["saves"] as? [Any])?.count, 0)
        XCTAssertTrue(fixturePhotoTasks(state).isEmpty)
        _ = try await photoFixture("/__fixture/mode", body: ["mode": "offline"])
        photos.buttons["shareSave"].tap()
        record("Photo conversation 03 Approved in Photos", application: photos)
        let imageIntakeID = try assertSavedPhotoImages(1, phase: "conversation approved", suggestions: suggestions, approved: true)
        if let imageIntakeID, let directory = try photoInboxDirectory() {
            let data = try Data(contentsOf: directory.appendingPathComponent(imageIntakeID + ".json"))
            let intake = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let drafts = try XCTUnwrap(intake["drafts"] as? [[String: Any]])
            let draft = try XCTUnwrap(drafts.first)
            let details = (draft["steps"] as? [String] ?? []) + [draft["notes"] as? String ?? ""]
            let detailText = details.joined(separator: " ").lowercased()
            XCTAssertTrue(detailText.contains("show details") && detailText.contains("hide details"), detailText)
        }
        state = try await photoFixture("/__fixture/state")
        XCTAssertEqual((state["saves"] as? [Any])?.count, 0, "Opening Followthrough starts sync.")
        app.activate()
        state = try await waitForPhotoFixtureState { ($0["saves"] as? [Any])?.isEmpty == false }
        XCTAssertGreaterThan((state["saves"] as? [Any])?.count ?? 0, 0)
        XCTAssertTrue(fixturePhotoTasks(state).isEmpty)
        XCTAssertFalse(app.buttons["reviewSharedPhotos"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["photoDraftTitle0"].firstMatch.exists)
        record("Photo conversation 04 Approved task queued without another review")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["captureInput"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertEqual(try assertSavedPhotoImages(1, phase: "approved conversation survived relaunch", suggestions: suggestions, approved: true), imageIntakeID)
        record("Photo conversation 05 Approved task survived relaunch")
        _ = try await photoFixture("/__fixture/mode", body: ["mode": "online"])
        app.terminate()
        app.launch()
        try await assertApprovedPhotoSyncs(suggestions, intakeID: imageIntakeID, evidence: "Photo conversation 06 Approved task synced")
        state = try await photoFixture("/__fixture/state")
        let saves = state["saves"] as? [[String: Any]] ?? []
        let requestIDs = Set(saves.compactMap { $0["requestId"] as? String })
        XCTAssertGreaterThan(saves.count, 1)
        XCTAssertEqual(requestIDs.count, 1)
        if let imageIntakeID { XCTAssertEqual(requestIDs, [imageIntakeID]) }
        XCTAssertEqual((state["generations"] as? [Any])?.count, 0)
        tapTab("Tasks")
        XCTAssertTrue(app.staticTexts[suggestedTitle].firstMatch.waitForExistence(timeout: 10))
        record("Photo conversation 07 Exactly one task in the plan")
    }

}
