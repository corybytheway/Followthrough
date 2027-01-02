//
//  BasecampSheet.swift
//  Followthrough
//
//  Created by Cory McCabe on 12/29/26.
//

import SwiftUI

struct BasecampReply: Decodable, Sendable {
    struct Choice: Decodable, Sendable, Identifiable, Equatable {
        let id: String
        let name: String
        let projectId: String?
    }

    struct Destination: Decodable, Sendable {
        let name, column: String
    }

    struct CardLink: Decodable, Sendable {
        let phase: String
        let url: URL?
        let problem: String?

        var cardURL: URL? {
            guard let url, url.scheme == "https", url.host == "3.basecamp.com",
                  url.user == nil, url.password == nil, url.port == nil else { return nil }
            return url
        }
    }

    struct Preview: Decodable, Sendable {
        let column, title, notes, source, fingerprint: String
        let dueDate: String?
        let steps: [FTStep]
    }

    let configured, connected, canSetUp, iosTriage: Bool?
    let accounts, boards: [Choice]?
    let defaultAccount, defaultBoard: String?
    let destination: Destination?
    let authorizeUrl: URL?
    let link: CardLink?
    let preview: Preview?

    var hasAccount: Bool { connected ?? (accounts?.isEmpty == false) }
    var available: Bool { configured == true || canSetUp == true || hasAccount }
}

private let basecampPrimary = FollowthroughActionButtonStyle(fill: .followMint, foreground: .followNavy)

struct BasecampSettingsSection: View {
    let store: WorkspaceStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var info: BasecampReply?
    @State private var busy = false
    @State private var error: String?
    @State private var disconnecting = false

    var body: some View {
        Section("Basecamp") {
            if let info, info.hasAccount {
                if disconnecting {
                    Text("Disconnect Basecamp?").font(.headline)
                    Text("Followthrough will remove all task links. Your cards will stay in Basecamp.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 16) {
                        Button("Cancel", role: .cancel) { disconnecting = false }
                            .buttonStyle(.bordered)
                        Button("Disconnect", role: .destructive) { Task { await run("disconnect") } }
                            .buttonStyle(.bordered)
                            .tint(.red)
                    }
                } else {
                    if let destination = info.destination {
                        LabeledContent("New cards", value: "\(destination.name) · \(destination.column)")
                    } else {
                        Label("Connected", systemImage: "checkmark.circle")
                    }
                    BasecampSettingsLink(store: store, title: "Basecamp settings")
                    Button("Reconnect Basecamp") { Task { await run("connect") } }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.followBlue)
                        .accessibilityIdentifier("basecampReconnect")
                    Button("Disconnect Basecamp", role: .destructive) { disconnecting = true }
                        .buttonStyle(.plain)
                        .foregroundStyle(.red)
                }
            } else if info?.configured == true {
                Button("Connect Basecamp") { Task { await run("connect") } }
                    .buttonStyle(basecampPrimary)
            } else if info?.canSetUp == true || error != nil {
                BasecampSettingsLink(store: store, title: "Set up Basecamp")
            } else if info == nil {
                ProgressView().controlSize(.small)
            } else {
                Text("Your workspace owner can set up Basecamp.").foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .disabled(busy)
        .task { if info == nil { await run("connection") } }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { await run("connection") } }
        }
    }

    private func run(_ action: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            let reply = try await store.basecamp(action: action)
            if action == "connect" {
                guard let url = reply.authorizeUrl, url.scheme == "https", url.host == "launchpad.37signals.com" else {
                    throw APIError.response(0, "Couldn’t start Basecamp sign-in.")
                }
                openURL(url)
            } else {
                if !reply.hasAccount { disconnecting = false }
                info = reply
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct BasecampSettingsLink: View {
    let store: WorkspaceStore
    let title: LocalizedStringKey

    var body: some View {
        if let base = try? store.client.baseURL {
            Link(destination: base.appendingPathComponent("settings/basecamp")) {
                Label(title, systemImage: "arrow.up.right")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.followBlue)
            .accessibilityIdentifier("basecampSettings")
        }
    }
}

struct BasecampTaskAction: View {
    let store: WorkspaceStore
    let task: FTTask
    let canSend: Bool
    @State private var status: BasecampReply?
    @State private var selected: FTTask?
    @State private var error: String?
    @State private var clearing = false
    @State private var busy = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let link = status?.link {
                if let url = link.cardURL {
                    Button("Open in Basecamp", systemImage: "arrow.up.right.square") { openURL(url) }
                        .buttonStyle(FollowthroughActionButtonStyle(fill: .primary.opacity(0.12), foreground: .primary))
                        .accessibilityIdentifier("openInBasecamp")
                    if link.phase == "sending", task.active {
                        Text("The card was created, but some subtasks didn’t send.").foregroundStyle(.secondary)
                        Button("Retry subtasks") { Task { await update("resume") } }
                            .disabled(busy || !canSend)
                    }
                    if let problem = link.problem {
                        Text(problem).foregroundStyle(.secondary)
                        BasecampSettingsLink(store: store, title: "Basecamp settings")
                    }
                } else {
                    Text("Creation wasn’t confirmed. Check Basecamp before trying again.")
                    Button("Clear pending send") { clearing = true }.disabled(busy)
                }
            } else if task.active {
                if let status, status.hasAccount {
                    Button("Send to Basecamp", systemImage: "rectangle.3.group") { selected = task }
                        .buttonStyle(basecampPrimary)
                        .disabled(!canSend || busy)
                        .accessibilityIdentifier("sendToBasecamp")
                } else if let status, status.available {
                    BasecampSettingsLink(store: store, title: status.configured == true ? "Connect Basecamp" : "Set up Basecamp")
                } else if status == nil, error != nil {
                    Button("Retry Basecamp") { Task { await update("status") } }.disabled(busy)
                }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
        }
        .tint(.primary)
        .task(id: task.id) { await update("status") }
        .onChange(of: scenePhase) {
            if scenePhase == .active && selected == nil { Task { await update("status") } }
        }
        .confirmationDialog("Only clear this if no card was created. Sending again could create a duplicate.",
                            isPresented: $clearing, titleVisibility: .visible) {
            Button("Clear pending send", role: .destructive) { Task { await update("unlink") } }
        }
        .sheet(item: $selected) { saved in
            if let status {
                BasecampSheet(store: store, task: saved, status: status) { result in
                    self.status = result
                    selected = nil
                }
            }
        }
    }

    private func update(_ action: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            let reply = try await store.basecamp(task, action: action,
                                                 fields: action == "status" ? [:] : ["cardUrl": .string(status?.link?.cardURL?.absoluteString ?? "")])
            try Task.checkCancellation()
            status = reply
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled && (action != "status" || (status == nil && task.active && store.connected)) {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct BasecampSelection: Equatable {
    var account: String
    var board: BasecampReply.Choice?
    var includeSource = false

    var fields: [String: JSONValue] {
        ["accountId": .string(account), "boardId": .string(board?.id ?? ""),
         "projectId": .string(board?.projectId ?? ""), "includeSource": .bool(includeSource)]
    }
}

private struct BasecampSheet: View {
    let store: WorkspaceStore
    let task: FTTask
    let status: BasecampReply
    let onCreated: (BasecampReply) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: BasecampSelection
    @State private var boards: [BasecampReply.Choice] = []
    @State private var loadedAccount: String?
    @State private var reviewed: BasecampSelection?
    @State private var preview: BasecampReply.Preview?
    @State private var sending = false
    @State private var error: String?

    init(store: WorkspaceStore, task: FTTask, status: BasecampReply, onCreated: @escaping (BasecampReply) -> Void) {
        self.store = store
        self.task = task
        self.status = status
        self.onCreated = onCreated
        let accounts = status.accounts ?? []
        let account = accounts.first { $0.id == status.defaultAccount } ?? accounts.first
        _selection = State(initialValue: BasecampSelection(account: account?.id ?? ""))
    }

    var body: some View {
        VStack(spacing: 0) {
            BasecampHeader(isSending: sending, close: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    BasecampTaskSummary(title: task.title, dueDate: task.dueDate)
                    BasecampDestination(accounts: status.accounts ?? [], boards: boards,
                                        selection: $selection, column: preview?.column,
                                        loading: loadedAccount != selection.account, triage: status.iosTriage == true)
                    if let error {
                        Text(error).foregroundStyle(.red)
                        Button("Try again") {
                            loadedAccount = nil
                            Task { await load(selection) }
                        }
                            .buttonStyle(.plain).foregroundStyle(Color.followBlue)
                        BasecampSettingsLink(store: store, title: "Basecamp settings")
                    } else if let preview {
                        BasecampContents(preview: preview, hasSource: !task.source.isEmpty,
                                         includeSource: $selection.includeSource)
                    } else if selection.board != nil || loadedAccount == nil {
                        ProgressView().controlSize(.small).accessibilityLabel("Loading card")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .disabled(sending)
            }
            BasecampFooter(sending: sending, ready: preview != nil && reviewed == selection,
                           create: { Task { await create() } })
        }
        .background(Color.canvas)
        .tint(.primary)
        .interactiveDismissDisabled(sending)
        .task(id: selection) { await load(selection) }
        #if os(macOS)
        .frame(width: 560, height: 632)
        .font(.system(size: 14))
        #endif
    }

    // The displayed draft and fingerprint must refer to the same account, board and opt-in.
    private func load(_ choice: BasecampSelection) async {
        guard !sending else { return }
        error = nil
        reviewed = nil
        do {
            if loadedAccount != choice.account {
                preview = nil
                boards = []
                let reply = try await store.basecamp(task, action: "boards", fields: ["accountId": .string(choice.account)])
                try Task.checkCancellation()
                guard selection == choice else { return }
                boards = reply.boards ?? []
                loadedAccount = choice.account
                let preferred = boards.first { $0.id == status.defaultBoard && choice.account == status.defaultAccount }
                let previous = boards.first { $0.id == choice.board?.id }
                let initial = previous ?? preferred ?? (boards.count == 1 ? boards.first : nil)
                if initial != choice.board { selection.includeSource = false }
                selection.board = initial
                if boards.isEmpty {
                    error = String(localized: "No matching Card Table. Check your project access.")
                    loadedAccount = nil
                }
                if selection != choice || boards.isEmpty { return }
            }
            guard choice.board != nil else { preview = nil; return }
            let reply = try await store.basecamp(task, action: "preview", fields: choice.fields)
            try Task.checkCancellation()
            guard selection == choice else { return }
            guard let card = reply.preview else { throw APIError.response(0, "Couldn’t load this card.") }
            preview = card
            reviewed = choice
        } catch {
            if Task.isCancelled || selection != choice { return }
            self.error = error.localizedDescription
            preview = nil
        }
    }

    private func create() async {
        guard !sending, reviewed == selection, let preview else { return }
        sending = true
        defer { sending = false }
        var fields = selection.fields
        fields["fingerprint"] = .string(preview.fingerprint)
        do {
            let result = try await store.basecamp(task, action: "send", fields: fields)
            guard result.link != nil else { throw APIError.response(0, "Basecamp didn’t confirm this card.") }
            onCreated(result)
        } catch {
            // A timed-out response may have already reserved or created a card.
            if let latest = try? await store.basecamp(task, action: "status"), latest.link != nil {
                onCreated(latest)
                return
            }
            self.error = error.localizedDescription
            reviewed = nil
        }
    }
}

private struct BasecampHeader: View {
    let isSending: Bool
    let close: () -> Void

    var body: some View {
        HStack {
            Text("Send to Basecamp").font(.title3.weight(.semibold))
            Spacer()
            Button("Close", action: close)
                .buttonStyle(.bordered)
                .tint(.primary)
                .controlSize(.large)
                .keyboardShortcut(.cancelAction)
                .disabled(isSending)
                .accessibilityIdentifier("basecampClose")
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 4)
    }
}

private struct BasecampField<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BasecampTaskSummary: View {
    let title: String
    let dueDate: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                BasecampField(title: "Task") {
                    Text(title).font(.headline).fixedSize(horizontal: true, vertical: false)
                }
                if let dueDate {
                    BasecampDueDate(value: dueDate).fixedSize(horizontal: true, vertical: false)
                }
            }
            VStack(alignment: .leading, spacing: 14) {
                BasecampField(title: "Task") { Text(title).font(.headline) }
                if let dueDate { BasecampDueDate(value: dueDate) }
            }
        }
    }
}

private struct BasecampDueDate: View {
    let value: String

    var body: some View {
        BasecampField(title: "Due date") {
            if let date = WatchCalendarDay.date(value) {
                Text(date, format: .dateTime.month(.abbreviated).day().year())
            } else {
                Text(value)
            }
        }
    }
}

private struct BasecampDestination: View {
    let accounts, boards: [BasecampReply.Choice]
    @Binding var selection: BasecampSelection
    let column: String?
    let loading, triage: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            BasecampChoice(title: "Account", choices: accounts, value: selection.account) { id in
                selection = BasecampSelection(account: id)
            }
            if !loading, !boards.isEmpty {
                Divider()
                BasecampChoice(title: "Project and Card Table", choices: boards, value: selection.board?.id ?? "") { id in
                    selection.board = boards.first { $0.id == id }
                    selection.includeSource = false
                }
                if triage {
                    Text("New cards go to Triage.").font(.callout).foregroundStyle(.secondary)
                } else if let column {
                    Text("New cards go to \(column).").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

// Single destinations are labels. Multiple choices expand inline with an explicit checkmark.
private struct BasecampChoice: View {
    let title: LocalizedStringKey
    let choices: [BasecampReply.Choice]
    let value: String
    let select: (String) -> Void
    @State private var expanded = false

    var body: some View {
        let selected = choices.first { $0.id == value }
        if choices.count == 1, let selected {
            BasecampField(title: title) { Text(selected.name) }
        } else {
            Button {
                expanded.toggle()
            } label: {
                HStack {
                    BasecampField(title: title) {
                        Text(selected?.name ?? String(localized: "Choose a Card Table"))
                    }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                ForEach(choices) { item in
                    Button {
                        expanded = false
                        if value != item.id { select(item.id) }
                    } label: {
                        HStack {
                            Text(item.name)
                            Spacer()
                            if value == item.id { Image(systemName: "checkmark").foregroundStyle(.primary) }
                        }
                        .padding(10)
                        .background(value == item.id ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(value == item.id ? .isSelected : [])
                }
            }
        }
    }
}

private struct BasecampContents: View {
    let preview: BasecampReply.Preview
    let hasSource: Bool
    @Binding var includeSource: Bool

    var body: some View {
        if !preview.notes.isEmpty {
            BasecampField(title: "Notes") { Text(preview.notes).textSelection(.enabled) }
        }
        if !preview.steps.isEmpty {
            BasecampField(title: "Subtasks") {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(preview.steps) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: step.done ? "checkmark.square.fill" : "square")
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(step.done ? "Completed" : "Open")
                            Text(step.title)
                                .strikethrough(step.done)
                                .accessibilityIdentifier("basecampStep-" + step.id)
                        }
                    }
                    Text("Checkmarks sync both ways with Basecamp.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if hasSource {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Include original input", isOn: $includeSource)
                    .toggleStyle(.switch)
                    .tint(.followMint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("basecampIncludeSource")
                if includeSource, !preview.source.isEmpty {
                    Text(preview.source).textSelection(.enabled)
                }
            }
        }
    }
}

private struct BasecampFooter: View {
    let sending, ready: Bool
    let create: () -> Void

    var body: some View {
        Divider()
        VStack(alignment: .leading, spacing: 12) {
            Label("Moving the card to Done in Basecamp completes this Followthrough task. Moving it back won’t reopen it.",
                  systemImage: "arrow.triangle.2.circlepath")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: create) {
                Text(sending ? "Creating…" : "Create").frame(maxWidth: .infinity)
            }
            .buttonStyle(basecampPrimary)
            .accessibilityIdentifier("basecampConfirm")
            .disabled(!ready || sending)
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 24)
    }
}
