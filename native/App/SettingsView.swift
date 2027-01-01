// Created by Cory McCabe
import SwiftUI
import EventKit
#if os(iOS)
// import UserNotifications  // Notification capture is disabled.
import UIKit
#else
import AppKit
#endif

struct SettingsView: View {
    let store: WorkspaceStore
    let settings: FTSettings
    @State private var calendarAccess = DeviceCalendars()
    @State private var calendarStatus: NativeCalendarStatus?
    @State private var calendarError: String?
    @State private var confirmDisconnect = false
    @State private var deletionTarget: DeletionTarget?
    @State private var showForwarding = false

    var body: some View {
        Form {
            if store.sandboxMembership {
                Section {
                    Button { store.showMembership = true } label: {
                        HStack {
                            Label("Membership", systemImage: "person.crop.circle")
                            Spacer()
                            Text("Sandbox").font(.callout)
                            Image(systemName: "chevron.right").font(.caption)
                        }
                        .foregroundStyle(Color.primary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("membershipSettings")
                } header: { Text("Your plan").id("settingsTop") }
            } else if let membership = store.workspace?.membership {
                MembershipLink(store: store, membership: membership)
            }
            #if DEBUG && os(iOS) && !FT_STOREKIT_SANDBOX
            Section {
                Button { store.showProPreview = true } label: {
                    Label("Preview Pro plans", systemImage: "rectangle.stack")
                }
                .accessibilityIdentifier("membershipPreviewSettings")
            }
            #endif
            if let membership = store.workspace?.membership,
               membership.features?.emailForwarding == true || store.workspace?.integrations?.email?.connected == true {
                Section {
                    Button { showForwarding = true } label: {
                        HStack {
                            Label("Email forwarding", systemImage: "envelope")
                            Spacer()
                            if membership.status == "free" {
                                Text("Paused").font(.callout).foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("emailForwardingSettings")
                } header: { Text("Capture") }
            }
            WorkHoursSettings(store: store, settings: settings)
            AIAssistantSettings(store: store)
            BasecampSettingsSection(store: store)
            #if os(iOS)
            QuickCaptureSettings()
            // if store.workspace?.membership?.widgetAccess.allowsQuickEntry(at: .now) != false {
            //     ControlCaptureSettings()
            // }
            #endif
            if store.suggestions?.status.available == true {
                Section("Task suggestions") {
                    Text("Suggestions recognize your routines, remember workflows, and help with tasks that keep moving later. Review each before changing your plan.").font(.callout).foregroundStyle(.secondary)
                    Button("Reset suggestion preferences") { Task { await store.resetSuggestionFeedback() } }.disabled(store.suggestions?.status.feedbackCount == 0)
                }
            }
            if store.workspace?.membership?.status == "free" {
                Section("Pro features") {
                    Button { store.presentProOffer(.forwarding) } label: {
                        Label(store.workspace?.integrations?.email?.connected == true ? "Resume email forwarding" : "Email forwarding", systemImage: "envelope")
                    }
                    Button { store.presentProOffer(.suggestions) } label: {
                        Label("Resume task suggestions", systemImage: "lightbulb")
                    }
                }
            }
            #if os(macOS)
            MenuBarAppearanceSettings()
            #endif
            Section("Calendar connections") {
                if let status = calendarStatus {
                    if status.googleAccounts.isEmpty {
                        CalendarAccountRow(name: "Google Calendar", account: nil, connected: false)
                    } else {
                        ForEach(status.googleAccounts) { account in
                            CalendarAccountRow(name: "Google Calendar", account: account.email, connected: true)
                        }
                    }
                    CalendarAccountRow(name: "Apple Calendar", account: status.icloudAccount, connected: status.icloudConnected)
                    CalendarAccountRow(name: "Zoho Calendar", account: status.zohoAccount, connected: status.zohoConnected)
                    NavigationLink {
                        TaskCalendarPicker(store: store, status: status) { calendarStatus = $0 }
                    } label: {
                        LabeledContent("Task calendar", value: status.outputTitle)
                    }
                    .accessibilityIdentifier("taskCalendarPicker")
                    NavigationLink {
                        ConflictCalendarSettings(store: store, status: status) { calendarStatus = $0 }
                    } label: {
                        LabeledContent("Calendars that block your tasks", value: "\(status.selectedCount) selected")
                    }
                    .accessibilityIdentifier("conflictCalendarPicker")
                    if let error = status.lastError, !error.isEmpty {
                        Text(error).font(.callout).foregroundStyle(Color.followError)
                    }
                } else if calendarError == nil {
                    ProgressView("Loading calendars…")
                }
                if let calendarError {
                    Text(calendarError).font(.callout).foregroundStyle(.secondary)
                    Button("Try again") { Task { await loadCalendars() } }
                        .buttonStyle(.plain).foregroundStyle(Color.followLink)
                }
                if let base = try? store.client.baseURL {
                    Link(destination: base.appendingPathComponent("settings")) {
                        HStack {
                            Text("Add or manage accounts")
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.callout)
                        }
                    }
                    .foregroundStyle(Color.followLink)
                    .accessibilityIdentifier("manageCalendarConnections")
                }
            }
            Section {
                NavigationLink {
                    DeviceCalendarAccessView(access: calendarAccess)
                } label: {
                    LabeledContent("Device calendar access", value: calendarAccess.statusTitle)
                }
                .accessibilityIdentifier("deviceCalendarAccess")
            }
            if !SharedStorage.extensionsAvailable {
                Section("Local build") {
                    Text("Task storage is working in the app. Shared widget and shortcut storage needs a development-signed App Group on this Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Your workspace") {
                if store.isLocalWorkspace {
                    Text("Local test workspace").font(.headline)
                    Text("Connect your account to see your existing projects and tasks.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button(store.authorizing ? "Connecting…" : "Connect my Followthrough account") { store.connectLiveWorkspace() }
                        .buttonStyle(.plain).foregroundStyle(Color.followLink)
                        .disabled(store.authorizing || store.syncing || !store.pending.isEmpty)
                } else {
                    Button(store.authorizing ? "Connecting…" : "Switch account") { store.connect() }
                        .buttonStyle(.plain).foregroundStyle(Color.followLink)
                        .disabled(store.authorizing || store.syncing || !store.pending.isEmpty)
                }
                Button("Disconnect this device", role: .destructive) { confirmDisconnect = true }
                    .buttonStyle(.plain).foregroundStyle(.red)
                if let account = store.liveWorkspaceID {
                    Button("Delete Account", role: .destructive) { deletionTarget = DeletionTarget(id: account) }
                        .buttonStyle(.plain).foregroundStyle(.red)
                        .disabled(store.authorizing || store.purchases.busy || store.closingAccount)
                        .accessibilityIdentifier("deleteAccountSettings")
                }
            }
        }
        .sheet(item: $deletionTarget) { target in
            DeleteAccountScreen(store: store, account: target.id)
                .captureSheet(store)
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .tint(.followLink)
        .confirmationDialog("Disconnect this device?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button(store.pending.isEmpty ? "Disconnect" : "Disconnect and remove \(store.pending.count) unsynced changes", role: .destructive) {
                Task { await store.disconnect() }
            }
        }
        .sheet(isPresented: $showForwarding) {
            ForwardingSettings(store: store)
                .id(store.watchWorkspaceID)
                .captureSheet(store)
        }
        .task { await loadCalendars() }
        // Form aligns section IDs to their first row. Aligning the first
        // section to the bottom clamps at the top, revealing its header too.
        .modifier(SectionScrollToTop(store: store, section: "settings", anchor: "settingsTop", alignment: .bottom))
    }

    private func loadCalendars() async {
        calendarError = nil
        do { calendarStatus = try await store.calendars() }
        catch { calendarError = error.localizedDescription }
        calendarAccess.refresh()
    }
}

/* Previous notification capture settings.
#if os(iOS)
private struct ControlCaptureSettings: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var authorization = UNAuthorizationStatus.notDetermined
    @State private var requesting = false
    @State private var requestFailed = false

    var body: some View {
        Section {
            if authorization == .notDetermined || authorization == .provisional {
                Button("Allow Capture Notifications") {
                    Task { await requestPermission() }
                }
                .disabled(requesting)
                .accessibilityIdentifier("allowCaptureNotifications")
            } else {
                Button("Open Notification Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        openURL(url)
                    }
                }
            }
            if requestFailed {
                Text("Couldn’t request notification access. Try again.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Control Center Capture")
        } footer: {
            Text("Tap the Followthrough Capture Task control, then press and hold the New Task notification to capture.")
                .task(id: scenePhase) {
                    if scenePhase == .active {
                        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                    }
                }
        }
    }

    private func requestPermission() async {
        requesting = true
        defer { requesting = false }
        let center = UNUserNotificationCenter.current()
        do {
            _ = try await center.requestAuthorization(options: [.alert])
            requestFailed = false
        } catch {
            requestFailed = true
        }
        authorization = await center.notificationSettings().authorizationStatus
    }
}
#endif
*/

private struct AIAssistantSettings: View {
    let store: WorkspaceStore
    @State private var saveError: String?

    private func save(_ key: String, _ value: JSONValue) {
        let saved = store.mutate(action: "update_settings", title: "AI assistant",
                                 fields: ["settings": .object([key: value])])
        saveError = saved ? nil : "Could not save your AI assistant settings. Try again."
    }

    var body: some View {
        Section {
            Picker("AI assistant", selection: Binding(get: { store.defaultAssistant }, set: { value in
                guard value != store.defaultAssistant else { return }
                save("aiAssistant", .string(value.rawValue))
            })) {
                ForEach(AIAssistant.allCases, id: \.self) { value in
                    Text(verbatim: value.displayName).tag(value)
                }
            }
            .accessibilityIdentifier("aiAssistantPicker")
            Toggle("Ask every time", isOn: Binding(get: { store.askForAssistant }, set: { value in
                guard value != store.askForAssistant else { return }
                save("askForAssistant", .bool(value))
            }))
            .toggleStyle(.switch)
            .controlSize(.regular)
            .tint(Color.followSwitchOn)
            .accessibilityIdentifier("askForAssistant")
            if let saveError { Text(saveError).foregroundStyle(Color.followError) }
        } header: {
            Text("Do this for me")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if store.askForAssistant {
                    Text("Choose an assistant each time you use ‘Do this for me.’ Your default stays the same.")
                } else {
                    Text("Where tasks go when you choose ‘Do this for me.’ Your choice syncs across web, Mac, and iPhone.")
                    Text(store.defaultAssistant.settingsInstructions)
                }
            }
        }
    }
}

#if os(macOS)
private struct MenuBarAppearanceSettings: View {
    @AppStorage(MenuBarIconAppearance.monochromeDefaultsKey) private var monochrome = false
    @AppStorage(MacMenuBarCapture.visibleDefaultsKey) private var showInMenuBar = true
    @AppStorage(MacMenuBarCapture.upNextDefaultsKey) private var showUpNext = false
    @AppStorage(MacMenuBarCapture.characterLimitDefaultsKey) private var storedCharacterLimit = MenuBarUpNext.defaultCharacterLimit

    var body: some View {
        let limits = MenuBarUpNext.characterLimitRange
        let characterLimit = MenuBarUpNext.clampedCharacterLimit(storedCharacterLimit)
        Section("Menu bar") {
            Toggle("Show in the menu bar", isOn: $showInMenuBar)
                .toggleStyle(.switch)
                .controlSize(.regular)
                .tint(Color.followSwitchOn)
                .help("macOS must also allow Followthrough in System Settings → Menu Bar.")
                .accessibilityIdentifier("showInMenuBar")
            Toggle("Show up next task", isOn: $showUpNext)
                .toggleStyle(.switch)
                .controlSize(.regular)
                .tint(Color.followSwitchOn)
                .disabled(!showInMenuBar)
                .help("Show the current task or the next task in your work hours. Outside work hours, the countdown starts 90 minutes before the next task.")
                .accessibilityIdentifier("showUpNextTask")
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Task name length")
                    Spacer()
                    Text("\(characterLimit) characters")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { Double(characterLimit) },
                    set: { storedCharacterLimit = Int($0.rounded()) }
                ), in: Double(limits.lowerBound)...Double(limits.upperBound), step: 1) {
                    Text("Task name length")
                }
                .labelsHidden()
                .tint(Color.followSelection)
                .accessibilityValue("\(characterLimit) characters")
                .accessibilityIdentifier("menuBarCharacterLimit")
            }
            .disabled(!showInMenuBar || !showUpNext)
            .help("The limit includes the project label and spaces. The countdown always stays visible.")
            Toggle("Monochrome icon", isOn: $monochrome)
                .toggleStyle(.switch)
                .controlSize(.regular)
                .tint(Color.followSwitchOn)
                .accessibilityIdentifier("monochromeMenuBarIcon")
        }
    }
}

#endif

private struct WorkHoursSettings: View {
    let store: WorkspaceStore
    let settings: FTSettings
    @State private var draft: FTSettings
    @State private var accepted: FTSettings
    @State private var saveError: String?

    init(store: WorkspaceStore, settings: FTSettings) {
        self.store = store
        self.settings = settings
        let restored = Self.pendingSettings(settings, operations: store.pending)
        _draft = State(initialValue: restored)
        _accepted = State(initialValue: restored)
    }

    private var validationMessage: String? {
        if draft.workStart >= draft.workEnd { return "Choose an end time later than the start time." }
        if draft.workDays.isEmpty { return "Choose at least one work day." }
        return nil
    }

    var body: some View {
        Section {
            WorkHourPicker("Start", selection: timeBinding(\.workStart))
                .accessibilityIdentifier("workStartPicker")
            WorkHourPicker("End", selection: timeBinding(\.workEnd))
                .accessibilityIdentifier("workEndPicker")
            WorkDayPicker(selection: Binding(get: { draft.workDays }, set: { days in
                draft.workDays = days
                saveChanges()
            }))
            Picker("Longest work session", selection: Binding(get: { draft.maxBlockMinutes }, set: { minutes in
                draft.maxBlockMinutes = minutes
                saveChanges()
            })) {
                ForEach(Array(stride(from: 15, through: 480, by: 15)), id: \.self) { minutes in
                    Text(FTTask.duration(minutes)).tag(minutes)
                }
            }
            .accessibilityIdentifier("workSessionPicker")
            Picker("Break length", selection: Binding(get: { draft.breakMinutes }, set: { minutes in
                draft.breakMinutes = minutes
                saveChanges()
            })) {
                ForEach(Array(stride(from: 0, through: 120, by: 15)), id: \.self) { minutes in
                    Text(minutes == 0 ? "No break" : FTTask.duration(minutes)).tag(minutes)
                }
            }
            .accessibilityIdentifier("breakLengthPicker")
            if let message = validationMessage ?? saveError {
                Text(message).font(.callout).foregroundStyle(Color.followError)
            }
        } header: {
            Text("Work hours").id(store.workspace?.membership == nil && !store.sandboxMembership ? "settingsTop" : "workHours")
        }
        .onChange(of: settings) { _, current in
            let queued = store.pending.contains { $0.body["action"] == .string("update_settings") }
            if !queued && validationMessage == nil {
                draft = current
                accepted = current
            }
        }
    }

    private func timeBinding(_ key: WritableKeyPath<FTSettings, String>) -> Binding<String> {
        Binding(get: { draft[keyPath: key] }, set: { value in
            guard WorkHourPicker.times.contains(value) else { return }
            draft[keyPath: key] = value
            saveChanges()
        })
    }

    private static func pendingSettings(_ settings: FTSettings, operations: [PendingMutation]) -> FTSettings {
        var value = settings
        for operation in operations where operation.body["action"] == .string("update_settings") {
            guard case .object(let patch) = operation.body["settings"] else { continue }
            if case .string(let time) = patch["workStart"] { value.workStart = time }
            if case .string(let time) = patch["workEnd"] { value.workEnd = time }
            if case .array(let days) = patch["workDays"] {
                value.workDays = days.compactMap { if case .number(let day) = $0 { return Int(day) }; return nil }
            }
            if case .number(let minutes) = patch["maxBlockMinutes"] { value.maxBlockMinutes = Int(minutes) }
            if case .number(let minutes) = patch["breakMinutes"] { value.breakMinutes = Int(minutes) }
        }
        return value
    }

    private func saveChanges() {
        guard validationMessage == nil else { return }
        var patch: [String: JSONValue] = [:]
        if draft.workStart != accepted.workStart { patch["workStart"] = .string(draft.workStart) }
        if draft.workEnd != accepted.workEnd { patch["workEnd"] = .string(draft.workEnd) }
        if draft.workDays != accepted.workDays { patch["workDays"] = .array(draft.workDays.sorted().map { .number(Double($0)) }) }
        if draft.maxBlockMinutes != accepted.maxBlockMinutes { patch["maxBlockMinutes"] = .number(Double(draft.maxBlockMinutes)) }
        if draft.breakMinutes != accepted.breakMinutes { patch["breakMinutes"] = .number(Double(draft.breakMinutes)) }
        guard !patch.isEmpty else { return }
        if store.mutate(action: "update_settings", title: "Work hours", fields: ["settings": .object(patch)]) {
            accepted = draft
            saveError = nil
        } else { saveError = "Could not save these work hours. Please try again." }
    }
}

private struct WorkHourPicker: View {
    let title: LocalizedStringKey
    @Binding var selection: String
    static let times = stride(from: 0, to: 24 * 60, by: 30).map { minute in
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }

    init(_ title: LocalizedStringKey, selection: Binding<String>) {
        self.title = title
        _selection = selection
    }

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(Self.times, id: \.self) { time in
                Text(WorkTime.display(time)).tag(time)
            }
            // Preserve an existing off-grid value until the user chooses a
            // half-hour time; opening Settings must never rewrite work hours.
            if !Self.times.contains(selection) {
                Text(WorkTime.display(selection)).tag(selection).disabled(true)
            }
        }
        .pickerStyle(.menu)
    }
}

private struct WorkDayPicker: View {
    @Binding var selection: [Int]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Work days")
            HStack(spacing: 0) {
                ForEach(0..<7) { day in
                    Button {
                        if selection.contains(day) { selection.removeAll { $0 == day } }
                        else { selection = (selection + [day]).sorted() }
                    } label: {
                        Text(Calendar.current.shortStandaloneWeekdaySymbols[day])
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(width: 40, height: 40)
                            .foregroundStyle(selection.contains(day) ? Color.workDaySelectedText : Color.workDayOffText)
                            .background(selection.contains(day) ? Color.workDaySelectedFill : Color.workDayOffFill, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Calendar.current.weekdaySymbols[day])
                    .accessibilityValue(selection.contains(day) ? "Selected" : "Not selected")
                    .accessibilityAddTraits(selection.contains(day) ? .isSelected : [])
                    .accessibilityIdentifier("workDay_\(day)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }
}

private struct CalendarAccountRow: View {
    let name: String
    let account: String?
    let connected: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                Text(connected ? account ?? "Connected" : "Not connected")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

private struct ConflictCalendarSettings: View {
    let store: WorkspaceStore
    let onSave: (NativeCalendarStatus) -> Void
    @State private var status: NativeCalendarStatus
    @State private var saving = false
    @State private var savingCalendarID: String?
    @State private var error: String?
    @State private var requiresReload = false

    init(store: WorkspaceStore, status: NativeCalendarStatus, onSave: @escaping (NativeCalendarStatus) -> Void) {
        self.store = store
        self.onSave = onSave
        _status = State(initialValue: status)
    }

    var body: some View {
        Form {
            ForEach(status.googleAccounts) { account in
                Section {
                    ForEach(account.calendars) { calendar in
                        ConflictCalendarRow(calendar: calendar, selected: account.selected.contains(calendar.id), ignoreAllDay: account.ignoreAllDay.contains(calendar.id), required: status.outputOnPrimary && account.id == status.outputGoogleAccountId && calendar.id == status.outputCalendarId, enabled: !saving && !requiresReload, saving: savingCalendarID == "\(account.id):\(calendar.id)", onSelected: { selected in
                            update(provider: .google, id: calendar.id, accountID: account.id, selected: selected)
                        }, onIgnoreAllDay: { ignored in
                            update(provider: .google, id: calendar.id, accountID: account.id, ignored: ignored)
                        })
                    }
                } header: {
                    CalendarProviderHeading(title: String(localized: "Google Calendar"), account: account.email)
                }
            }
            ForEach(NativeCalendarProvider.allCases.filter { $0 != .google }) { provider in
                if !status.calendars(provider).isEmpty {
                    Section {
                        ForEach(status.calendars(provider)) { calendar in
                            ConflictCalendarRow(calendar: calendar, selected: status.selected(provider).contains(calendar.id), ignoreAllDay: status.ignored(provider).contains(calendar.id), required: provider == .google && status.outputOnPrimary && calendar.id == status.outputCalendarId, enabled: !saving && !requiresReload, saving: savingCalendarID == calendar.id, onSelected: { selected in
                                update(provider: provider, id: calendar.id, selected: selected)
                            }, onIgnoreAllDay: { ignored in
                                update(provider: provider, id: calendar.id, ignored: ignored)
                            })
                        }
                    } header: {
                        CalendarProviderHeading(title: provider.title, account: status.account(provider))
                    }
                }
            }
            if status.totalCalendars == 0 {
                Text("Connect a calendar account to choose which calendars block task time.").foregroundStyle(.secondary)
            }
            if let error {
                Section {
                    Text(error).foregroundStyle(Color.followError)
                    if requiresReload {
                        Button("Reload calendars") { Task { await reloadAfterConflict() } }
                            .buttonStyle(.plain).foregroundStyle(Color.followLink)
                    }
                }
            }
        }
        .formStyle(.grouped).tint(Color.followSelection)
        .navigationTitle("Conflict calendars")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func update(provider: NativeCalendarProvider, id: String, accountID: String? = nil, selected: Bool? = nil, ignored: Bool? = nil) {
        guard !saving && !requiresReload else { return }
        let previous = status
        if let selected {
            var values = status.selected(provider, accountID: accountID)
            if selected && !values.contains(id) { values.append(id) }
            else if !selected { values.removeAll { $0 == id } }
            status.setSelected(values, provider: provider, accountID: accountID)
            if !selected { status.setIgnored(status.ignored(provider, accountID: accountID).filter { $0 != id }, provider: provider, accountID: accountID) }
        }
        if let ignored {
            var values = status.ignored(provider, accountID: accountID)
            if ignored && !values.contains(id) { values.append(id) }
            else if !ignored { values.removeAll { $0 == id } }
            status.setIgnored(values, provider: provider, accountID: accountID)
        }
        saving = true
        savingCalendarID = accountID.map { "\($0):\(id)" } ?? id
        error = nil
        var fields = status.selectionFields
        fields["expectedSelection"] = .object(previous.selectionPayload)
        Task {
            do {
                status = try await store.saveCalendars(fields)
                onSave(status)
            } catch {
                status = previous
                if (error as? APIError)?.status == 409 {
                    requiresReload = true
                    await reloadAfterConflict()
                } else { self.error = error.localizedDescription }
            }
            saving = false
            savingCalendarID = nil
        }
    }

    private func reloadAfterConflict() async {
        saving = true
        do {
            status = try await store.calendars()
            onSave(status)
            requiresReload = false
            error = "Calendar selections changed on another device. Review the latest choices and try again."
        } catch {
            requiresReload = true
            self.error = "Could not load newer calendar choices. Reload before changing them."
        }
        saving = false
    }
}

private struct CalendarProviderHeading: View {
    let title: String
    let account: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
            if let account, !account.isEmpty {
                Text(account).font(.caption).foregroundStyle(Color.secondary)
                    .textSelection(.enabled)
            }
        }
        .textCase(nil)
        .padding(.vertical, 4)
    }
}

private struct ConflictCalendarRow: View {
    let calendar: NativeCalendarChoice
    let selected: Bool
    let ignoreAllDay: Bool
    let required: Bool
    let enabled: Bool
    let saving: Bool
    let onSelected: (Bool) -> Void
    let onIgnoreAllDay: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            if required {
                CalendarSelectionLabel(name: calendar.name, selected: true, ignoreAllDay: ignoreAllDay, required: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(calendar.name), always checked")
                    .accessibilityValue("Selected")
                    .accessibilityIdentifier("blockingCalendar_\(calendar.id)")
            } else {
                Button { onSelected(!selected) } label: {
                    CalendarSelectionLabel(name: calendar.name, selected: selected, ignoreAllDay: ignoreAllDay, required: false)
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                .accessibilityLabel(calendar.name)
                .accessibilityValue(selected ? "Selected" : "Not selected")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint("Choose whether this calendar blocks task time")
                .accessibilityIdentifier("blockingCalendar_\(calendar.id)")
            }
            if saving {
                ProgressView().controlSize(.small).frame(width: 44, height: 44)
                    .accessibilityLabel("Saving \(calendar.name)")
            } else if selected {
                CalendarEventScopeMenu(name: calendar.name, calendarID: calendar.id, ignoreAllDay: ignoreAllDay, onChange: onIgnoreAllDay)
                    .disabled(!enabled)
            } else {
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct CalendarSelectionLabel: View {
    let name: String
    let selected: Bool
    let ignoreAllDay: Bool
    let required: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 22, weight: .regular))
                .symbolRenderingMode(.palette)
                .foregroundStyle(selected ? Color.followCalendarCheckLabel : Color.followSupporting, Color.followCalendarCheckFill)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if required {
                    Text("Task calendar · Always checked").font(.caption).foregroundStyle(.secondary)
                } else if selected {
                    Text(ignoreAllDay ? "Timed events only" : "Timed & all-day events")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct CalendarEventScopeMenu: View {
    let name: String
    let calendarID: String
    let ignoreAllDay: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        Menu {
            Picker("Events to check", selection: Binding(get: { ignoreAllDay }, set: onChange)) {
                Text("Timed events only").tag(true)
                Text("Timed & all-day events").tag(false)
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold)).foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        #endif
        .accessibilityLabel("Options for \(name)")
        .accessibilityValue(ignoreAllDay ? "Timed events only" : "Timed & all-day events")
        .accessibilityIdentifier("calendarOptions_\(calendarID)")
    }
}

private struct TaskCalendarPicker: View {
    let store: WorkspaceStore
    let onSave: (NativeCalendarStatus) -> Void
    @State private var status: NativeCalendarStatus
    @State private var saving = false
    @State private var error: String?

    init(store: WorkspaceStore, status: NativeCalendarStatus, onSave: @escaping (NativeCalendarStatus) -> Void) {
        self.store = store
        self.onSave = onSave
        _status = State(initialValue: status)
    }

    var body: some View {
        Form {
            ForEach(status.googleAccounts) { account in
                Section {
                    ForEach(account.calendars.filter { $0.primary == true }) { calendar in
                        TaskCalendarChoiceRow(calendar: calendar, selected: status.isOutput(calendar.id, provider: .google, accountID: account.id), reason: nil) {
                            select(calendar, provider: .google, accountID: account.id)
                        }
                    }
                } header: {
                    CalendarProviderHeading(title: String(localized: "Google Calendar"), account: account.email)
                }
            }
            ForEach(NativeCalendarProvider.allCases.filter { $0 != .google }) { provider in
                if !status.calendars(provider).isEmpty {
                    Section {
                        ForEach(status.calendars(provider)) { calendar in
                            TaskCalendarChoiceRow(calendar: calendar, selected: status.isOutput(calendar.id, provider: provider), reason: status.outputUnavailableReason(calendar, provider: provider)) {
                                select(calendar, provider: provider)
                            }
                        }
                    } header: {
                        CalendarProviderHeading(title: provider.title, account: status.account(provider))
                    }
                }
            }
            if status.totalCalendars == 0 {
                Text("Connect a calendar account to choose where tasks appear.").foregroundStyle(.secondary)
            }
            if let error { Section { Text(error).foregroundStyle(Color.followError) } }
        }
        .formStyle(.grouped).tint(Color.followSelection)
        .navigationTitle("Task calendar")
        .disabled(saving)
    }

    private func select(_ calendar: NativeCalendarChoice, provider: NativeCalendarProvider, accountID: String? = nil) {
        guard !status.isOutput(calendar.id, provider: provider, accountID: accountID), (provider == .google || status.outputUnavailableReason(calendar, provider: provider) == nil) else { return }
        saving = true
        error = nil
        Task {
            do {
                status = try await store.saveCalendars(["action": .string("set_output"), "provider": .string(provider.rawValue), "calendarId": .string(calendar.id), "accountId": accountID.map(JSONValue.string) ?? .null])
                onSave(status)
            } catch { self.error = error.localizedDescription }
            saving = false
        }
    }
}

private struct TaskCalendarChoiceRow: View {
    let calendar: NativeCalendarChoice
    let selected: Bool
    let reason: String?
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(calendar.name).foregroundStyle(reason == nil ? .primary : .secondary)
                    if let reason { Text(reason).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.followCalendarCheck) }
            }
            .contentShape(Rectangle()).padding(.vertical, 4)
        }
        .buttonStyle(.plain).disabled(reason != nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("taskDestination_\(calendar.id)")
    }
}

@MainActor @Observable final class DeviceCalendars {
    var calendars: [EKCalendar] = []
    var message: String?
    var authorization = EKEventStore.authorizationStatus(for: .event)
    private let events = EKEventStore()

    var statusTitle: String {
        switch authorization {
        case .notDetermined: "Not requested"
        case .restricted, .denied: "Off"
        case .writeOnly: "Add events only"
        case .fullAccess: "Allowed"
        default: "Allowed"
        }
    }

    func refresh() {
        authorization = EKEventStore.authorizationStatus(for: .event)
        calendars = authorization == .fullAccess ? events.calendars(for: .event) : []
    }

    func request() async {
        do {
            let allowed = try await events.requestFullAccessToEvents()
            refresh()
            if !allowed { message = "Allow calendar access in system privacy settings." }
        } catch { message = error.localizedDescription }
    }
}

private struct DeviceCalendarAccessView: View {
    let access: DeviceCalendars
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                LabeledContent("Calendar access", value: access.statusTitle)
                if access.authorization == .notDetermined || access.authorization == .writeOnly {
                    Button("Allow calendar access") { Task { await access.request() } }
                        .buttonStyle(.plain).foregroundStyle(Color.followLink)
                } else if access.authorization == .denied || access.authorization == .restricted {
                    Button("Open privacy settings", systemImage: "arrow.up.right") { openPrivacySettings() }
                        .buttonStyle(.plain).foregroundStyle(Color.followLink)
                }
                if let message = access.message { Text(message).font(.callout).foregroundStyle(.secondary) }
            }
            if !access.calendars.isEmpty {
                Section("On this device") {
                    ForEach(access.calendars, id: \.calendarIdentifier) { calendar in
                        LabeledContent(calendar.title, value: calendar.source.title)
                    }
                }
            }
        }
        .formStyle(.grouped).navigationTitle("Device calendars")
        .task { access.refresh() }
    }

    private func openPrivacySettings() {
        #if os(iOS)
        if let url = URL(string: "app-settings:") { openURL(url) }
        #elseif os(macOS)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") { openURL(url) }
        #endif
    }
}

private enum NativeCalendarProvider: String, CaseIterable, Identifiable {
    case google, icloud, zoho
    var id: String { rawValue }
    var title: String {
        switch self {
        case .google: "Google Calendar"
        case .icloud: "Apple Calendar"
        case .zoho: "Zoho Calendar"
        }
    }
}

struct NativeCalendarChoice: Decodable, Identifiable, Sendable, Equatable {
    var id: String
    var name: String
    var primary: Bool?
    var writable: Bool?
    var readOnly: Bool?
}

struct NativeGoogleAccount: Decodable, Identifiable, Sendable, Equatable {
    var id: String
    var email: String
    var calendars: [NativeCalendarChoice]
    var selected: [String]
    var ignoreAllDay: [String]
}

struct NativeCalendarStatus: Decodable, Sendable, Equatable {
    var googleAccounts: [NativeGoogleAccount] = []
    var outputGoogleAccountId: String?
    var googleConnected = false
    var icloudConnected = false
    var zohoConnected = false
    var googleAccount: String?
    var icloudAccount: String?
    var zohoAccount: String?
    var googleCalendars: [NativeCalendarChoice] = []
    var icloudCalendars: [NativeCalendarChoice] = []
    var zohoCalendars: [NativeCalendarChoice] = []
    var selectedGoogle: [String] = []
    var selectedIcloud: [String] = []
    var selectedZoho: [String] = []
    var ignoreAllDayGoogle: [String] = []
    var ignoreAllDayIcloud: [String] = []
    var ignoreAllDayZoho: [String] = []
    var outputProvider: String?
    var outputCalendarId: String?
    var icloudOutputCalendarId: String?
    var outputOnPrimary = false
    var taskOutputProviders: [String] = []
    var lastError: String?

    private enum CodingKeys: String, CodingKey {
        case googleAccounts, outputGoogleAccountId
        case googleConnected, icloudConnected, zohoConnected, googleAccount, icloudAccount, zohoAccount
        case googleCalendars, icloudCalendars, zohoCalendars, selectedGoogle, selectedIcloud, selectedZoho
        case ignoreAllDayGoogle, ignoreAllDayIcloud, ignoreAllDayZoho, outputProvider, outputCalendarId
        case icloudOutputCalendarId, outputOnPrimary, taskOutputProviders, lastError
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.container(keyedBy: CodingKeys.self)
        googleAccounts = try value.decodeIfPresent([NativeGoogleAccount].self, forKey: .googleAccounts) ?? []
        outputGoogleAccountId = try value.decodeIfPresent(String.self, forKey: .outputGoogleAccountId)
        googleConnected = try value.decodeIfPresent(Bool.self, forKey: .googleConnected) ?? false
        icloudConnected = try value.decodeIfPresent(Bool.self, forKey: .icloudConnected) ?? false
        zohoConnected = try value.decodeIfPresent(Bool.self, forKey: .zohoConnected) ?? false
        googleAccount = try value.decodeIfPresent(String.self, forKey: .googleAccount)
        icloudAccount = try value.decodeIfPresent(String.self, forKey: .icloudAccount)
        zohoAccount = try value.decodeIfPresent(String.self, forKey: .zohoAccount)
        googleCalendars = try value.decodeIfPresent([NativeCalendarChoice].self, forKey: .googleCalendars) ?? []
        icloudCalendars = try value.decodeIfPresent([NativeCalendarChoice].self, forKey: .icloudCalendars) ?? []
        zohoCalendars = try value.decodeIfPresent([NativeCalendarChoice].self, forKey: .zohoCalendars) ?? []
        selectedGoogle = try value.decodeIfPresent([String].self, forKey: .selectedGoogle) ?? []
        selectedIcloud = try value.decodeIfPresent([String].self, forKey: .selectedIcloud) ?? []
        selectedZoho = try value.decodeIfPresent([String].self, forKey: .selectedZoho) ?? []
        ignoreAllDayGoogle = try value.decodeIfPresent([String].self, forKey: .ignoreAllDayGoogle) ?? []
        ignoreAllDayIcloud = try value.decodeIfPresent([String].self, forKey: .ignoreAllDayIcloud) ?? []
        ignoreAllDayZoho = try value.decodeIfPresent([String].self, forKey: .ignoreAllDayZoho) ?? []
        outputProvider = try value.decodeIfPresent(String.self, forKey: .outputProvider)
        outputCalendarId = try value.decodeIfPresent(String.self, forKey: .outputCalendarId)
        icloudOutputCalendarId = try value.decodeIfPresent(String.self, forKey: .icloudOutputCalendarId)
        outputOnPrimary = try value.decodeIfPresent(Bool.self, forKey: .outputOnPrimary) ?? false
        taskOutputProviders = try value.decodeIfPresent([String].self, forKey: .taskOutputProviders) ?? []
        lastError = try value.decodeIfPresent(String.self, forKey: .lastError)
        if googleAccounts.isEmpty, googleConnected, let email = googleAccount ?? googlePrimaryEmail {
            googleAccounts = [NativeGoogleAccount(id: email.lowercased(), email: email, calendars: googleCalendars, selected: selectedGoogle, ignoreAllDay: ignoreAllDayGoogle)]
            outputGoogleAccountId = email.lowercased()
        }
    }

    var googlePrimaryEmail: String? { googleCalendars.first { $0.primary == true && $0.id.contains("@") }?.id }
    var selectedCount: Int { googleAccounts.reduce(0) { $0 + $1.selected.count } + selectedIcloud.count + selectedZoho.count }
    var totalCalendars: Int { googleAccounts.reduce(0) { $0 + $1.calendars.count } + icloudCalendars.count + zohoCalendars.count }
    var outputTitle: String {
        if outputProvider == "icloud" {
            return icloudCalendars.first { $0.id == icloudOutputCalendarId }?.name ?? "Apple Calendar"
        }
        let account = googleAccounts.first { $0.id == outputGoogleAccountId }
        return account?.calendars.first { $0.id == outputCalendarId }?.name ?? "Not selected"
    }
    fileprivate func calendars(_ provider: NativeCalendarProvider) -> [NativeCalendarChoice] {
        switch provider { case .google: googleCalendars; case .icloud: icloudCalendars; case .zoho: zohoCalendars }
    }
    fileprivate func account(_ provider: NativeCalendarProvider) -> String? {
        switch provider { case .google: googleAccount ?? googlePrimaryEmail; case .icloud: icloudAccount; case .zoho: zohoAccount }
    }
    fileprivate func selected(_ provider: NativeCalendarProvider, accountID: String? = nil) -> [String] {
        if provider == .google, let accountID { return googleAccounts.first { $0.id == accountID }?.selected ?? [] }
        return switch provider { case .google: selectedGoogle; case .icloud: selectedIcloud; case .zoho: selectedZoho }
    }
    fileprivate func ignored(_ provider: NativeCalendarProvider, accountID: String? = nil) -> [String] {
        if provider == .google, let accountID { return googleAccounts.first { $0.id == accountID }?.ignoreAllDay ?? [] }
        return switch provider { case .google: ignoreAllDayGoogle; case .icloud: ignoreAllDayIcloud; case .zoho: ignoreAllDayZoho }
    }
    fileprivate mutating func setSelected(_ values: [String], provider: NativeCalendarProvider, accountID: String? = nil) {
        if provider == .google, let accountID, let index = googleAccounts.firstIndex(where: { $0.id == accountID }) {
            googleAccounts[index].selected = values
            selectedGoogle = googleAccounts[0].selected
            return
        }
        switch provider { case .google: selectedGoogle = values; case .icloud: selectedIcloud = values; case .zoho: selectedZoho = values }
    }
    fileprivate mutating func setIgnored(_ values: [String], provider: NativeCalendarProvider, accountID: String? = nil) {
        if provider == .google, let accountID, let index = googleAccounts.firstIndex(where: { $0.id == accountID }) {
            googleAccounts[index].ignoreAllDay = values
            ignoreAllDayGoogle = googleAccounts[0].ignoreAllDay
            return
        }
        switch provider { case .google: ignoreAllDayGoogle = values; case .icloud: ignoreAllDayIcloud = values; case .zoho: ignoreAllDayZoho = values }
    }
    fileprivate func isOutput(_ id: String, provider: NativeCalendarProvider, accountID: String? = nil) -> Bool {
        if provider == .icloud { return outputProvider == "icloud" && icloudOutputCalendarId == id }
        return provider == .google && (accountID == nil || accountID == outputGoogleAccountId) && (outputProvider ?? "google") == "google" && outputCalendarId == id
    }
    fileprivate func outputUnavailableReason(_ calendar: NativeCalendarChoice, provider: NativeCalendarProvider) -> String? {
        if calendar.readOnly == true || calendar.writable == false { return "Read-only calendar" }
        switch provider {
        case .google: return calendar.id == outputCalendarId ? nil : "Tasks use your primary Google calendar"
        case .icloud: return taskOutputProviders.contains("icloud") ? nil : "Conflict checks only"
        case .zoho: return "Conflict checks only"
        }
    }
    fileprivate var selectionFields: [String: JSONValue] {
        var fields = selectionPayload
        fields["action"] = .string("save_selection")
        return fields
    }
    fileprivate var selectionPayload: [String: JSONValue] {
        ["googleAccounts": .array(googleAccounts.map { account in .object(["id": .string(account.id), "selected": .array(account.selected.map(JSONValue.string)), "ignoreAllDay": .array(account.ignoreAllDay.map(JSONValue.string))]) }),
         "selectedGoogle": .array(selectedGoogle.map(JSONValue.string)),
         "selectedIcloud": .array(selectedIcloud.map(JSONValue.string)),
         "selectedZoho": .array(selectedZoho.map(JSONValue.string)),
         "ignoreAllDayGoogle": .array(ignoreAllDayGoogle.map(JSONValue.string)),
         "ignoreAllDayIcloud": .array(ignoreAllDayIcloud.map(JSONValue.string)),
         "ignoreAllDayZoho": .array(ignoreAllDayZoho.map(JSONValue.string))]
    }
}

// MARK: - Email forwarding

struct ForwardingState: Decodable, Sendable {
    let active: Bool
    let address: String
    let allowedSenders: [String]
    let verified: [String]
    let maxSenders: Int
}

private struct ForwardingSettings: View {
    let store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var state: ForwardingState?
    @State private var sender = ""
    @State private var code = ""
    @State private var verifying: String?
    @State private var removing: String?
    @State private var busy = false
    @State private var copied = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if let state {
                    if !state.active {
                        Section {
                            Label("Forwarding is paused", systemImage: "pause.circle")
                            Text("Your settings are saved. Emails sent while paused won’t become tasks, even after you upgrade.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !state.address.isEmpty {
                        Section {
                            ViewThatFits(in: .horizontal) {
                                Text(verbatim: state.address).fixedSize()
                                VStack(alignment: .leading, spacing: 2) {
                                    let parts = state.address.split(separator: "@", maxSplits: 1)
                                    Text(verbatim: String(parts[0]))
                                    if parts.count == 2 { Text(verbatim: "@" + parts[1]) }
                                }
                            }
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(state.address)
                            .accessibilityIdentifier("forwardingAddress")
                            Button {
                                #if os(iOS)
                                UIPasteboard.general.string = state.address
                                #else
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(state.address, forType: .string)
                                #endif
                                copied = true
                            } label: {
                                Label(copied ? "Address copied" : "Copy address", systemImage: copied ? "checkmark" : "doc.on.doc")
                            }
                        } header: { Text("Forwarding address") }
                        footer: {
                            if state.active {
                                Text(state.allowedSenders.isEmpty
                                     ? "Choose the email you’ll forward from. Each sender can belong to one account."
                                     : "Forward from an approved sender. That email address tells Followthrough which account gets the tasks.")
                            }
                        }
                    }
                    if !state.allowedSenders.isEmpty {
                        Section("Approved senders") {
                            ForEach(state.allowedSenders, id: \.self) { address in
                                HStack {
                                    Text(address)
                                    Spacer()
                                    Button("Remove", role: .destructive) { removing = address }
                                        .buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                    if state.active && state.allowedSenders.count < state.maxSenders {
                        addSender(state)
                    }
                } else if error == nil {
                    ProgressView("Checking email forwarding…")
                }
                if let error {
                    Section {
                        Text(error).foregroundStyle(Color.followError)
                        if state == nil { Button("Try again") { request() } }
                    }
                }
                if busy && state != nil { ProgressView() }
            }
            .formStyle(.grouped)
            .disabled(busy)
            .navigationTitle("Email forwarding")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog("Remove this sender?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), presenting: removing) { address in
                Button("Remove sender", role: .destructive) { request("remove", address) }
            } message: { address in Text("Email from \(address) will stop creating tasks.") }
        }
        .tint(.followLink)
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 510, minHeight: 460, idealHeight: 540)
        #endif
        .task { await update() }
    }

    @ViewBuilder private func addSender(_ state: ForwardingState) -> some View {
        if let verifying {
            Section {
                Text("Enter the six-digit code sent to \(verifying). It expires in 10 minutes.")
                TextField("Verification code", text: $code)
                    .textContentType(.oneTimeCode)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                Button("Verify sender") { request("verify", verifying) }
                    .buttonStyle(FollowthroughActionButtonStyle())
                    .disabled(code.count != 6)
                Button("Resend code") { request("send-code", verifying) }
                Button("Use a different email") { self.verifying = nil; code = ""; error = nil }
            } header: { Text("Verify email") }
        } else {
            if !state.verified.isEmpty {
                Section {
                    ForEach(state.verified, id: \.self) { address in
                        Button { request("enable", address) } label: {
                            Label("Use \(address)", systemImage: "envelope.badge")
                        }.accessibilityIdentifier("enableVerifiedSender")
                    }
                } header: { Text("Verified sign-in email") }
                footer: { Text("Only approved senders can add tasks.") }
            }
            Section {
                TextField("you@example.com", text: $sender)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .textContentType(.emailAddress)
                    #endif
                Button("Send verification code") { request("send-code", sender) }
                    .buttonStyle(FollowthroughActionButtonStyle())
                    .disabled(!sender.contains("@"))
            } header: { Text(state.verified.isEmpty ? "Add a sender" : "Use another address") }
            footer: { Text("Each sender can be linked to one Followthrough account.") }
        }
    }

    private func request(_ action: String? = nil, _ address: String = "") {
        Task { await update(action, address) }
    }

    @MainActor private func update(_ action: String? = nil, _ address: String = "") async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        let account = store.watchWorkspaceID
        do {
            let response = try await store.forwardingSettings(action, sender: address, code: code)
            guard !Task.isCancelled, account == store.watchWorkspaceID else { return }
            state = response
            code = ""
            verifying = action == "send-code" ? address : nil
            if action != nil && action != "send-code" {
                sender = ""
                await store.sync(afterExternalChange: true)
            }
        } catch { self.error = error.localizedDescription }
    }
}
