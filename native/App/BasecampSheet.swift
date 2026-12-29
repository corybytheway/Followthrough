//
//  BasecampSheet.swift
//  Followthrough
//
//  Created by Cory McCabe on 12/29/26.
//

import SwiftUI

struct BasecampReply: Decodable, Sendable {
    struct Choice: Decodable, Sendable, Identifiable {
        let id: String
        let name: String
    }

    struct CardLink: Decodable, Sendable {
        let phase: String
        let url: URL?
        let problem: String?
    }

    struct Preview: Decodable, Sendable {
        struct Step: Decodable, Sendable {
            let title: String
            let done: Bool
        }

        let account, project, column, title, notes, source, fingerprint: String
        let board, dueDate, markComplete: String?
        let existing, keepsNotes, keepsDate: Bool
        let keptSteps: Int
        let steps: [Step]
    }

    let configured: Bool?
    let canSetUp, iosTriage: Bool?
    let accounts, boards: [Choice]?
    let defaultAccount, defaultBoard: String?
    let authorizeUrl: URL?
    let link: CardLink?
    let preview: Preview?
}

@MainActor @Observable
private final class BasecampDraft {
    var status: BasecampReply?
    var account = ""
    var boards: [BasecampReply.Choice] = []
    var board = ""
    var existing = false
    var cardURL = ""
    var includeSource = false
    var preview: BasecampReply.Preview?
    var busy = false
    var error: String?
    var message: String?
    var connecting = false
    var connected: Bool { status?.accounts?.isEmpty == false }
    var canReview: Bool {
        if let link = status?.link {
            return link.url != nil && (link.phase == "linked" || link.phase == "sending")
        }
        return existing ? !cardURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : !board.isEmpty
    }

    func perform(_ action: String, store: WorkspaceStore, task: FTTask, openURL: OpenURLAction) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        message = nil
        do {
            let url = status?.link?.url?.absoluteString ?? (existing ? cardURL : "")
            var fields: [String: JSONValue] = [
                "accountId": .string(account), "boardId": .string(board),
                "cardUrl": .string(url), "includeSource": .bool(includeSource)
            ]
            if let preview { fields["fingerprint"] = .string(preview.fingerprint) }
            if action == "connect" {
                let reply = try await store.basecamp(task, action: action, fields: [:])
                guard let target = reply.authorizeUrl, target.scheme == "https", target.host == "launchpad.37signals.com" else {
                    throw APIError.response(0, "Couldn’t start Basecamp sign-in.")
                }
                connecting = true
                message = String(localized: "Return here after connecting Basecamp.")
                openURL(target)
                return
            }
            if action == "preview" {
                preview = try await store.basecamp(task, action: action, fields: fields).preview
                return
            }
            if action != "boards" {
                let reply = try await store.basecamp(task, action: action, fields: fields)
                status = reply
                preview = nil
                connecting = false
                if action == "send" { includeSource = false }
                if action == "check", reply.link?.problem == nil {
                    message = reply.link?.phase == "finished" ? String(localized: "Completion handled.") : String(localized: "This card is still open.")
                }
                if action == "unlink" || action == "disconnect" {
                    includeSource = false
                    existing = false
                    cardURL = ""
                }
                account = reply.accounts?.first { $0.id == reply.defaultAccount }?.id ?? reply.accounts?.first?.id ?? ""
            }
            guard connected, status?.link == nil else { return }
            boards = []
            board = ""
            let result = try await store.basecamp(task, action: "boards", fields: ["accountId": .string(account)])
            boards = result.boards ?? []
            board = boards.first { $0.id == status?.defaultBoard && account == status?.defaultAccount }?.id
                ?? (boards.count == 1 ? boards[0].id : "")
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
            preview = nil
            if action == "send", let refreshed = try? await store.basecamp(task, action: "status", fields: [:]) {
                status = refreshed
            }
        }
    }
}

struct BasecampSheet: View {
    let store: WorkspaceStore
    let task: FTTask
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = BasecampDraft()
    @State private var unlinking = false
    @State private var disconnecting = false

    var body: some View {
        NavigationStack {
            Form {
                if draft.preview == nil || draft.busy {
                    Section {
                        if draft.preview == nil { Text(task.title).font(.headline) }
                        if draft.busy { ProgressView("Working with Basecamp…") }
                        if let error = draft.error { Text(error).foregroundStyle(.red) }
                        if let message = draft.message { Text(message).foregroundStyle(.secondary) }
                        if draft.status?.configured == false {
                            if draft.status?.canSetUp == true {
                                Link("Set up Basecamp", destination: URL(string: APIClient.liveServer + "/settings/basecamp")!)
                                Text("Use the same Followthrough account in your browser. Return here and refresh the connection after approving access.")
                            } else {
                                Text("Basecamp hasn’t been set up on the Followthrough server yet.")
                            }
                        } else if draft.status != nil && !draft.connected {
                            Text("Connect your account to create a card or fill in one your team already started.")
                        }
                    }
                }
                if let preview = draft.preview {
                    BasecampPreview(preview: preview)
                } else if draft.connected {
                    if let link = draft.status?.link {
                        BasecampLinkedCard(link: link, check: { run("check") })
                    } else {
                        BasecampDestination(draft: draft, loadBoards: { run("boards") })
                    }
                }
                if draft.connected && draft.status?.configured == true && (draft.status?.link == nil || draft.canReview) {
                    Section {
                        if draft.preview == nil && !task.source.isEmpty {
                            Toggle("Include original input", isOn: $draft.includeSource)
                        }
                        Text("Moving the card to Done completes this task. Moving it back won’t reopen it.")
                            .font(.callout).foregroundStyle(.secondary)
                        if let preview = draft.preview {
                            Button("Back") { draft.preview = nil }
                            Button(preview.existing ? "Update and link card" : "Create and link card") { run("send") }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("basecampConfirm")
                        } else {
                            Button(draft.status?.link == nil ? "Review card" : "Review missing details") { run("preview") }
                                .buttonStyle(.borderedProminent)
                                .disabled(!draft.canReview)
                                .accessibilityIdentifier("basecampReview")
                        }
                    }
                }
                if draft.preview == nil {
                    Section {
                        if draft.status?.configured == true && (!draft.connected || draft.error != nil || draft.status?.link?.problem != nil) {
                            Button(draft.connected ? "Reconnect Basecamp" : "Connect Basecamp") { run("connect") }
                        }
                        if !draft.connected || draft.error != nil || draft.connecting {
                            Button("Refresh connection") { run("status") }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(draft.busy)
            .navigationTitle("Send to Basecamp")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(draft.busy)
                }
                if draft.connected && draft.preview == nil {
                    ToolbarItem(placement: .primaryAction) {
                        Menu("Manage Basecamp", systemImage: "ellipsis") {
                            if draft.status?.link != nil {
                                Button("Unlink card", role: .destructive) { unlinking = true }
                            }
                            Button("Disconnect Basecamp", role: .destructive) { disconnecting = true }
                        }
                        .disabled(draft.busy)
                    }
                }
            }
            .confirmationDialog("Stop syncing this task? The Basecamp card will stay intact.", isPresented: $unlinking, titleVisibility: .visible) {
                Button("Unlink card", role: .destructive) { run("unlink") }
            }
            .confirmationDialog("Remove all Basecamp links from Followthrough? Cards will stay in Basecamp.", isPresented: $disconnecting, titleVisibility: .visible) {
                Button("Disconnect Basecamp", role: .destructive) { run("disconnect") }
            }
        }
        .interactiveDismissDisabled(draft.busy)
        .task { await draft.perform("status", store: store, task: task, openURL: openURL) }
        .onChange(of: scenePhase) {
            if scenePhase == .active && draft.connecting { run("status") }
        }
        #if os(macOS)
        .frame(width: 490, height: 600)
        #endif
    }

    private func run(_ action: String) {
        Task { await draft.perform(action, store: store, task: task, openURL: openURL) }
    }
}

private struct BasecampDestination: View {
    @Bindable var draft: BasecampDraft
    let loadBoards: () -> Void

    var body: some View {
        Section {
            Picker("Destination", selection: $draft.existing) {
                Text("New card").tag(false)
                Text("Existing card").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if draft.existing {
                TextField("Basecamp card link", text: $draft.cardURL)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                Text("Fill empty fields and add missing subtasks. The card stays in its current column.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                if let accounts = draft.status?.accounts {
                    Picker("Account", selection: $draft.account) {
                        ForEach(accounts) { Text($0.name).tag($0.id) }
                    }
                    .onChange(of: draft.account) {
                        if !draft.busy { loadBoards() }
                    }
                }
                Picker("Project and Card Table", selection: $draft.board) {
                    Text("Choose a Card Table").tag("")
                    ForEach(draft.boards) { Text($0.name).tag($0.id) }
                }
                if draft.boards.isEmpty && !draft.busy && draft.error == nil {
                    Text(draft.status?.iosTriage == true ? "No iOS App Card Table found. Check the account and project access." : "No enabled Card Tables found for this account.").foregroundStyle(.secondary)
                } else if draft.status?.iosTriage == true {
                    Text("New cards go to Triage.").foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct BasecampLinkedCard: View {
    let link: BasecampReply.CardLink
    let check: () -> Void

    var body: some View {
        Section {
            switch link.phase {
            case "creating":
                Text("Basecamp didn’t confirm creation. Check for the card before clearing this link. If it exists, use its link to finish sending.")
            case "sending": Text("The send was interrupted. Review what’s still missing.")
            case "finished": Text("Completion checks have ended for this link.")
            default: Text("This task is linked to a Basecamp card.")
            }
            if let problem = link.problem { Text(problem).foregroundStyle(.secondary) }
            if let url = link.url, url.scheme == "https", url.host == "3.basecamp.com" {
                Link("Open in Basecamp", destination: url)
            }
            if link.phase == "linked" { Button("Check completion", action: check) }
        }
    }
}

private struct BasecampPreview: View {
    let preview: BasecampReply.Preview

    var body: some View {
        Section("Basecamp card") {
            Text([preview.account, preview.project, preview.board, preview.column].compactMap { $0 }.joined(separator: " / "))
                .font(.callout).foregroundStyle(.secondary)
            Text(preview.title).font(.headline)
            if let date = preview.dueDate {
                LabeledContent(preview.keepsDate ? "Keeping due date" : "Due", value: date)
            }
            if preview.keepsNotes { Text("Keeping the existing notes. No new notes or original input will be added.") }
            if !preview.notes.isEmpty { Text(preview.notes) }
            if !preview.source.isEmpty {
                Text("Original input").font(.headline)
                Text(preview.source)
            }
        }
        if preview.keptSteps > 0 || !preview.steps.isEmpty || preview.markComplete != nil {
            Section("Subtasks") {
                if preview.keptSteps > 0 { Text("Keeping \(preview.keptSteps) existing subtasks.") }
                if let title = preview.markComplete { Text("Finish checking off “\(title)”.") }
                ForEach(preview.steps, id: \.title) { step in
                    Label(step.title, systemImage: step.done ? "checkmark.square.fill" : "square")
                        .strikethrough(step.done)
                }
            }
        }
    }
}
