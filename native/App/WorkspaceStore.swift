// Created by Cory McCabe
import SwiftUI
import AuthenticationServices
import CryptoKit
import WidgetKit
import Security

@MainActor @Observable final class WorkspaceStore: NSObject {
    struct ProjectEditorDestination: Identifiable {
        let id = UUID()
        let project: FTProject?
    }

    static let shared = WorkspaceStore()
    var workspace: Workspace?
    var suggestions: SuggestionResponse?
    var suggestionsError: String?
    var suggestionSyncError: String? {
        // Older servers included Gmail review failures in the suggestion status.
        suggestionsError ?? (suggestions?.status.gmailEnabled == true ? nil : suggestions?.status.error)
    }
    var suggestionsConnected = false
    var updatingSuggestions = false
    private(set) var suggestionAcceptanceFeedback: [String: SuggestionAcceptanceFeedback] = [:]
    var presentationSuggestions: [TaskSuggestion] {
        SuggestionAcceptanceFeedback.presenting(suggestions?.suggestions ?? [], holding: suggestionAcceptanceFeedback)
    }
    var pending: [PendingMutation] = []
    var error: String?
    var syncing = false
    private var syncFailed = false
    var connected = false
    var authorizing = false
    private(set) var signInError: String?
    var captureFocused = false
    private(set) var captureFocusRequestID = UUID()
    var captureText = ""
    var captureReceipt: CaptureReceipt?
    var photoCaptures: [PhotoCaptureIntake] = []
    var photoReviewPresented = false
    var reviewingPhotoID: String?
    var photoReviewError: String?
    var generatingPhotoDrafts = false
    var photoSaveReceipt: CaptureReceipt?
    var projectEditor: ProjectEditorDestination?
    var selectedTask: FTTask?
    var taskConflict: TaskSyncConflict?
    var selectedSection = "today"
    var showMembership = false
    let purchases = StorePurchases()
    var proOfferReason: ProOfferReason?
    #if DEBUG && os(iOS)
    var showProPreview = ProcessInfo.processInfo.arguments.contains("--preview-pro-offer")
    #endif
    private(set) var sectionReselectionIDs: [String: UUID] = [:]
    var lastSynced: Date?
    private var blockingMutationID: String?
    var blockedMutation: Bool { blockingMutationID != nil }
    private(set) var completionFeedback: [String: TaskCompletionFeedback] = [:]
    var storageError: String?
    var server: String = UserDefaults.standard.string(forKey: "server") ?? {
        #if DEBUG && (os(macOS) || targetEnvironment(simulator))
        return "http://localhost:4318"
        #else
        return APIClient.liveServer
        #endif
    }()
    @ObservationIgnored private var session: NativeSession?
    @ObservationIgnored private var authSession: ASWebAuthenticationSession?
    @ObservationIgnored private var verifier = ""
    @ObservationIgnored private var authState = ""
    @ObservationIgnored private var authorizationServer: String?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var refreshTask: Task<NativeSession, Error>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var lastSyncAttempt: ContinuousClock.Instant?
    @ObservationIgnored private var workspaceRefreshRequested = false
    @ObservationIgnored private var acceptedWatchActions: [String] = []
    // Only retain task IDs while this specific shortcut invocation is waiting.
    @ObservationIgnored private var shortcutCaptureIDs: [String: [String]] = [:]
    @ObservationIgnored private var pendingTaskID: String?
    @ObservationIgnored private var lastSuggestionRevision: Int?
    @ObservationIgnored private var suggestionRefreshTask: Task<SuggestionResponse, Error>?

    var cacheURL: URL { SharedStorage.directory.appendingPathComponent("workspace.json") }
    var queueURL: URL { SharedStorage.directory.appendingPathComponent("outbox.json") }
    var client: APIClient {
        get throws {
            var api = try APIClient(server: server)
            api.verifiedStore = purchases.environment?.rawValue
            return api
        }
    }
    var isLocalWorkspace: Bool { ["localhost", "127.0.0.1", "::1"].contains(URL(string: server)?.host ?? "") }
    private var blockedOperation: PendingMutation? { pending.first { $0.id == blockingMutationID } }
    var savedChangeNeedingReview: PendingMutation? {
        blockedOperation ?? pending.first { $0.taskIDNeedingReview != nil } ?? rejectedCapture
    }
    var rejectedCapture: PendingMutation? {
        pending.first { $0.captureRejection != nil }
    }
    private func captureRejection(for id: String) -> String? {
        pending.first { $0.id == id }?.captureRejection
    }
    var hasChangesToSend: Bool { !blockedMutation && pending.nextSendableMutation != nil }
    func isTaskPaused(_ id: String) -> Bool {
        TaskCompletionPresentation.blockedTaskID(blockedOperation) == id || pending.taskIDsNeedingReview.contains(id)
    }
    func hasPendingEdits(for id: String) -> Bool {
        pending.contains { $0.body["id"] == .string(id) && TaskEditReconciliation.patch($0) != nil }
    }
    var presentationWorkspace: Workspace? {
        workspace.map { TaskCompletionPresentation.workspace($0, operations: pending, blocked: blockedOperation, feedback: completionFeedback) }
    }
    func completionStatus(for task: FTTask) -> String {
        if isTaskPaused(task.id) {
            return workspace?.tasks.first(where: { $0.id == task.id })?.status ?? task.status
        }
        return completionFeedback[task.id]?.status ?? TaskCompletionPresentation.task(task, operations: pending, blocked: blockedOperation).status
    }
    func canComplete(_ task: FTTask, in displayedWorkspace: Workspace? = nil) -> Bool {
        let current = displayedWorkspace ?? presentationWorkspace ?? workspace
        return task.deletedAt == nil && task.status != "archived" && completionFeedback[task.id] == nil
            && !isTaskPaused(task.id)
            && (completionStatus(for: task) == "done" || !(current?.hasUnfinishedPrerequisites(for: task) ?? false))
    }
    func connectLiveWorkspace() {
        // Keep an existing live workspace's storage identity and pending changes.
        // APIClient resolves legacy identities to the current website domain.
        let alreadyLive = (try? client.baseURL.absoluteString) == APIClient.liveServer
        connect(to: alreadyLive ? server : APIClient.liveServer)
    }
    func selectSection(_ section: String) {
        if selectedSection == section {
            sectionReselectionIDs[section] = UUID()
        } else {
            selectedSection = section
        }
    }
    func showToday() {
        if selectedSection == "today" {
            selectSection("today")
            return
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { selectedSection = "today" }
        Task { @MainActor in
            // Let SwiftUI reveal the retained page before scrolling it.
            await Task.yield()
            guard selectedSection == "today" else { return }
            sectionReselectionIDs["today"] = UUID()
        }
    }
    func start() { loadStoredWorkspace() }
    private func loadStoredWorkspace() {
        guard !loaded else { return }; loaded = true
        NativeSyncLog.record(SharedStorage.extensionsAvailable ? "storage_app_group" : "storage_app_private")
        if let data = Keychain.load(server), let saved = try? JSONDecoder().decode(NativeSession.self, from: data) { session = saved; connected = true }
        #if DEBUG && (os(macOS) || targetEnvironment(simulator))
        // Local integration tests provision a real PKCE-issued session. This is
        // never compiled into physical iPhone builds and cannot target remote hosts.
        if session == nil, ["localhost", "127.0.0.1"].contains(URL(string: server)?.host ?? ""),
           let encoded = ProcessInfo.processInfo.environment["FOLLOWTHROUGH_SESSION"], let data = Data(base64Encoded: encoded),
           let supplied = try? JSONDecoder().decode(NativeSession.self, from: data) {
            do { try accept(supplied) } catch { self.error = error.localizedDescription }
        }
        #endif
        if session != nil {
            try? SharedStorage.bind(identity)
            if let data = try? Data(contentsOf: cacheURL), let cache = try? JSONDecoder().decode(CachedWorkspace.self, from: data), cache.identity == identity { workspace = cache.workspace }
            if let data = try? Data(contentsOf: queueURL), let queue = try? JSONDecoder().decode(CachedOutbox.self, from: data), queue.identity == identity {
                pending = queue.operations
                acceptedWatchActions = queue.acceptedWatchActions ?? []
            }
            importPhotoCaptures()
            openPendingTask()
            NativeSyncLog.record("outbox_loaded", count: pending.count)
        }
        updateWidget()
    }
    private var identity: String { server + ":" + (session?.ownerId ?? "") }
    var liveWorkspaceID: String? {
        connected && !authorizing && workspace != nil ? identity : nil
    }
    var watchWorkspaceID: String? {
        guard session != nil else { return nil }
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func prepareWatchConnection() {
        loadStoredWorkspace()
        // A Watch refresh also fetches a fresh plan when there are no queued
        // changes and the phone app has not been opened in the foreground.
        if connected { Task { await sync() } }
    }
    // Include saved offline progress and completions without the temporary checkmark animation.
    var upNextWorkspace: Workspace? {
        guard let workspace, !pending.isEmpty else { return workspace }
        return TaskCompletionPresentation.workspace(workspace, operations: pending, blocked: blockedOperation, feedback: [:])
    }
    var watchPlan: WatchPlanSnapshot? {
        guard let workspaceID = watchWorkspaceID else { return nil }
        return upNextWorkspace?.watchSnapshot(workspaceID: workspaceID, now: .now)
    }

    private func publishWatchWorkspace() {
        #if os(iOS)
        PhoneWatchCaptureRelay.shared.publishWorkspace()
        #endif
    }
    private var suggestionCacheURL: URL { SharedStorage.directory.appendingPathComponent("suggestions.sealed") }
    private var suggestionCacheKey: SymmetricKey? {
        session.map { SymmetricKey(data: SHA256.hash(data: Data($0.refreshToken.utf8))) }
    }
    private func loadSuggestionCache() -> SuggestionResponse? {
        guard let key = suggestionCacheKey,
              let data = try? Data(contentsOf: suggestionCacheURL),
              let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: key, authenticating: Data(identity.utf8)),
              let cache = try? JSONDecoder().decode(CachedSuggestions.self, from: plain), cache.identity == identity else { return nil }
        var response = cache.response
        response.suggestions.removeAll { $0.kind == "gmail" || $0.expired() }
        if response.suggestions.count != cache.response.suggestions.count { saveSuggestionCache(response) }
        return response
    }
    private func saveSuggestionCache(_ response: SuggestionResponse) {
        var response = response
        response.suggestions.removeAll { $0.kind == "gmail" }
        guard let key = suggestionCacheKey,
              let data = try? JSONEncoder().encode(CachedSuggestions(identity: identity, response: response)),
              let sealed = try? AES.GCM.seal(data, using: key, authenticating: Data(identity.utf8)).combined else { return }
        try? sealed.write(to: suggestionCacheURL, options: .atomic)
        try? FileManager.default.removeItem(at: SharedStorage.directory.appendingPathComponent("suggestions.json"))
    }
    func refreshSuggestions(check: Bool = false, force: Bool = false) async {
        guard session != nil, !updatingSuggestions, suggestionRefreshTask == nil else { return }
        if suggestions == nil { suggestions = loadSuggestionCache() }
        let requestedRevision = workspace?.revision
        let workspaceIdentity = identity
        let refresh = Task<SuggestionResponse, Error> { @MainActor in
            do {
                return try await authorized("api/native/suggestions", method: check ? "POST" : "GET", body: check ? ["action": .string("refresh"), "force": .bool(force)] : nil)
            } catch let failure as APIError where check && failure.status == 409 {
                // Another check owns the lock. Read the saved queue quietly.
                return try await authorized("api/native/suggestions")
            }
        }
        suggestionRefreshTask = refresh
        defer { suggestionRefreshTask = nil }
        do {
            let result = try await refresh.value
            // An explicit decision owns the next response; a background read
            // must never overwrite its accepted/dismissed state.
            guard identity == workspaceIdentity, !updatingSuggestions else { return }
            suggestions = result; suggestionsConnected = true; suggestionsError = nil
            if check { lastSuggestionRevision = requestedRevision }
            saveSuggestionCache(result)
        } catch {
            guard identity == workspaceIdentity, !updatingSuggestions else { return }
            if (error as? APIError)?.status == 404 { suggestions = nil; suggestionsError = nil }
            else if suggestions?.status.available == true { suggestionsError = error.localizedDescription }
            suggestionsConnected = false
        }
    }
    @discardableResult func applySuggestion(_ suggestion: TaskSuggestion, action: String, vote: String? = nil, drafts: [SuggestionDraft]? = nil) async -> Bool {
        guard !updatingSuggestions else { return false }
        updatingSuggestions = true; defer { updatingSuggestions = false }
        // Taps during a check are honored after that check releases its lock.
        // Background checks never disable or dim suggestion controls.
        if let refresh = suggestionRefreshTask { _ = try? await refresh.value }
        do {
            var body: [String: JSONValue] = ["action": .string(action), "id": .string(suggestion.id), "version": .number(Double(suggestion.version))]
            if let vote { body["vote"] = .string(vote) }
            if let drafts { body["drafts"] = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(drafts)) }
            let result: SuggestionResponse = try await authorized("api/native/suggestions", method: "POST", body: body)
            if action == "accept" {
                let followingIDs = presentationSuggestions.drop { $0.id != suggestion.id }.dropFirst().map(\.id)
                let feedback = SuggestionAcceptanceFeedback(before: suggestion, followingIDs: followingIDs)
                suggestionAcceptanceFeedback[suggestion.id] = feedback
                Task { [weak self] in
                    try? await Task.sleep(for: TaskCompletionFeedback.acknowledgmentDuration)
                    guard let self, self.suggestionAcceptanceFeedback[suggestion.id]?.id == feedback.id else { return }
                    self.suggestionAcceptanceFeedback.removeValue(forKey: suggestion.id)
                }
            }
            suggestions = result
            suggestionsConnected = true; suggestionsError = nil
            if let suggestions { saveSuggestionCache(suggestions) }
            if action == "accept" { await sync(afterExternalChange: true) }
            return true
        } catch { suggestionsError = error.localizedDescription; return false }
    }
    func resetSuggestionFeedback() async {
        do { suggestions = try await authorized("api/native/suggestions", method: "POST", body: ["action": .string("reset_feedback")]); suggestionsError = nil }
        catch { suggestionsError = error.localizedDescription }
    }
    func connect(to destination: String? = nil) {
        do {
            guard !authorizing, !syncing, refreshTask == nil else { return }
            signInError = nil
            let target = destination ?? server
            if session != nil { importSharedCaptures() }
            if target != server && !pending.isEmpty {
                error = "Sync your saved changes before switching workspaces. They are still safe on this device."
                Task { await sync() }
                return
            }
            let api = try APIClient(server: target)
            authorizationServer = target
            error = nil
            verifier = try Self.random(); authState = try Self.random()
            let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString().urlSafe
            var components = URLComponents(url: api.baseURL.appendingPathComponent("native/connect"), resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name:"challenge",value:challenge),URLQueryItem(name:"state",value:authState)]
            let session = ASWebAuthenticationSession(url: components.url!, callbackURLScheme: "followthrough") { [weak self] url, failure in
                Task { @MainActor in
                    guard let self else { return }
                    if let url {
                        await self.completeSignIn(url)
                    } else if let failure {
                        self.signInFailed(failure)
                    } else {
                        self.finishSignIn()
                    }
                }
            }
            session.presentationContextProvider = self
            // Use a fresh account choice instead of silently reusing another
            // ChatGPT account from the browser's current profile.
            session.prefersEphemeralWebBrowserSession = true
            authSession = session; authorizing = true
            if !session.start() { finishSignIn(error: "Could not open sign-in. Try again.") }
        } catch { signInFailed(error) }
    }
    private func signInFailed(_ failure: Error) {
        switch failure {
        case let auth as ASWebAuthenticationSessionError where auth.code == .canceledLogin:
            finishSignIn()
        case let network as URLError where network.code == .notConnectedToInternet:
            finishSignIn(error: "You’re offline. Check your connection and try again.")
        case is URLError:
            finishSignIn(error: "Couldn’t reach Followthrough. Check your connection and try again.")
        case let api as APIError where api.status == 401:
            finishSignIn(error: "This sign-in is no longer valid. Please try again.")
        default:
            finishSignIn(error: (failure as? LocalizedError)?.errorDescription ?? "We couldn’t sign you in. Please try again.")
        }
    }
    private func finishSignIn(error message: String? = nil) {
        authorizing = false
        authorizationServer = nil
        verifier = ""; authState = ""
        signInError = connected ? nil : message
        if let message { error = message }
    }
    func completeSignIn(_ url: URL) async {
        guard url.host == "auth", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.queryItems?.first(where: {$0.name == "state"})?.value == authState,
              let code = parts.queryItems?.first(where: {$0.name == "code"})?.value, !verifier.isEmpty,
              let target = authorizationServer else {
            finishSignIn(error: "We couldn’t verify this sign-in. Please try again.")
            return
        }
        do {
            let result: NativeSession = try await APIClient(server: target).send("api/native/session", method:"POST", body:["code":.string(code),"verifier":.string(verifier),"deviceName":.string(Self.deviceName)])
            // Captures may arrive from a shortcut while the browser is open.
            // Preserve them even when a different account uses the same host.
            if session != nil { importSharedCaptures() }
            if (target != server || session?.ownerId != result.ownerId) && !pending.isEmpty {
                let _: [String: Bool]? = try? await APIClient(server: target).send("api/native/session", method: "DELETE", token: result.accessToken)
                throw APIError.response(0, "Your previous workspace still has saved changes. Reconnect to that account and sync them before switching.")
            }
            // Do not discard the current workspace until the new login succeeds
            // and its credential is securely stored. Never move its outbox.
            try Keychain.save(JSONEncoder().encode(result), account: target)
            if target != server || session?.ownerId != result.ownerId { clearLocalData() }
            server = target
            UserDefaults.standard.set(target, forKey: "server")
            try accept(result)
            finishSignIn()
            await sync()
            synchronizeDeviceTimeZone()
        } catch { signInFailed(error) }
    }
    private func accept(_ value: NativeSession) throws {
        if let existing = session, existing.ownerId != value.ownerId { clearLocalData() }
        if session?.sessionId != value.sessionId { purchases.reset() }
        try Keychain.save(JSONEncoder().encode(value), account: server)
        session = value; connected = true
        try SharedStorage.bind(identity)
        publishWatchWorkspace()
    }
    var purchaseWorkspace: String? {
        guard connected, !authorizing, session != nil,
              (try? client.baseURL.absoluteString) == APIClient.liveServer,
              Bundle.main.bundleIdentifier == "com.ethos.followthrough" else { return nil }
        return watchWorkspaceID
    }

    var membershipDisplay: MembershipDisplay {
        let source: MembershipDisplay.Source
        if !connected || authorizing { source = .disconnected }
        else if purchaseWorkspace != nil { source = .store(purchases.environment) }
        else { source = .local }
        // A successful workspace response can contain a failed membership lookup.
        let membership = workspace?.membership
        let failed = syncFailed || purchases.needsAttention || membership?.status == "unavailable"
        return MembershipDisplay(source: source,
            snapshot: membership.map { PurchaseEnvironment(membershipSandbox: $0.sandbox) },
            failed: !syncing && failed)
    }

    var displayedMembership: FTMembership? {
        membershipDisplay.state == .ready ? workspace?.membership : nil
    }

    func purchaseRequest(_ action: String, workspaceID: String, attemptID: UUID? = nil,
                         signedTransaction: String? = nil, signedAppTransaction: String? = nil,
                         verifiedStore: PurchaseEnvironment? = nil) async throws -> PurchaseReply {
        guard purchaseWorkspace == workspaceID else { throw StorePurchaseError.accountChanged }
        guard let target = verifiedStore ?? purchases.environment else { throw StorePurchaseError.wrongStore }
        var body: [String: JSONValue] = [
            "action": .string(action), "expectedEnvironment": .string(target.rawValue)
        ]
        if let attemptID { body["attemptId"] = .string(attemptID.uuidString) }
        if let signedTransaction { body["signedTransaction"] = .string(signedTransaction) }
        if let signedAppTransaction { body["signedAppTransaction"] = .string(signedAppTransaction) }
        let reply: PurchaseReply = try await authorized("api/native/purchases", method: "POST", body: body)
        guard purchaseWorkspace == workspaceID else { throw StorePurchaseError.accountChanged }
        guard reply.environment == target.rawValue else { throw StorePurchaseError.wrongStore }
        return reply
    }

    private func access(forceRefresh: Bool = false) async throws -> String {
        guard var value = session else { throw APIError.response(401, "Connect your workspace first.") }
        if forceRefresh || value.expiresAt < Date().timeIntervalSince1970 * 1000 + 60_000 {
            // Settings and foreground sync can request access together. Share one
            // refresh so they cannot invalidate each other's new access token.
            if refreshTask == nil {
                let api = try client, refreshToken = value.refreshToken
                refreshTask = Task { try await api.send("api/native/session", method:"POST", body:["refreshToken":.string(refreshToken)]) }
            }
            defer { refreshTask = nil }
            value = try await refreshTask!.value
            guard session?.sessionId == value.sessionId else { throw StorePurchaseError.accountChanged }
            try accept(value)
        }
        return value.accessToken
    }
    private func authorized<T: Decodable & Sendable>(_ path: String, method: String = "GET", body: [String: JSONValue]? = nil) async throws -> T {
        let originalSession = session?.sessionId
        var token = try await access()
        var refreshedToken = false
        var refreshedStore = false
        while true {
            guard originalSession == session?.sessionId else { throw StorePurchaseError.accountChanged }
            do { return try await client.send(path, method: method, body: body, token: token) }
            catch let failure as APIError where failure.status == 401 && !refreshedToken {
                guard originalSession == session?.sessionId else { throw StorePurchaseError.accountChanged }
                refreshedToken = true
                NativeSyncLog.record("authorization_retry")
                token = try await access(forceRefresh: session?.accessToken == token)
            } catch is InstallationVerificationRequired where !refreshedStore && path != "api/native/purchases" {
                // Only retry a request that the server rejected before execution.
                // Keep its original mutation ID, and never retry across accounts.
                guard originalSession == session?.sessionId, let workspace = purchaseWorkspace else {
                    throw InstallationVerificationRequired()
                }
                refreshedStore = true
                try await purchases.renewInstallation(self, workspace: workspace)
                guard originalSession == session?.sessionId else { throw StorePurchaseError.accountChanged }
                token = try await access()
            }
        }
    }

    private struct TaskEditNeedsReview: Error {}

    private func sendQueued(_ initial: PendingMutation, workspaceIdentity: String) async throws -> MutationResult {
        var operation = initial
        for attempt in 0..<3 {
            var body = operation.body; body["requestId"] = .string(operation.id)
            do { return try await authorized(operation.endpoint, method: "POST", body: body) }
            catch let failure as APIError where failure.status == 409 {
                if case .string("capture_tasks") = operation.body["action"], attempt < 2 { continue }
                guard TaskEditReconciliation.patch(operation) != nil,
                      case .string(let id) = operation.body["id"] else { throw failure }
                let latest: Workspace = try await authorized("api/native/workspace")
                guard identity == workspaceIdentity else { throw CancellationError() }
                workspace = latest
                guard let task = latest.tasks.first(where: { $0.id == id }) else { throw TaskEditNeedsReview() }
                switch TaskEditReconciliation.resolve(operation, latest: task) {
                case .alreadyApplied:
                    NativeSyncLog.record("edit_already_applied", count: pending.count)
                    return MutationResult(state: latest, result: nil)
                case .retry(let rebased):
                    guard attempt < 2 else {
                        throw APIError.response(503, "This task is still changing. Your edit is saved and will sync again.")
                    }
                    guard let index = pending.firstIndex(where: { $0.id == operation.id }) else { throw CancellationError() }
                    pending[index] = rebased
                    guard persist() else {
                        pending[index] = operation
                        throw APIError.response(0, storageError ?? "Could not save this edit on this device.")
                    }
                    operation = rebased
                    NativeSyncLog.record("edit_rebased", count: pending.count)
                case .review:
                    throw TaskEditNeedsReview()
                }
            }
        }
        throw APIError.response(503, "Your workspace is busy. Your change is saved on this device.")
    }

    private struct WorkspaceRevision: Decodable, Sendable {
        let revision: Int
    }

    // A waiting request must never occupy the mutation queue. Only a newer
    // revision wakes the normal sync path, which owns all workspace writes.
    func observeWorkspaceChanges(in workspaceID: String) async {
        var retryDelay = 2
        var fallbackUntil: ContinuousClock.Instant?
        while !Task.isCancelled, liveWorkspaceID == workspaceID {
            if let syncTask { await syncTask.value }
            guard !Task.isCancelled, liveWorkspaceID == workspaceID, let workspace else { return }
            let canWait = workspace.supportsChangeWait == true && (fallbackUntil.map { $0 <= .now } ?? true)
            do {
                let notice: WorkspaceRevision
                if canWait {
                    notice = try await authorized("api/native/workspace", method: "POST", body: [
                        "action": .string("wait_for_change"), "revision": .number(Double(workspace.revision))
                    ])
                } else {
                    // Older servers only support snapshots. Keep this read quiet
                    // so unchanged results don't reload widgets or suggestions.
                    try await Task.sleep(for: .seconds(4))
                    guard liveWorkspaceID == workspaceID, syncTask == nil else { continue }
                    notice = try await authorized("api/native/workspace")
                }
                try Task.checkCancellation()
                // Our own save may already have delivered this revision.
                if let syncTask { await syncTask.value }
                guard !Task.isCancelled, liveWorkspaceID == workspaceID, let current = self.workspace else { return }
                if notice.revision > current.revision {
                    await sync(afterExternalChange: true)
                    if let revision = self.workspace?.revision, revision < notice.revision {
                        // A failed sync must not keep waking on the same notice.
                        try await Task.sleep(for: .seconds(retryDelay))
                        retryDelay = min(60, retryDelay * 2)
                        continue
                    }
                }
                retryDelay = 2
                if canWait { try await Task.sleep(for: .milliseconds(250)) }
            } catch {
                guard !Task.isCancelled, liveWorkspaceID == workspaceID else { return }
                if canWait { fallbackUntil = .now.advanced(by: .seconds(60)) }
                do { try await Task.sleep(for: .seconds(retryDelay)) }
                catch { return }
                retryDelay = min(60, retryDelay * 2)
            }
        }
    }

    func syncPeriodically() async {
        while !Task.isCancelled {
            // Align reads to session boundaries even when the scheduler
            // rolls work forward without changing the workspace revision.
            let now = Date.now
            let boundary = upNextWorkspace?.upcomingBlocks(at: now).upNext(at: now)?.end
            let delay = boundary.map { $0.timeIntervalSince(now) } ?? .infinity
            do { try await Task.sleep(for: .seconds(min(60, delay))) }
            catch { return }
            if delay <= 60 { await sync(afterExternalChange: true) }
            else { await refreshWorkspaceIfDue() }
        }
    }

    func refreshWorkspaceIfDue() async {
        if let syncTask {
            await syncTask.value
        } else if hasChangesToSend || lastSyncAttempt.map({ $0.duration(to: .now) >= .seconds(5) }) != false {
            await sync()
        }
    }

    func sync(afterExternalChange: Bool = false) async {
        guard connected, !authorizing, !closingAccount else { return }
        if let syncTask {
            if afterExternalChange { workspaceRefreshRequested = true }
            await syncTask.value
            return
        }
        syncing = true
        syncFailed = false
        let workspaceIdentity = identity
        let task = Task { await performSync(workspaceIdentity: workspaceIdentity) }
        syncTask = task
        await task.value
    }

    private func performSync(workspaceIdentity: String) async {
        defer {
            if identity == workspaceIdentity { lastSyncAttempt = .now }
            syncing = false
            syncTask = nil
        }
        do {
            repeat {
                workspaceRefreshRequested = false
                try await syncPass(workspaceIdentity: workspaceIdentity)
                // New edits can arrive while a workspace read is in flight.
            } while identity == workspaceIdentity && connected && (hasChangesToSend || workspaceRefreshRequested)
        } catch {
            guard identity == workspaceIdentity else { return }
            NativeSyncLog.record("sync_failed", status: (error as? APIError)?.status, count: pending.count)
            syncFailed = true
            self.error = error.localizedDescription
            if let receipt = captureReceipt, pending.contains(where: { $0.id == receipt.id }),
               captureRejection(for: receipt.id) == nil {
                captureReceipt?.phase = .queued(error.localizedDescription)
            }
            if let receipt = photoSaveReceipt, pending.contains(where: { $0.id == receipt.id }) {
                photoSaveReceipt?.phase = blockingMutationID == receipt.id
                    ? .needsAttention(error.localizedDescription) : .queued(error.localizedDescription)
            }
            if (error as? APIError)?.status == 401 { connected = false }
            if blockedMutation, let latest: Workspace = try? await authorized("api/native/workspace"),
               identity == workspaceIdentity, workspace != latest {
                workspace = latest
                persist()
            }
            if identity == workspaceIdentity { updateWidget() }
        }
    }

    private func syncPass(workspaceIdentity: String) async throws {
        importSharedCaptures()
        var receivedWorkspace = false
        while !blockedMutation, let operation = pending.nextSendableMutation {
            if captureReceipt?.id == operation.id { captureReceipt?.phase = .sending }
            if photoSaveReceipt?.id == operation.id { photoSaveReceipt?.phase = .sending }
            /* Previous notification receipt delivery.
            #if os(iOS)
            let receiptWorkspaceID = operation.sendsCaptureReceipt == true ? watchWorkspaceID : nil
            #endif
            */
            do {
                let result = try await sendQueued(operation, workspaceIdentity: workspaceIdentity)
                guard identity == workspaceIdentity else { throw CancellationError() }
                var captured: [FTTask]?
                let reviewedGroup: String? = {
                    if case .string("capture_tasks") = operation.body["action"], case .string(let group) = operation.body["captureGroupId"] { return group }
                    return nil
                }()
                if operation.endpoint == "api/native/inbox" || reviewedGroup != nil {
                    let group = reviewedGroup ?? photoCaptureGroup(operation.id)
                    guard let confirmed = result.confirmedCapture(group: group) else {
                        throw APIError.response(503, "Could not confirm the added tasks. Your request is safe on this device. Retry to check it without creating duplicates.")
                    }
                    if reviewedGroup != nil, case .array(let expected) = operation.body["captures"], confirmed.count != expected.count {
                        throw APIError.response(503, "Could not confirm every reviewed task. Your drafts are safe on this device. Retry without creating duplicates.")
                    }
                    captured = confirmed
                }
                /* Previous notification receipt delivery.
                #if os(iOS)
                if let captured, let receiptWorkspaceID {
                    await ControlCaptureNotifications.showSavedReceipt(
                        requestID: operation.id, workspaceID: receiptWorkspaceID, tasks: captured, workspace: result.state
                    )
                }
                #endif
                */
                guard identity == workspaceIdentity,
                      let index = pending.firstIndex(where: { $0.id == operation.id }) else { throw CancellationError() }
                let beforeAcknowledgment = pending
                let acknowledged = pending.remove(at: index)
                if workspace != result.state { workspace = result.state }
                receivedWorkspace = true
                if case .string(let id) = acknowledged.body["id"],
                   let confirmed = result.state.tasks.first(where: { $0.id == id }) {
                    for nextIndex in index..<pending.count {
                        pending[nextIndex] = TaskEditReconciliation.advance(pending[nextIndex], after: acknowledged, confirmed: confirmed)
                    }
                }
                guard persist() else {
                    pending = beforeAcknowledgment
                    throw APIError.response(0, storageError ?? "Could not save synchronization progress on this device.")
                }
                if reviewedGroup != nil {
                    try? PhotoCaptureInbox.remove(operation.id)
                    if photoSaveReceipt?.id == operation.id, let captured { photoSaveReceipt?.phase = .saved(captured) }
                }
                NativeSyncLog.record("mutation_saved", count: pending.count)
                #if os(iOS)
                if captured != nil { PhoneWatchCaptureRelay.shared.captureSaved(requestID: operation.id) }
                #endif
                if let captured, shortcutCaptureIDs[operation.id] != nil {
                    shortcutCaptureIDs[operation.id] = captured.map(\.id)
                }
                if let captured, captureReceipt?.id == operation.id {
                    captureReceipt?.phase = .saved(captured)
                    if captureText == captureReceipt?.source { captureText = "" }
                }
            } catch is TaskEditNeedsReview {
                guard let index = pending.firstIndex(where: { $0.id == operation.id }) else { throw CancellationError() }
                pending[index].needsTaskReview = true
                guard persist() else {
                    pending[index].needsTaskReview = nil
                    throw APIError.response(0, storageError ?? "Could not save this edit on this device.")
                }
                if let id = pending[index].taskIDNeedingReview { completionFeedback.removeValue(forKey: id) }
                receivedWorkspace = true
                NativeSyncLog.record("edit_needs_review", count: pending.count)
            } catch let failure as APIError {
                guard identity == workspaceIdentity else { throw CancellationError() }
                // Only a definitive inbox rejection can be edited with a new
                // request ID. Ambiguous failures still retry the original ID.
                if operation.endpoint == "api/native/inbox", failure.status == 400 || failure.status == 409 {
                    guard let index = pending.firstIndex(where: { $0.id == operation.id }) else { throw CancellationError() }
                    pending[index].captureRejection = failure.localizedDescription
                    guard persist() else {
                        pending[index].captureRejection = nil
                        throw APIError.response(0, storageError ?? "Could not save the rejected request on this device.")
                    }
                    if captureReceipt?.id == operation.id {
                        captureReceipt?.phase = .needsAttention(failure.localizedDescription)
                    }
                    continue
                }
                if failure.status == 409 || failure.status == 400 || (failure.status == 413 && operation.body["action"] == .string("capture_tasks")) {
                    blockingMutationID = operation.id
                }
                /* Previous notification receipt delivery.
                #if os(iOS)
                if blockingMutationID == operation.id, let receiptWorkspaceID, watchWorkspaceID == receiptWorkspaceID {
                    ControlCaptureNotifications.showCaptureProblem(requestID: operation.id)
                }
                #endif
                */
                throw failure
            }
        }
        // A successful mutation already returns the authoritative workspace.
        if !receivedWorkspace {
            let latest: Workspace = try await authorized("api/native/workspace")
            guard identity == workspaceIdentity else { throw CancellationError() }
            if workspace != latest || storageError != nil {
                workspace = latest
                persist()
            }
        }
        try revisitSavedTaskEdits()
        await refreshSuggestions(check: suggestions?.status.available == true && lastSuggestionRevision != workspace?.revision && selectedSection == "today")
        guard identity == workspaceIdentity else { throw CancellationError() }
        openPendingTask()
        lastSynced = .now
        if !blockedMutation { error = storageError }
        updateWidget()
    }

    private func revisitSavedTaskEdits() throws {
        guard let workspace else { return }
        let previous = pending
        var changed = false
        for operation in previous where operation.id != taskConflict?.id {
            guard let taskID = operation.taskIDNeedingReview,
                  let latest = workspace.tasks.first(where: { $0.id == taskID }),
                  let index = pending.firstIndex(where: { $0.id == operation.id }) else { continue }
            switch TaskEditReconciliation.resolve(operation, latest: latest) {
            case .alreadyApplied:
                pending.remove(at: index)
                for nextIndex in index..<pending.count {
                    pending[nextIndex] = TaskEditReconciliation.advance(pending[nextIndex], after: operation, confirmed: latest)
                }
            case .retry(var rebased):
                rebased.needsTaskReview = nil
                pending[index] = rebased
            case .review:
                continue
            }
            changed = true
        }
        if changed, !persist() {
            pending = previous
            throw APIError.response(0, storageError ?? "Could not save this edit on this device.")
        }
    }

    // A sheet can present another sheet. Only the frontmost one may accept a
    // new capture. Opening a sheet from the card (e.g. See Pro) leaves it below.
    private var captureSheets: [UUID] = []
    private var captureTarget: UUID?

    func captureSheetAppeared(_ id: UUID) {
        guard !captureSheets.contains(id) else { return }
        captureSheets.append(id)
    }

    func captureSheetDisappeared(_ id: UUID) {
        captureSheets.removeAll { $0 == id }
        if captureTarget == id { captureTarget = captureSheets.last }
        if captureSheets.isEmpty { openPendingTask() }
    }

    var captureOverSheet: Bool {
        #if os(iOS)
        !captureSheets.isEmpty || selectedTask != nil || photoReviewPresented || projectEditor != nil
        #else
        false
        #endif
    }

    #if os(iOS)
    func openTaskCapture() {
        pendingTaskID = nil
        // A foreground refresh may already be retrying a queued capture.
        // Clear only its presentation. The outbox keeps the original request ID.
        switch captureReceipt?.phase {
        case .saved, .queued, .sending:
            finishCapture(another: true)
        case .needsAttention, nil:
            break
        }
        focusCapture()
    }
    #endif

    func focusCapture() {
        #if os(macOS)
        guard selectedTask == nil else { return }
        #endif
        captureTarget = captureSheets.last
        captureFocused = true
        captureFocusRequestID = UUID()
    }
    func presentsCapture(on sheet: UUID?) -> Bool {
        guard captureFocused else { return false }
        if let sheet { return captureSheets.last == sheet && captureTarget == sheet }
        return !captureOverSheet
    }
    func dismissCaptureFocus() {
        captureFocused = false
        // A confirmed result belongs to the capture the user just finished.
        // Keep drafts and unconfirmed requests available for editing/retry.
        if case .saved = captureReceipt?.phase {
            finishCapture()
        }
    }
    func finishCapture(another: Bool = false) {
        if captureText == captureReceipt?.source { captureText = "" }
        captureReceipt = nil
        if !another { captureFocused = false }
    }
    #if os(macOS)
    func editBlockedCapture() {
        guard let receipt = captureReceipt, captureRejection(for: receipt.id) != nil else { return }
        discardSavedChange(id: receipt.id)
    }
    #endif

    func correctCapture(id: String, source: String) -> Bool {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf16.count <= 8000 else {
            error = "Enter a task with up to 8,000 characters."
            return false
        }
        guard !authorizing, let index = pending.firstIndex(where: { $0.id == id && $0.captureRejection != nil }) else {
            error = "This request is no longer available to edit."
            return false
        }
        // Replace the paused request atomically. Neither opening the editor
        // nor cancelling it removes the original from durable storage.
        let previous = pending[index]
        let replacement = PendingMutation(endpoint: "api/native/inbox", body: ["source": .string(text)], title: text)
        pending[index] = replacement
        guard persist() else { pending[index] = previous; return false }
        if captureReceipt?.id == id {
            captureText = text
            captureReceipt = CaptureReceipt(id: replacement.id, source: text, phase: .queued(nil))
        }
        Task { await sync(afterExternalChange: true) }
        return true
    }
    func synchronizeDeviceTimeZone() {
        guard connected, let workspace else { return }
        let zone = TimeZone.autoupdatingCurrent.identifier
        guard workspace.settings.timeZone != zone else { return }
        let alreadyQueued = pending.contains { operation in
            guard case .object(let settings)? = operation.body["settings"],
                  case .string(let queuedZone)? = settings["timeZone"] else { return false }
            return queuedZone == zone
        }
        guard !alreadyQueued else { return }
        mutate(action: "update_settings", title: "Device time zone", fields: ["settings": .object(["timeZone": .string(zone)])])
    }
    @discardableResult func capture(_ source: String) -> Bool {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, captureReceipt == nil else { return false }
        guard source.utf16.count <= 8000 else { error = "Keep a capture under 8,000 characters. Your text is still here."; return false }
        let operation = PendingMutation(endpoint:"api/native/inbox",body:["source":.string(source)],title:source)
        guard enqueue(operation) else { return false }
        captureText = source
        captureReceipt = CaptureReceipt(id: operation.id, source: source, phase: .queued(nil))
        return true
    }
    /// Shortcuts supplies input and owns its UI; share the app's durable queue.
    func captureFromShortcut(_ source: String) async throws -> [String]? {
        let operation = try externalCaptureOperation(source)
        shortcutCaptureIDs[operation.id] = []
        defer { shortcutCaptureIDs.removeValue(forKey: operation.id) }
        guard enqueue(operation) else {
            throw APIError.response(0, error ?? "Could not save your request on this device.")
        }
        // Return as soon as this request is confirmed, without waiting for
        // unrelated workspace refreshes or altering the user's open draft.
        for _ in 0..<200 {
            if let ids = shortcutCaptureIDs[operation.id], !ids.isEmpty { return ids }
            if captureRejection(for: operation.id) != nil { break }
            try await Task.sleep(for: .milliseconds(100))
            if !syncing { break }
        }
        if let ids = shortcutCaptureIDs[operation.id], !ids.isEmpty { return ids }
        if let rejection = captureRejection(for: operation.id) {
            throw APIError.response(400, rejection)
        }
        return nil
    }

    private func externalCaptureOperation(_ source: String) throws -> PendingMutation {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, source.utf16.count <= 8000 else {
            throw APIError.response(400, "Enter a task with up to 8,000 characters.")
        }
        loadStoredWorkspace()
        guard session != nil else {
            throw APIError.response(401, "Open Followthrough and sign in before capturing a task.")
        }
        return PendingMutation(endpoint: "api/native/inbox", body: ["source": .string(source)], title: source)
    }

    #if os(iOS)
    func openShortcutTask(id: String) {
        loadStoredWorkspace()
        dismissCaptureFocus()
        pendingTaskID = id
        openPendingTask()
    }

    /* Previous long-press capture and receipt handling.
    func captureFromControl(_ source: String) async throws {
        var operation = try externalCaptureOperation(source)
        operation.sendsCaptureReceipt = true
        guard enqueue(operation) else {
            throw APIError.response(0, error ?? "Could not save your request on this device.")
        }
        ControlCaptureNotifications.logger.notice("Control capture queued for sync")
        // The notification action keeps the process running while an in-flight
        // workspace sync finishes and the queued capture gets its turn.
        for _ in 0..<200 {
            guard pending.contains(where: { $0.id == operation.id }),
                  blockingMutationID != operation.id,
                  !Task.isCancelled else { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    func openControlCaptureReceipt(_ target: ControlCaptureReceiptTarget) {
        loadStoredWorkspace()
        guard target.workspaceID == watchWorkspaceID, selectedTask == nil, !photoReviewPresented else { return }
        if workspace?.tasks.contains(where: { $0.id == target.taskID && $0.deletedAt != nil }) == true { return }
        dismissCaptureFocus()
        pendingTaskID = target.taskID
        openPendingTask()
        if selectedTask?.id == target.taskID {
            ControlCaptureNotifications.logger.notice("Capture receipt opened task details")
        }
    }
    */
    #endif

    /// A Watch acknowledgment transfers responsibility only after a durable save.
    func captureFromWatch(_ request: WatchCaptureRequest) throws {
        loadStoredWorkspace()
        guard session != nil else { throw WatchCaptureError.connectPhone }
        guard request.workspaceID == watchWorkspaceID else { throw WatchCaptureError.accountChanged }
        if let action = request.taskAction {
            try acceptTaskAction(action, requestID: request.id)
            return
        }
        if let existing = pending.first(where: { $0.id == request.id }) {
            guard existing.endpoint == "api/native/inbox",
                  case .string(let source)? = existing.body["source"], source == request.source else {
                throw WatchCaptureError.invalidRequest
            }
            Task { await sync() }
            return
        }
        let group = "capture_" + SHA256.hash(data: Data(((session?.ownerId ?? "") + ":" + request.id).utf8)).map { String(format: "%02x", $0) }.joined()
        if workspace?.tasks.contains(where: { $0.captureGroupId == group }) == true { return }
        let operation = PendingMutation(id: request.id, endpoint: "api/native/inbox", body: ["source": .string(request.source)], title: request.source)
        guard enqueue(operation) else { throw APIError.response(0, error ?? "Could not save your request on this iPhone.") }
    }

    func watchCaptureResult(for request: WatchCaptureRequest) -> WatchCaptureResult? {
        guard request.taskAction == nil, request.workspaceID == watchWorkspaceID,
              !pending.contains(where: { $0.id == request.id }), let workspace else { return nil }
        let group = "capture_" + SHA256.hash(data: Data(((session?.ownerId ?? "") + ":" + request.id).utf8)).map { String(format: "%02x", $0) }.joined()
        guard let tasks = MutationResult(state: workspace, result: nil).confirmedCapture(group: group) else { return nil }
        return WatchCaptureResult(id: request.id, workspaceID: request.workspaceID,
            tasks: tasks.prefix(16).map(workspace.watchTask), totalTaskCount: tasks.count)
    }

    func watchCaptureFailure(for request: WatchCaptureRequest) -> String? {
        if let rejection = captureRejection(for: request.id) { return rejection }
        guard blockingMutationID == request.id else { return nil }
        return error ?? "This capture needs attention in Followthrough on your iPhone. Your request is saved."
    }

    private func acceptTaskAction(_ action: WatchTaskAction, requestID: String) throws {
        if acceptedWatchActions.contains(requestID) { Task { await sync() }; return }
        if let operation = pending.first(where: { $0.id == requestID }) {
            guard operation.endpoint == "api/native/workspace", case .string(let id) = operation.body["id"], id == action.taskID else {
                throw WatchCaptureError.invalidRequest
            }
            let previous = acceptedWatchActions
            acceptedWatchActions = Array((previous + [requestID]).suffix(2048))
            guard persist() else { acceptedWatchActions = previous; throw WatchCaptureError.storage }
            Task { await sync() }
            return
        }
        // The server retains request IDs after saving, so transport retries can
        // never add time twice. A refreshed snapshot also rejects stale actions.
        guard let workspace, let task = workspace.tasks.first(where: { $0.id == action.taskID }), task.active else {
            throw WatchTaskActionError.unavailable
        }
        guard task.updatedAt == action.updatedAt else { throw WatchTaskActionError.stale }
        var fields: [String: JSONValue] = ["expectedUpdatedAt": .string(action.updatedAt)]
        switch action.kind {
        case .complete:
            guard !workspace.hasUnfinishedPrerequisites(for: task) else { throw WatchTaskActionError.blocked }
            fields["status"] = .string("done")
        case .addTime:
            let time = try WatchTaskActionPolicy.addedTime(estimate: task.estimateMinutes, remaining: task.remainingMinutes)
            fields["estimateMinutes"] = .number(Double(time.estimate))
            fields["remainingMinutes"] = .number(Double(time.remaining))
        case .postpone, .nextWeek:
            guard task.status == "ready" else { throw WatchTaskActionError.unavailable }
            fields["notBefore"] = .string(try nextWorkday(for: task, in: workspace, nextWeek: action.kind == .nextWeek))
        case .trash: break
        }
        let body: [String: JSONValue] = action.kind == .trash
            ? ["action": .string("delete_task"), "id": .string(task.id), "expectedUpdatedAt": .string(action.updatedAt)]
            : ["action": .string("update_task"), "id": .string(task.id), "task": .object(fields)]
        let operation = PendingMutation(id: requestID, endpoint: "api/native/workspace", body: body, title: task.title, baseTask: task)
        let previous = acceptedWatchActions
        acceptedWatchActions = Array((previous + [requestID]).suffix(2048))
        guard enqueue(operation) else {
            acceptedWatchActions = previous
            throw APIError.response(0, error ?? "Could not save this action on your iPhone.")
        }
    }

    #if os(iOS)
    /* Previous notification preview and actions.
    func applyControlCaptureAction(_ action: ControlCaptureTaskAction, target: ControlCaptureTarget, requestID: String) async throws -> Bool {
        loadStoredWorkspace()
        guard target.workspaceID == watchWorkspaceID else { throw WatchCaptureError.accountChanged }
        if !acceptedWatchActions.contains(requestID) {
            guard let preview = controlCapturePreview(), preview.target == target, preview.actions.contains(action) else {
                throw WatchTaskActionError.stale
            }
        }
        let taskAction = WatchTaskAction(taskID: target.taskID, updatedAt: target.updatedAt,
                                         kind: action == .complete ? .complete : .postpone)
        try acceptTaskAction(taskAction, requestID: requestID)
        ControlCapturePreview.publish(controlCapturePreview())
        await sync()
        guard target.workspaceID == watchWorkspaceID else { throw WatchCaptureError.accountChanged }
        if blockingMutationID == requestID || pending.contains(where: { $0.id == requestID && $0.taskIDNeedingReview != nil }) {
            throw WatchTaskActionError.stale
        }
        return !pending.contains { $0.id == requestID }
    }

    private func controlCapturePreview() -> ControlCapturePreview? {
        guard let workspace, let workspaceID = watchWorkspaceID,
              workspace.membership?.widgetAccess.allowsQuickEntry(at: .now) != false,
              let task = upNextWorkspace?.nextScheduledTask(), task.active,
              !pending.contains(where: { $0.body["id"] == .string(task.id) }) else { return nil }

        var actions: [ControlCaptureTaskAction] = []
        if !workspace.hasUnfinishedPrerequisites(for: task) { actions.append(.complete) }
        if task.status == "ready", (try? nextWorkday(for: task, in: workspace)) != nil { actions.append(.postpone) }
        guard !actions.isEmpty else { return nil }

        return ControlCapturePreview(
            target: ControlCaptureTarget(workspaceID: workspaceID, taskID: task.id, updatedAt: task.updatedAt),
            title: task.title, projectLabel: workspace.project(task.projectId)?.label, actions: actions,
            accessEndsAt: workspace.membership?.accessEnd
        )
    }
    */
    #endif

    private func nextWorkday(for task: FTTask, in workspace: Workspace, nextWeek: Bool = false) throws -> String {
        let nextBlock = workspace.blocks.filter { $0.taskId == task.id && $0.endDate > .now }
            .min { $0.startDate < $1.startDate }
        return try WatchTaskActionPolicy.postpone(
            from: nextBlock?.startDate ?? .now, timeZone: workspace.settings.timeZone,
            workDays: workspace.settings.workDays, dueDate: task.dueDate, nextWeek: nextWeek
        )
    }
    @discardableResult func mutate(action: String, title: String, fields: [String: JSONValue] = [:]) -> Bool {
        var body = fields; body["action"] = .string(action)
        return enqueue(.init(endpoint:"api/native/workspace",body:body,title:title))
    }
    @discardableResult private func enqueue(_ operation: PendingMutation, startSync: Bool = true) -> Bool {
        guard !authorizing else { error = "Finish connecting your workspace before saving a task."; return false }
        pending.append(operation)
        guard persist() else { pending.removeLast(); return false }
        if TaskEditReconciliation.patch(operation)?["status"] != nil { updateWidget() }
        if startSync { Task { await sync() } }
        return true
    }
    @discardableResult func updateTask(_ task: FTTask, fields: [String: JSONValue]) -> Bool {
        var patch = TaskEditReconciliation.changedFields(fields, from: task)
        guard !patch.isEmpty else { return true }
        // Repeated taps while a save is in flight must not queue the same edit.
        if TaskEditReconciliation.isLatestQueuedPatch(patch, taskID: task.id, operations: pending) { return true }
        patch["expectedUpdatedAt"] = .string(task.updatedAt)
        return enqueue(.init(endpoint: "api/native/workspace", body: ["action": .string("update_task"), "id": .string(task.id), "task": .object(patch)], title: task.title, baseTask: task))
    }
    func deleteTask(_ task: FTTask) -> Bool {
        enqueue(.init(endpoint: "api/native/workspace",
                      body: ["action": .string("delete_task"), "id": .string(task.id), "expectedUpdatedAt": .string(task.updatedAt)],
                      title: task.title, baseTask: task))
    }
    func splitForDeadline(_ task: FTTask) {
        let action = "split_for_deadline"
        guard !pending.contains(where: { $0.body["action"] == .string(action) && $0.body["id"] == .string(task.id) }) else { return }
        mutate(action: action, title: task.title, fields: ["id": .string(task.id), "expectedUpdatedAt": .string(task.updatedAt)])
    }
    @discardableResult func complete(_ task: FTTask) -> Bool {
        guard canComplete(task) else { return false }
        let before = TaskCompletionPresentation.task(task, operations: pending, blocked: blockedOperation)
        let status = before.status == "done" ? "ready" : "done"
        if status == "ready" && before.remainingMinutes == 0 {
            selectedTask = before
            return false
        }
        guard updateTask(before, fields: ["status": .string(status)]) else { return false }
        // Acknowledge only after the outbox is safely written. Network speed
        // must not decide when a completion tap becomes visible.
        let feedback = TaskCompletionFeedback(before: before, status: status, blocks: workspace?.blocks.filter { $0.taskId == task.id } ?? [])
        completionFeedback[task.id] = feedback
        Task { [weak self] in
            try? await Task.sleep(for: TaskCompletionFeedback.acknowledgmentDuration)
            guard let self, self.completionFeedback[task.id]?.id == feedback.id else { return }
            self.completionFeedback.removeValue(forKey: task.id)
        }
        return true
    }
    @discardableResult func deleteProject(_ project: FTProject) -> Bool {
        mutate(action:"delete_project",title:"Delete \(project.name)",fields:[
            "id":.string(project.id),
            "expectedProject":.object([
                "name":.string(project.name), "shortName":project.shortName.map(JSONValue.string) ?? .null,
                "description":.string(project.description), "color":.string(project.color),
                "aliases":.array(project.aliases.map(JSONValue.string))
            ])
        ])
    }
    @discardableResult func postpone(_ task: FTTask, nextWeek: Bool) -> Bool {
        guard let workspace else { return false }
        var calendar = Calendar(identifier:.gregorian); calendar.timeZone = TimeZone(identifier:workspace.settings.timeZone) ?? .current
        var day = calendar.startOfDay(for:.now)
        if nextWeek {
            calendar.firstWeekday = 2
            let week = calendar.dateInterval(of:.weekOfYear,for:day)!.start
            day = calendar.date(byAdding:.day,value:7,to:week)!
            for _ in 0..<7 { if workspace.settings.workDays.contains(calendar.component(.weekday,from:day)-1) { break }; day = calendar.date(byAdding:.day,value:1,to:day)! }
        } else { for _ in 0..<7 { day = calendar.date(byAdding:.day,value:1,to:day)!; if workspace.settings.workDays.contains(calendar.component(.weekday,from:day)-1) { break } } }
        return updateTask(task, fields:["notBefore":.string(workspace.day(day))])
    }
    func discardSavedChange(id: String) {
        guard !syncing, let index = pending.firstIndex(where: { $0.id == id }),
              blockingMutationID == id || pending[index].taskIDNeedingReview != nil || pending[index].captureRejection != nil else { return }
        let removed = pending.remove(at: index)
        guard persist() else { pending.insert(removed, at: index); return }
        #if os(iOS)
        if removed.sendsCaptureReceipt == true { ControlCaptureNotifications.removeCaptureStatus(requestID: removed.id) }
        #endif
        if captureReceipt?.id == removed.id {
            captureText = captureReceipt?.source ?? captureText
            captureReceipt = nil
        }
        if blockingMutationID == id { blockingMutationID = nil; error = storageError }
        Task { await sync() }
    }
    var reviewableTaskConflict: TaskSyncConflict? {
        for operation in pending where operation.taskIDNeedingReview != nil || operation.id == blockingMutationID {
            guard TaskEditReconciliation.patch(operation) != nil,
                  case .string(let id) = operation.body["id"],
                  let task = workspace?.tasks.first(where: { $0.id == id }),
                  task.deletedAt == nil, task.status != "archived" else { continue }
            return TaskSyncConflict(operation: operation, latest: task)
        }
        return nil
    }
    func reviewSavedTask() { taskConflict = reviewableTaskConflict }
    @discardableResult func resolveSavedTask(_ conflict: TaskSyncConflict, fields: Set<String>) -> Bool {
        guard !syncing, let index = pending.firstIndex(where: { $0.id == conflict.id }),
              pending[index].taskIDNeedingReview != nil || blockingMutationID == conflict.id else { return false }
        var patch = conflict.patch.filter { fields.contains($0.key) }
        let removed = pending[index]
        if patch.isEmpty {
            // Only an explicit Keep current choice removes the saved intent.
            pending.remove(at: index)
        } else {
            patch["expectedUpdatedAt"] = .string(conflict.latest.updatedAt)
            pending[index] = PendingMutation(endpoint: removed.endpoint,
                body: ["action": .string("update_task"), "id": .string(conflict.latest.id), "task": .object(patch)],
                title: conflict.latest.title, baseTask: conflict.latest)
        }
        guard persist() else {
            if patch.isEmpty { pending.insert(removed, at: index) } else { pending[index] = removed }
            return false
        }
        taskConflict = nil
        if blockingMutationID == conflict.id { blockingMutationID = nil; error = storageError }
        NativeSyncLog.record("edit_review_resolved", count: pending.count)
        Task { await sync() }
        return true
    }
    func retry() {
        guard !syncing else { return }
        if pending.contains(where: { $0.taskIDNeedingReview != nil }) {
            let previous = pending
            for index in pending.indices { pending[index].needsTaskReview = nil }
            guard persist() else { pending = previous; return }
        }
        blockingMutationID = nil
        Task { await sync() }
    }
    private(set) var closingAccount = false

    func deleteAccount(for account: String, confirmation: String) async throws -> Bool {
        guard account == liveWorkspaceID, let login = session, confirmation == "DELETE",
              !closingAccount, !authorizing, !purchases.busy else { throw StorePurchaseError.accountChanged }
        closingAccount = true
        defer { closingAccount = false }
        struct Receipt: Decodable, Sendable { let ok: Bool; let calendarCleanupPending: Bool }
        let receipt: Receipt = try await authorized("api/native/delete-account", method: "POST", body: [
            "expectedOwner": .string(login.ownerId), "confirm": .string(confirmation)
        ])
        guard receipt.ok, account == identity, login.sessionId == session?.sessionId else {
            throw APIError.response(409, "Couldn’t confirm deletion for this account. Check your sign-in before trying again.")
        }
        // Remove local drafts only after server confirmation, only for this owner.
        let folder = SharedStorage.directory.appendingPathComponent("Inbox")
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: file),
                  let item = try? JSONDecoder().decode(SharedCapture.self, from: data),
                  item.identity == account else { continue }
            try? FileManager.default.removeItem(at: file)
        }
        for photo in (try? PhotoCaptureInbox.load(identity: account)) ?? [] {
            try? PhotoCaptureInbox.remove(photo.id)
        }
        Keychain.remove(server)
        session = nil
        connected = false
        clearLocalData()
        updateWidget()
        if receipt.calendarCleanupPending {
            error = "Account deleted. Some task blocks may need to be removed from your calendar."
        }
        return receipt.calendarCleanupPending
    }

    func disconnect() async {
        do {
            let _: [String: Bool] = try await client.send("api/native/session",method:"DELETE",token:try await access())
        } catch {
            // A 401 already means this credential is unusable. For other failures,
            // retain the session so disconnection cannot falsely report revocation.
            if (error as? APIError)?.status != 401 { self.error = "Connect to the server to disconnect this device securely. " + error.localizedDescription; return }
        }
        Keychain.remove(server); session = nil; connected = false; clearLocalData(); updateWidget()
    }
    private func clearLocalData() {
        purchases.reset()
        signInError = nil
        suggestions = nil; suggestionsError = nil; suggestionsConnected = false
        suggestionAcceptanceFeedback = [:]
        lastSuggestionRevision = nil
        try? FileManager.default.removeItem(at: suggestionCacheURL)
        workspace = nil; pending = []; error = nil; blockingMutationID = nil; completionFeedback = [:]
        acceptedWatchActions = []
        showMembership = false
        proOfferReason = nil
        selectedSection = "today"; selectedTask = nil; projectEditor = nil; taskConflict = nil; captureFocused = false; captureText = ""; captureReceipt = nil
        pendingTaskID = nil
        photoCaptures = []; photoReviewPresented = false; reviewingPhotoID = nil; photoSaveReceipt = nil; photoReviewError = nil
        workspaceRefreshRequested = false
        lastSyncAttempt = nil
        syncFailed = false
        lastSynced = nil
        try? FileManager.default.removeItem(at:cacheURL); try? FileManager.default.removeItem(at:queueURL)
        #if os(iOS)
        ControlCapturePreview.publish(nil)
        ControlCaptureReceipt.clear()
        #endif
        SharedStorage.unbind()
    }
    @discardableResult private func persist() -> Bool {
        guard session != nil else { return false }
        do {
            // Commit the outbox first. Never acknowledge offline capture on a failed write.
            try JSONEncoder().encode(CachedOutbox(identity:identity,operations:pending,acceptedWatchActions:acceptedWatchActions)).write(to:queueURL,options:.atomic)
        } catch { storageError = "Could not save on this device: " + error.localizedDescription; self.error = storageError; return false }
        do {
            if let workspace { try JSONEncoder().encode(CachedWorkspace(identity:identity,workspace:workspace)).write(to:cacheURL,options:.atomic) }
            storageError = nil
        } catch { storageError = "Your changes are saved, but the offline task cache could not update: " + error.localizedDescription; self.error = storageError }
        return true
    }
    var reviewingPhotoCapture: PhotoCaptureIntake? { photoCaptures.first { $0.id == reviewingPhotoID } }
    private func photoCaptureGroup(_ id: String) -> String {
        "capture_" + SHA256.hash(data: Data(((session?.ownerId ?? "") + ":" + id).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func importPhotoCaptures(queueApproved: Bool = false) {
        guard session != nil else { return }
        do {
            let editing = photoReviewPresented ? reviewingPhotoCapture : nil
            photoCaptures = try PhotoCaptureInbox.load(identity: identity).map { intake in
                if let editing, editing.id == intake.id { return editing }
                return intake
            }.compactMap { intake -> PhotoCaptureIntake? in
                if pending.contains(where: { $0.id == intake.id }) { return nil }
                if workspace?.tasks.contains(where: { $0.captureGroupId == photoCaptureGroup(intake.id) }) == true {
                    try? PhotoCaptureInbox.remove(intake.id)
                    return nil
                }
                guard intake.approvedInShareSheet == true else { return intake }
                guard queueApproved else { return nil }
                do {
                    let operation = try photoCaptureOperation(intake)
                    enqueue(operation, startSync: false)
                    return nil
                } catch {
                    var revised = intake
                    revised.approvedInShareSheet = nil
                    revised.warnings.append(error.localizedDescription)
                    try PhotoCaptureInbox.save(revised)
                    return revised
                }
            }
        } catch { self.error = "Could not read saved photos: " + error.localizedDescription }
    }
    func reviewNextPhoto() {
        // Start with prepared drafts, then retained images, then legacy text-only intakes.
        let next = photoCaptures.first { $0.drafts?.isEmpty == false }
            ?? photoCaptures.first { $0.imageNames?.isEmpty == false }
            ?? photoCaptures.first
        guard selectedTask == nil, !captureFocused, let first = next else { return }
        reviewingPhotoID = first.id; photoSaveReceipt = nil; photoReviewError = nil; photoReviewPresented = true
    }
    func updatePhotoCapture(_ change: (inout PhotoCaptureIntake) -> Void) {
        guard !generatingPhotoDrafts, photoSaveReceipt == nil,
              let index = photoCaptures.firstIndex(where: { $0.id == reviewingPhotoID }) else { return }
        change(&photoCaptures[index])
        do { try PhotoCaptureInbox.save(photoCaptures[index]); photoReviewError = nil }
        catch { photoReviewError = error.localizedDescription }
    }
    func generatePhotoDrafts(textOnly: Bool = false) async {
        guard !generatingPhotoDrafts, photoSaveReceipt == nil, let intake = reviewingPhotoCapture else { return }
        do {
            try PhotoCaptureInbox.save(intake)
            generatingPhotoDrafts = true
            defer { generatingPhotoDrafts = false }
            var revised = intake
            if intake.imageNames?.isEmpty == false && !textOnly {
                let result = try await PhotoImageUnderstanding.interpret(
                    images: PhotoCaptureInbox.imageURLs(intake), context: intake.source,
                    projects: workspace?.projects ?? [], localDate: workspace?.day(.now) ?? "",
                    selectedProjectID: intake.selectedProjectID)
                try revised.applyImageUnderstanding(result, projects: workspace?.projects ?? [])
            } else {
                try PhotoCaptureInbox.validateSource(intake.source)
                struct Response: Decodable, Sendable { var drafts: [PhotoTaskDraft] }
                let response: Response = try await authorized("api/native/capture", method: "POST", body: ["source": .string(intake.source)])
                try PhotoTaskDraft.validate(response.drafts, source: revised.source, projects: workspace?.projects ?? [])
                revised.draftOrigin = "ocr"
                revised.drafts = response.drafts
                revised.interpretation = nil; revised.interpretationWarnings = nil
            }
            revised.applySelectedProject(from: workspace?.projects ?? [])
            guard identity == intake.identity, let index = photoCaptures.firstIndex(where: { $0.id == intake.id }),
                  photoCaptures[index].source == intake.source else { return }
            photoCaptures[index] = revised
            try PhotoCaptureInbox.save(revised)
            photoReviewError = revised.drafts == nil ? "The image was interpreted, but no clear task was found. Add what you want to do, then try again." : nil
        } catch {
            // Keep the source and any earlier drafts. Never turn an OCR/model failure into a saved task.
            if identity == intake.identity { photoReviewError = error.localizedDescription }
        }
    }
    func useBasicPhotoDraft() {
        updatePhotoCapture {
            $0.drafts = [.basic()]
            $0.draftOrigin = "basic"
            $0.applySelectedProject(from: workspace?.projects ?? [])
        }
    }
    private func photoCaptureOperation(_ intake: PhotoCaptureIntake) throws -> PendingMutation {
        let drafts = intake.drafts ?? []
        try PhotoTaskDraft.validate(drafts, source: intake.source, projects: workspace?.projects ?? [])
        let group = photoCaptureGroup(intake.id)
        let captures = try drafts.enumerated().map { index, draft -> JSONValue in
            let id = "capture_" + SHA256.hash(data: Data((group + ":" + String(index)).utf8)).map { String(format: "%02x", $0) }.joined()
            return .object(["captureId": .string(id), "task": try draft.taskBody(source: intake.source)])
        }
        let operation = PendingMutation(id: intake.id, endpoint: "api/native/workspace", body: [
            "action": .string("capture_tasks"), "captureGroupId": .string(group), "captures": .array(captures)
        ], title: "Tasks from shared photos")
        try PhotoCaptureInbox.validateSubmission(operation.body, requestID: operation.id)
        return operation
    }
    @discardableResult func addPhotoDrafts() -> Bool {
        guard !generatingPhotoDrafts, photoSaveReceipt == nil, let intake = reviewingPhotoCapture else { return false }
        do {
            let operation = try photoCaptureOperation(intake)
            try PhotoCaptureInbox.save(intake)
            guard enqueue(operation) else { photoReviewError = storageError ?? error; return false }
            photoSaveReceipt = .init(id: intake.id, source: intake.source, phase: .queued(nil))
            photoCaptures.removeAll { $0.id == intake.id }
            photoReviewError = nil
            return true
        } catch { photoReviewError = error.localizedDescription; return false }
    }
    var hasRejectedPhotoDrafts: Bool {
        blockedOperation?.body["action"] == .string("capture_tasks")
    }
    func editRejectedPhotoDrafts() {
        guard !syncing, hasRejectedPhotoDrafts, let operation = blockedOperation,
              let index = pending.firstIndex(where: { $0.id == operation.id }) else { return }
        do {
            guard var intake = try PhotoCaptureInbox.load(identity: identity).first(where: { $0.id == operation.id }) else {
                throw PhotoCaptureError.message("Could not reopen the saved photo tasks.")
            }
            intake.approvedInShareSheet = nil
            try PhotoCaptureInbox.save(intake)
            pending.remove(at: index)
            guard persist() else { pending.insert(operation, at: index); return }
            blockingMutationID = nil
            photoSaveReceipt = nil
            photoReviewError = nil
            importPhotoCaptures()
            reviewingPhotoID = intake.id
            photoReviewPresented = true
            Task { await sync() }
        } catch {
            photoReviewError = error.localizedDescription
            self.error = error.localizedDescription
        }
    }
    func discardPhotoCapture() {
        guard !generatingPhotoDrafts, photoSaveReceipt == nil, let intake = reviewingPhotoCapture else { return }
        do {
            try PhotoCaptureInbox.remove(intake.id)
            photoCaptures.removeAll { $0.id == intake.id }; photoReviewPresented = false; reviewingPhotoID = nil
        } catch { photoReviewError = error.localizedDescription }
    }

    private func importSharedCaptures() {
        importPhotoCaptures(queueApproved: true)
        let folder = SharedStorage.directory.appendingPathComponent("Inbox")
        guard let files = try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) else { return }
        for file in files.sorted(by: {$0.lastPathComponent < $1.lastPathComponent}) {
            guard let data = try? Data(contentsOf:file), let capture = try? JSONDecoder().decode(SharedCapture.self,from:data), capture.identity == identity else { continue }
            let source = capture.source
            let id = file.deletingPathExtension().lastPathComponent
            if !pending.contains(where: {$0.id == id}) { pending.append(.init(id:id,endpoint:"api/native/inbox",body:["source":.string(source)],title:source)) }
            if persist() { try? FileManager.default.removeItem(at:file) }
        }
    }
    private func updateWidget() {
        let now = Date.now
        SharedStorage.saveWidgetPlan(upNextWorkspace.map {
            WidgetPlan(workspace: $0, now: now, updatedAt: lastSynced ?? Date.iso($0.plannedAt ?? "") ?? now)
        })
        #if os(iOS)
        // ControlCapturePreview.publish(controlCapturePreview())
        #endif
        WidgetCenter.shared.reloadAllTimelines()
        publishWatchWorkspace()
    }
    func forwardingSettings(_ action: String?, sender: String, code: String) async throws -> ForwardingState {
        guard let action else { return try await authorized("api/native/email-forwarding") }
        var fields: [String: JSONValue] = ["action": .string(action), "sender": .string(sender)]
        if action == "verify" { fields["code"] = .string(code) }
        return try await authorized("api/native/email-forwarding", method: "POST", body: fields)
    }

    func calendars() async throws -> NativeCalendarStatus { try await authorized("api/native/calendars") }
    func saveCalendars(_ fields: [String: JSONValue]) async throws -> NativeCalendarStatus {
        struct Response: Decodable, Sendable { var status: NativeCalendarStatus }
        let response: Response = try await authorized("api/native/calendars", method: "POST", body: fields)
        return response.status
    }

    // Settings patches are independent. Use the newest value of each key,
    // including changes made while the device is offline.
    private func pendingSetting(_ key: String) -> JSONValue? {
        for operation in pending.reversed() where operation.body["action"] == .string("update_settings") {
            if case .object(let settings)? = operation.body["settings"], let value = settings[key] { return value }
        }
        return nil
    }

    var defaultAssistant: AIAssistant {
        if case .string(let value)? = pendingSetting("aiAssistant"), let assistant = AIAssistant(rawValue: value) {
            return assistant
        }
        return AIAssistant(rawValue: workspace?.settings.aiAssistant ?? "") ?? .chatgpt
    }

    var askForAssistant: Bool {
        if case .bool(let value)? = pendingSetting("askForAssistant") { return value }
        return workspace?.settings.askForAssistant ?? false
    }

    func basecamp(_ task: FTTask? = nil, action: String, fields: [String: JSONValue] = [:]) async throws -> BasecampReply {
        let account = identity
        if action == "send" || action == "preview" || action == "resume" {
            guard let task, task.matchingVersion(in: workspace) != nil, !hasPendingEdits(for: task.id), !isTaskPaused(task.id) else {
                throw APIError.response(409, "This task changed. Reopen it to review the latest details.")
            }
        }
        var input = fields
        if let task {
            input["taskId"] = .string(task.id)
            input["expectedUpdatedAt"] = .string(task.updatedAt)
        }
        input["action"] = .string(action)
        let reply: BasecampReply = try await authorized("api/native/handoff", method: "POST", body: ["basecamp": .object(input)])
        guard identity == account else { throw CancellationError() }
        return reply
    }

    // A nil result means another device enabled the chooser since our last sync.
    func handoff(_ task: FTTask, assistant: AIAssistant?) async throws -> TaskHandoff? {
        let preferenceWaiting = {
            self.pendingSetting("aiAssistant") != nil || self.pendingSetting("askForAssistant") != nil
        }
        if preferenceWaiting() {
            await sync()
            for _ in 0..<100 {
                if !preferenceWaiting() || blockedMutation || !connected { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard !preferenceWaiting() else {
                throw APIError.response(503, "Your AI assistant choice is still waiting to sync. Try again after it is saved.")
            }
        }
        struct HandoffResponse: Decodable, Sendable {
            var prompt: String?
            var assistant: String?
            var assistantChoices: [[String: String]]?
        }
        var body: [String: JSONValue] = [
            "id": .string(task.id), "expectedUpdatedAt": .string(task.updatedAt),
            "supportsAssistantChooser": .bool(true),
            "supportedAssistants": .array(AIAssistant.allCases.map { .string($0.rawValue) })
        ]
        if let assistant { body["assistant"] = .string(assistant.rawValue) }
        let response: HandoffResponse
        do {
            response = try await authorized("api/native/handoff", method: "POST", body: body)
        } catch let failure as APIError where assistant != nil && failure.status == 409 {
            // Refresh the task and preference, but never resend to a different assistant.
            await sync(afterExternalChange: true)
            throw failure
        }
        if assistant == nil, response.assistantChoices != nil { return nil }
        guard let prompt = response.prompt, !prompt.isEmpty,
              let selected = AIAssistant(rawValue: response.assistant ?? AIAssistant.chatgpt.rawValue),
              assistant == nil || assistant == selected else {
            throw APIError.response(409, "Update Followthrough to use the selected AI assistant.")
        }
        return try TaskHandoff(prompt: prompt, assistant: selected)
    }
    func open(_ url: URL) {
        if url.host == "auth" { Task { await completeSignIn(url) }; return }
        if url.host == "membership", membershipDisplay.state != .hidden { showMembership = true; return }
        if url.host == "capture" {
            #if os(iOS)
            CaptureLaunch.shared.pending = true
            #else
            focusCapture()
            #endif
            return
        }
        let id = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name == "task"})?.value ?? (url.host == "task" ? url.lastPathComponent : nil)
        if url.host == "next-up" {
            openLockScreenNextUp(taskID: id)
            return
        }
        if let id { pendingTaskID = id; openPendingTask() }
    }
    private func openLockScreenNextUp(taskID: String?) {
        loadStoredWorkspace()
        guard selectedTask == nil, projectEditor == nil, !photoReviewPresented else { return }
        pendingTaskID = nil
        dismissCaptureFocus()
        if workspace?.membership?.widgetAccess.allowsDetails(at: .now) != false,
           let taskID, let task = presentationWorkspace?.tasks.first(where: { $0.id == taskID && $0.active }) {
            selectedTask = task
        } else {
            showToday()
        }
    }
    func openPendingTask() {
        guard let id = pendingTaskID else { return }
        if selectedTask?.id == id { pendingTaskID = nil; return }
        // Replacing a presented sheet can bypass its unsaved-changes dialog.
        // Retry from onDismiss, using the latest copy of the requested task.
        guard !captureOverSheet,
              let task = presentationWorkspace?.tasks.first(where: { $0.id == id && $0.deletedAt == nil }) else { return }
        selectedTask = task; pendingTaskID = nil
    }
    private static func random() throws -> String {
        var bytes = [UInt8](repeating:0,count:32)
        guard SecRandomCopyBytes(kSecRandomDefault,bytes.count,&bytes) == errSecSuccess else { throw APIError.response(0, "Could not prepare secure sign-in. Try again.") }
        return Data(bytes).base64EncodedString().urlSafe
    }
    static var deviceName: String {
        #if os(macOS)
        return "Followthrough on Mac"
        #else
        return "Followthrough on iPhone"
        #endif
    }
}
extension WorkspaceStore: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if os(macOS)
        return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
        #else
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where:\.isKeyWindow) ?? ASPresentationAnchor()
        #endif
    }
}
extension String { var urlSafe: String { replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"") } }
private struct CachedWorkspace: Codable { var identity: String; var workspace: Workspace }
