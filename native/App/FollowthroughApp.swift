// Created by Cory McCabe
import SwiftUI
import AppIntents
#if os(macOS)
import AppKit
import ServiceManagement
#endif

@main struct FollowthroughApp: App {
    @State private var store = WorkspaceStore.shared
    init() {
        WorkspaceStore.shared.purchases.listen(WorkspaceStore.shared)
        #if os(iOS)
        _ = PhoneWatchCaptureRelay.shared
        // OpenStandardCaptureIntent.openCapture = { WorkspaceStore.shared.focusCapture() }
        #endif
    }
    #if os(iOS)
    // @UIApplicationDelegateAdaptor(FollowthroughIOSAppDelegate.self) private var appDelegate
    #elseif os(macOS)
    @NSApplicationDelegateAdaptor(FollowthroughMacAppDelegate.self) private var appDelegate
    @State private var captureShortcut = MacCaptureShortcut()
    @State private var menuBarCapture = MacMenuBarCapture()
    #endif
    var body: some Scene {
        #if os(macOS)
        Window("Followthrough", id: "main") {
            WorkspaceWindowContent(store: store)
                .frame(minHeight: 480)
                .environment(captureShortcut)
                #if DEBUG
                .toolbar {
                    if store.isMembershipPreview {
                        ToolbarItem(placement: .primaryAction) {
                            MacMembershipPreviewBar(store: store, menuBar: menuBarCapture)
                        }
                    }
                }
                #endif
                .background { MacCaptureShortcutHost(store: store, shortcut: captureShortcut, menuBar: menuBarCapture) }
        }
        .defaultSize(width: 1280, height: 700)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    store.dismissCaptureFocus()
                    store.selectSection("settings")
                }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(store.presentationWorkspace == nil || store.selectedTask != nil)
                Button("Set Up Finder Sharing…") {
                    let sharingSettings = "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.share-services"
                    if let url = URL(string: sharingSettings), NSWorkspace.shared.open(url) {
                        return
                    }
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Capture a task") { store.focusCapture() }.keyboardShortcut("n")
                Button("Sync workspace") { Task { await store.sync() } }.keyboardShortcut("r")
            }
            CommandMenu("Navigate") {
                Button("Today") {
                    store.dismissCaptureFocus()
                    store.selectedSection = "today"
                }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Tasks") {
                    store.dismissCaptureFocus()
                    store.selectedSection = "tasks"
                }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Projects") {
                    store.dismissCaptureFocus()
                    store.selectedSection = "projects"
                }
                    .keyboardShortcut("3", modifiers: .command)
                Divider()
                Button("Scroll to Today") { store.showToday() }
                    .keyboardShortcut("t", modifiers: .command)
            }
        }
        #else
        WindowGroup(id: "main") {
            WorkspaceWindowContent(store: store)
        }
        #endif
    }
}

private struct WorkspaceWindowContent: View {
    @Bindable var store: WorkspaceStore
    @Environment(\.scenePhase) private var phase
    #if DEBUG && os(macOS)
    @State private var openedPreview = false
    #endif

    var body: some View {
        let watching = phase == .active ? store.liveWorkspaceID : nil
        RootView(store: store)
            .tint(.followLink)
            .modifier(MembershipPresentation(store: store))
            #if DEBUG && os(macOS)
            // The sample workspace can load before the main window becomes active.
            .onChange(of: store.isMembershipPreview && phase == .active && store.weeklyCapturesUsedUp,
                      initial: true) { _, ready in
                guard ready, !openedPreview else { return }
                openedPreview = true
                store.presentProOffer(.capture)
            }
            #endif
            .onOpenURL { store.open($0) }
            #if os(iOS)
            .onChange(of: phase == .active && store.connected && CaptureLaunch.shared.pending, initial: true) { _, ready in
                guard ready else { return }
                CaptureLaunch.shared.pending = false
                store.openTaskCapture()
            }
            #endif
            .task(id: watching) {
                if let watching { await store.observeWorkspaceChanges(in: watching) }
            }
            .task(id: phase) {
                guard phase == .active else { return }
                #if DEBUG && os(iOS)
                if ProcessInfo.processInfo.arguments.contains("--verify-photo-intelligence") {
                    await PhotoIntelligenceDiagnostic.run()
                    return
                }
                #endif
                store.start()
                await store.refreshWorkspaceIfDue()
                guard !Task.isCancelled else { return }
                store.synchronizeDeviceTimeZone()
                await store.syncPeriodically()
            }
    }
}

struct RootView: View {
    @Bindable var store: WorkspaceStore
    var body: some View {
        Group {
            if !store.connected && store.workspace == nil { ConnectionView(store: store) }
            else {
                #if os(macOS)
                NavigationSplitView {
                    SidebarView(store: store)
                        .blur(radius: store.captureFocused && store.selectedSection == "today" ? 8 : 0)
                        .disabled(store.captureFocused)
                        .accessibilityHidden(store.captureFocused)
                } detail: {
                    WorkspaceSection(store: store, section: store.selectedSection)
                    // Keep the workspace readable even when the sidebar is widened.
                    .frame(minWidth: 580)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        MacFloatingTaskAction(store: store)
                    }
                }
                #else
                IOSWorkspaceNavigation(store: store)
                #endif
            }
        }
        .modifier(CapturePresentation(store: store))
        .sheet(item: $store.selectedTask, onDismiss: store.openPendingTask) { task in
            TaskEditor(store: store, task: task)
                .captureSheet(store)
        }
        .sheet(item: $store.projectEditor, onDismiss: store.openPendingTask) { destination in
            ProjectEditor(store: store, project: destination.project)
                .captureSheet(store)
        }
        .sheet(isPresented: $store.photoReviewPresented, onDismiss: store.openPendingTask) {
            PhotoCaptureReviewView(store: store)
                .captureSheet(store)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if store.hasRejectedPhotoDrafts || !store.photoCaptures.isEmpty {
                HStack {
                    Label {
                        if store.hasRejectedPhotoDrafts {
                            Text("Photo tasks need review")
                        } else if store.photoCaptures.contains(where: { $0.drafts?.isEmpty == false }) {
                            Text("Task drafts ready to review")
                        } else {
                            Text("Shared photos ready to review")
                        }
                    } icon: { Image(systemName: "photo") }
                    .font(.callout)
                    Spacer()
                    Button("Review") {
                        if store.hasRejectedPhotoDrafts { store.editRejectedPhotoDrafts() }
                        else { store.reviewNextPhoto() }
                    }
                        .disabled(store.selectedTask != nil || store.captureFocused || (store.hasRejectedPhotoDrafts && store.syncing))
                        .accessibilityIdentifier("reviewSharedPhotos")
                }
                .padding().background(.thinMaterial)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name.NSSystemTimeZoneDidChange)) { _ in
            store.synchronizeDeviceTimeZone()
        }
    }
}
struct ConnectionView: View {
    @Bindable var store: WorkspaceStore

    var body: some View {
        Group {
            #if os(iOS)
            GeometryReader { geometry in
                let pane = IOSFoldGeometry.widestPane(in: geometry)
                connectionContent
                    .frame(width: pane.width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: pane.alignment)
            }
            #else
            connectionContent
            #endif
        }
        .background(Color.canvas)
    }

    private var connectionContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Image("FollowthroughMark").font(.system(size: 46)).foregroundStyle(Color.followMint)
                    .frame(width:64,height:64).background(Color.followNavy,in:RoundedRectangle(cornerRadius:18))
                    .accessibilityHidden(true)
                Text("Access Followthrough").font(.system(size:40,weight:.bold,design:.rounded))
                Text("Create an account or sign in to your workspace.").foregroundStyle(.secondary)
                #if os(macOS)
                MacCaptureShortcutLesson()
                #endif
                Button { store.connectLiveWorkspace() } label: {
                    HStack { if store.authorizing { ProgressView() }; Text("Connect your workspace"); Image(systemName:"arrow.up.right") }.frame(maxWidth:.infinity).padding(.vertical,8)
                }.buttonStyle(FollowthroughActionButtonStyle()).disabled(store.authorizing)
                Text("Sign in securely in your browser and approve this device.").font(.callout).foregroundStyle(.secondary)
                #if DEBUG && (os(macOS) || targetEnvironment(simulator))
                DisclosureGroup("Local development") {
                    TextField("Server", text:$store.server).textFieldStyle(.roundedBorder)
                    Text("The local server uses an isolated workspace. Your live tasks are not imported.").font(.caption).foregroundStyle(.secondary)
                    Button("Connect to development server") { store.connect() }.disabled(store.authorizing)
                }
                #endif
                if let error = store.error { Text(error).font(.callout).foregroundStyle(Color.followError).accessibilityIdentifier("connectionError") }
            }.padding(36).frame(maxWidth:500).frame(maxWidth:.infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#if os(macOS)
struct SidebarView: View {
    @Bindable var store: WorkspaceStore
    @FocusState private var sidebarFocused: Bool
    private let sections = [
        ("today", "Today", Image(.followthroughMark)),
        ("tasks", "Tasks", Image(systemName: "checklist")),
        ("projects", "Projects", Image(systemName: "folder"))
    ]

    private var selectedSection: String {
        let section = store.selectedSection
        return store.workspace?.project(section) == nil ? section : "projects"
    }

    var body: some View {
        // Draw the highlight here so keyboard focus preserves the navigation blue.
        List {
            ForEach(sections, id: \.0) { section in
                let selected = selectedSection == section.0
                Button {
                    sidebarFocused = true
                    store.selectSection(section.0)
                } label: {
                    Label { Text(section.1) } icon: {
                        section.2.foregroundStyle(Color.followSelection)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.followSelection.opacity(selected ? 0.14 : 0))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 1)
                )
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("sidebar_\(section.0)")
            }
        }
        .listStyle(.sidebar)
        .focused($sidebarFocused)
        .onKeyPress(keys: [.upArrow, .downArrow]) { key in
            guard let index = sections.firstIndex(where: { $0.0 == selectedSection }) else { return .ignored }
            let next = index + (key.key == .upArrow ? -1 : 1)
            guard sections.indices.contains(next) else { return .handled }
            store.selectSection(sections[next].0)
            return .handled
        }
        .safeAreaInset(edge: .bottom, alignment: .leading) {
            HStack {
                SidebarSettingsButton(selected: store.selectedSection == "settings") { store.selectSection("settings") }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .navigationSplitViewColumnWidth(min: 160, ideal: 170, max: 180)
    }
}

private struct MacFloatingTaskAction: View {
    let store: WorkspaceStore

    var body: some View {
        HStack {
            Spacer()
            Button { store.focusCapture() } label: {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color.followActionLabel)
                    .frame(width: 44, height: 44)
                    .background(Color.followActionFill, in: Circle())
                    .shadow(color: .black.opacity(0.30), radius: 16, x: 0, y: 4)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!store.connected)
            .help("New task (⌘N)")
            .accessibilityLabel("New task")
            .accessibilityIdentifier("floatingNewTask")
        }
        .padding(20)
        .opacity(store.captureFocused ? 0 : 1)
        .allowsHitTesting(!store.captureFocused)
        .accessibilityHidden(store.captureFocused)
    }
}
#endif
struct WorkspaceSection: View {
    @Bindable var store: WorkspaceStore
    let section: String
    var body: some View {
        VStack(spacing:0) {
            if let workspace = store.presentationWorkspace {
                #if os(macOS)
                // Keep each main page and its navigation container alive.
                // Switching pages must not recreate their scroll views or filters.
                ZStack {
                    MacWorkspacePage(store: store, active: section == "today") {
                        TodayView(store: store, workspace: workspace)
                    }
                    MacWorkspacePage(store: store, active: section == "tasks", showsSaveStatus: false) {
                        TasksView(store: store, workspace: workspace, projectId: nil)
                    }
                    MacWorkspacePage(store: store, active: section == "projects") {
                        ProjectsView(store: store, projects: workspace.projectsAlphabetically)
                    }
                    if section == "settings" {
                        MacWorkspacePage(store: store, active: true) {
                            SettingsView(store: store, settings: workspace.settings)
                        }
                    } else if !["today", "tasks", "projects"].contains(section) {
                        MacWorkspacePage(store: store, active: true, showsSaveStatus: false) {
                            TasksView(store: store, workspace: workspace, projectId: section)
                        }
                    }
                }
                #else
                switch section {
                case "today": TodayView(store:store,workspace:workspace)
                #if !os(macOS)
                case "projects": ProjectsView(store:store,projects:workspace.projectsAlphabetically)
                #endif
                case "settings": SettingsView(store:store,settings:workspace.settings)
                default: TasksView(store:store,workspace:workspace,projectId:section == "tasks" ? nil : section)
                }
                #endif
            } else { ProgressView("Opening your workspace…").frame(maxWidth:.infinity,maxHeight:.infinity) }
        }
    }
}
#if os(macOS)
private struct MacWorkspacePage<Content: View>: View {
    let store: WorkspaceStore
    let active: Bool
    var showsSaveStatus = true
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            content.toolbar {
                if active && showsSaveStatus { WorkspaceSaveToolbar(store: store) }
            }
        }
        .opacity(active ? 1 : 0)
        .allowsHitTesting(active)
        .accessibilityHidden(!active)
    }
}
#endif
struct WorkspaceSaveToolbar: ToolbarContent {
    let store: WorkspaceStore

    var body: some ToolbarContent {
        if #available(iOS 26, macOS 26, *) {
            ToolbarItem(placement: .primaryAction) { WorkspaceSaveStatus(store: store) }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) { WorkspaceSaveStatus(store: store) }
        }
    }
}

struct WorkspaceSaveStatus: View {
    let store: WorkspaceStore
    @State private var showingDetails = false

    private var saving: Bool { store.connected && store.syncing && store.hasChangesToSend }
    private var workspaceNeedsAttention: Bool {
        store.error != nil || store.blockedMutation || !store.connected || (!store.pending.isEmpty && !saving)
    }
    private var needsAttention: Bool { workspaceNeedsAttention || store.suggestionSyncError != nil }
    private var attentionLabel: LocalizedStringKey { workspaceNeedsAttention ? "Sync needs attention" : "Task suggestions need attention" }

    private var statusSize: CGFloat {
        #if os(iOS)
        44
        #else
        28
        #endif
    }

    var body: some View {
        ZStack {
            Color.clear.accessibilityHidden(true).allowsHitTesting(false)
            if saving {
                ProgressView().controlSize(.small).tint(Color.followSupporting)
                    .accessibilityLabel("Saving changes")
                    .accessibilityIdentifier("workspaceSavingProgress")
            } else if needsAttention {
                Button { showingDetails = true } label: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.body).foregroundStyle(Color.followWarning)
                        .frame(width: statusSize, height: statusSize).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(attentionLabel)
                .accessibilityHint("Show details and retry options")
                .accessibilityIdentifier("workspaceSaveStatus")
                .help(Text(attentionLabel))
            }
        }
        // A transparent, fixed toolbar slot prevents saving transitions from
        // moving the search field or page. A successful save has no control.
        .frame(width: statusSize, height: statusSize)
        .popover(isPresented: $showingDetails, arrowEdge: .top) {
            WorkspaceSaveDetails(store: store, showingDetails: $showingDetails)
                .presentationCompactAdaptation(.popover)
        }
    }
}

private struct WorkspaceSaveDetails: View {
    @Bindable var store: WorkspaceStore
    @Binding var showingDetails: Bool
    @State private var confirmingDiscard = false
    @State private var discardID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let error = store.error {
                Label(store.blockedMutation ? "Review saved changes" : "Could not sync", systemImage: "exclamationmark.icloud")
                    .font(.headline)
                Text(error).font(.callout).foregroundStyle(Color.secondary)
            } else if let request = store.rejectedCapture {
                Label("A request needs editing", systemImage: "exclamationmark.circle")
                    .font(.headline)
                Text(request.captureRejection ?? "").font(.callout).foregroundStyle(.secondary)
            } else if store.savedChangeNeedingReview != nil {
                Label("Review saved changes", systemImage: "exclamationmark.icloud")
                    .font(.headline)
                Text("An edit is saved on this device while the task’s newer changes are reviewed.")
                    .font(.callout).foregroundStyle(Color.secondary)
            } else if let error = store.suggestionSyncError {
                Label("Task suggestions need attention", systemImage: "lightbulb")
                    .font(.headline)
                Text(error).font(.callout).foregroundStyle(Color.secondary)
                if store.connected && store.pending.isEmpty {
                    Label("All task changes saved", systemImage: "checkmark.icloud")
                        .font(.callout).foregroundStyle(Color.secondary)
                }
            } else if !store.pending.isEmpty {
                Label(store.syncing ? "Saving changes…" : "Saved on this device", systemImage: "icloud.and.arrow.up")
                    .font(.headline)
            } else {
                Label("All changes saved", systemImage: "checkmark.icloud")
                    .font(.headline)
            }
            let waiting = store.pending.count { $0.captureRejection == nil }
            if waiting > 0 {
                Text(waiting == 1 ? "1 change is saved on this device and waiting to sync." : "\(waiting) changes are saved on this device and waiting to sync.")
                    .font(.callout).foregroundStyle(Color.secondary)
            }
            if !store.connected {
                Button("Reconnect") { store.connect() }
                    .disabled(store.authorizing)
            } else if store.error != nil || waiting > 0 || store.blockedMutation {
                Button("Retry") { store.retry() }
                    .disabled(store.syncing)
            } else if store.suggestionSyncError != nil {
                Button("Retry suggestions") { Task { await store.refreshSuggestions(check: true, force: true) } }
                    .disabled(store.syncing || store.updatingSuggestions)
            }
            if store.rejectedCapture != nil {
                Button("Review capture") {
                    showingDetails = false
                    store.focusCapture()
                }
                .accessibilityIdentifier("reviewRejectedCapture")
            }
            if store.reviewableTaskConflict != nil {
                Button("Review saved task") { store.reviewSavedTask() }
                    .accessibilityIdentifier("reviewSavedTask")
            }
            if let change = store.savedChangeNeedingReview, !store.hasRejectedPhotoDrafts {
                Button("Discard saved edit", role: .destructive) {
                    discardID = change.id
                    confirmingDiscard = true
                }
                .disabled(store.syncing)
            }
        }
        .buttonStyle(.plain)
        .tint(Color.followLink)
        .padding(20)
        .frame(idealWidth: 300, maxWidth: 320, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(item: $store.taskConflict) { conflict in
            TaskSyncConflictView(store: store, conflict: conflict)
                .captureSheet(store)
        }
        .confirmationDialog("Discard this saved edit?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard saved edit", role: .destructive) {
                if let discardID { store.discardSavedChange(id: discardID) }
            }
        } message: {
            Text("This removes the pending edit from this device and keeps the version already on the server.")
        }
    }
}
/// Recovery is optional and applies only the person's selected fields against
/// the version they reviewed. It never clears the rest of the offline outbox.
private struct TaskSyncConflictView: View {
    let store: WorkspaceStore
    let conflict: TaskSyncConflict
    @Environment(\.dismiss) private var dismiss
    @State private var selectedFields: Set<String>
    @State private var confirmKeepCurrent = false

    init(store: WorkspaceStore, conflict: TaskSyncConflict) {
        self.store = store
        self.conflict = conflict
        let current = TaskEditReconciliation.fields(conflict.latest)
        _selectedFields = State(initialValue: Set(conflict.patch.filter { $0.value != (current[$0.key] ?? .null) }.keys))
    }
    private var changedKeys: [String] {
        let current = TaskEditReconciliation.fields(conflict.latest)
        return conflict.patch.keys.filter { conflict.patch[$0] != (current[$0] ?? .null) }.sorted()
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(conflict.latest.title).font(.headline)
                    Text("This task changed while your edit was waiting. Choose which saved changes to apply. Your other saved changes are kept.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(changedKeys, id: \.self) { key in
                    Section {
                        Toggle("Use saved change", isOn: Binding(get: { selectedFields.contains(key) }, set: { enabled in
                            if enabled { selectedFields.insert(key) } else { selectedFields.remove(key) }
                        }))
                        .tint(.followSwitchOn)
                        .accessibilityIdentifier("resolveField_" + key)
                        LabeledContent("Current", value: display(TaskEditReconciliation.fields(conflict.latest)[key] ?? .null, key: key))
                        LabeledContent("Saved", value: display(conflict.patch[key] ?? .null, key: key))
                    } header: { Text(label(key)) }
                }
                Section {
                    Button("Keep current task", role: .destructive) { confirmKeepCurrent = true }
                        .accessibilityIdentifier("keepCurrentTask")
                } footer: {
                    Text("Keeping the current task removes only this saved edit. It keeps every other change waiting on this device.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Review saved task")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { EditorCancelButton { dismiss() } }
                if #available(iOS 26, macOS 26, *) {
                    ToolbarItem(placement: .confirmationAction) {
                        applyButton.buttonStyle(.glassProminent).buttonBorderShape(.circle)
                    }
                    .sharedBackgroundVisibility(.visible)
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        applyButton.buttonStyle(.borderedProminent).buttonBorderShape(.circle)
                    }
                }
            }
            .confirmationDialog("Keep the current task?", isPresented: $confirmKeepCurrent, titleVisibility: .visible) {
                Button("Keep current task", role: .destructive) {
                    if store.resolveSavedTask(conflict, fields: []) { dismiss() }
                }
            } message: { Text("Only this saved edit will be removed. Your other saved changes are kept.") }
        }
        .buttonStyle(.automatic)
        .tint(.followLink)
        #if os(macOS)
        .frame(width: 620, height: 620)
        #endif
    }
    private var applyButton: some View {
        Button {
            if store.resolveSavedTask(conflict, fields: selectedFields) { dismiss() }
        } label: {
            Image(systemName: "checkmark")
                .renderingMode(.original)
                .symbolRenderingMode(.palette)
                .fontWeight(.semibold)
                .foregroundStyle(Color.followActionLabel)
        }
        .tint(.followActionFill)
        .disabled(selectedFields.isEmpty || store.syncing)
        .keyboardShortcut(.defaultAction)
        .accessibilityLabel("Apply selected changes")
        .accessibilityIdentifier("applySavedTaskChanges")
    }
    private func label(_ key: String) -> String {
        ["title": "Task name", "projectId": "Project", "notes": "Notes", "estimateMinutes": "Estimated total",
         "loggedMinutes": "Time logged",
         "remainingMinutes": "Time remaining", "priority": "Priority", "status": "Status", "dueDate": "Deadline",
         "notBefore": "Start date", "splittable": "Multiple work sessions", "splitPreference": "Multiple work sessions", "blockers": "Blocked by", "steps": "Suggested steps"][key] ?? key
    }
    private func display(_ value: JSONValue, key: String) -> String {
        switch value {
        case .null: return key == "projectId" ? "No project" : "None"
        case .string(let string):
            if key == "projectId" { return store.workspace?.project(string)?.name ?? "Unavailable project" }
            if key == "splitPreference" {
                return ["automatic": "Use estimated time", "allow": "On", "single": "Off"][string] ?? string
            }
            return string.isEmpty ? "Empty" : string
        case .number(let number): return FTTask.duration(Int(number))
        case .bool(let enabled): return enabled ? "On" : "Off"
        case .array(let values):
            if key == "blockers" {
                return values.compactMap { value in
                    guard case .string(let id) = value else { return nil }
                    return store.workspace?.tasks.first(where: { $0.id == id })?.title
                }.joined(separator: ", ")
            }
            return values.compactMap { value in
                guard case .object(let step) = value, case .string(let title) = step["title"] else { return nil }
                return (step["done"] == .bool(true) ? "✓ " : "○ ") + title
            }.joined(separator: "\n")
        case .object: return "Saved values"
        }
    }
}

struct TodayView: View {
    @Bindable var store: WorkspaceStore
    let workspace: Workspace
    #if os(iOS)
    @State private var usesIOSColumns = false
    #endif
    private var navigationHeading: String {
        #if os(macOS)
        ""
        #else
        usesIOSColumns ? "" : TodayHeading.title(timeZone:workspace.settings.timeZone)
        #endif
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:28) {
                #if os(macOS)
                TodayHeading(timeZone:workspace.settings.timeZone)
                    .blur(radius: store.captureFocused ? 8 : 0)
                    .accessibilityHidden(store.captureFocused)
                #endif
                #if os(macOS)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment:.top,spacing:24) {
                        // Measure the two-column layout at a readable task width,
                        // rather than the capture placeholder's unwrapped width.
                        TodayTasks(store:store,workspace:workspace).frame(minWidth:420,idealWidth:420,maxWidth:.infinity)
                        DaySchedule(workspace:workspace,onSelect:{store.selectedTask = $0}).frame(width:300)
                            .blur(radius: store.captureFocused ? 8 : 0)
                            .disabled(store.captureFocused).accessibilityHidden(store.captureFocused)
                    }
                    VStack(alignment:.leading,spacing:24) {
                        TodayTasks(store:store,workspace:workspace)
                        DaySchedule(workspace:workspace,onSelect:{store.selectedTask = $0})
                            .blur(radius: store.captureFocused ? 8 : 0)
                            .disabled(store.captureFocused).accessibilityHidden(store.captureFocused)
                    }
                }
                #else
                IOSTodayContent(store: store, workspace: workspace)
                #endif
            }.padding(24).frame(maxWidth:1300).environment(\.timeZone,TimeZone(identifier:workspace.settings.timeZone) ?? .current)
                #if os(iOS)
                .background {
                    IOSCaptureScrollToTop(focused: store.captureFocused && store.selectedSection == "today",
                                          requestID: store.captureFocusRequestID)
                }
                #endif
                .id("todayTop")
        }
        .transformAnchorPreference(key: CaptureFocusBounds.self, value: .bounds) { value, anchor in
            value.viewport = anchor
        }
        .background(Color.canvas).navigationTitle(navigationHeading)
        #if os(iOS)
        .navigationBarTitleDisplayMode(usesIOSColumns ? .inline : .large)
        .onPreferenceChange(IOSTodayColumnsPreference.self) { usesIOSColumns = $0 }
        #endif
        .refreshable {
            await store.sync()
            await store.refreshSuggestions(check: true, force: true)
        }
        #if os(macOS)
        .modifier(SectionScrollToTop(store: store, section: "today", anchor: "todayTop", captureAnchor: "todayTop"))
        #else
        .modifier(SectionScrollToTop(store: store, section: "today", anchor: "todayTop"))
        #endif
    }
}
#if os(iOS)
private struct IOSTodayContent: View {
    @Bindable var store: WorkspaceStore
    let workspace: Workspace
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var columns = IOSTodayColumns()

    private var usesColumns: Bool { columns.hasRoom && !dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        // Preserve the editor and its focus as the available display changes.
        IOSTodayLayout(usesColumns: usesColumns, spacing: usesColumns ? columns.spacing : 24) {
            VStack(alignment: .leading, spacing: 24) {
                if usesColumns {
                    TodayHeading(timeZone: workspace.settings.timeZone)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("todayDateHeading")
                }
                TodayTasks(store: store, workspace: workspace)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(width: usesColumns ? columns.taskWidth : nil)
            DaySchedule(workspace: workspace, onSelect: { store.selectedTask = $0 })
                .frame(width: usesColumns ? columns.scheduleWidth : nil)
                .blur(radius: store.captureFocused ? 8 : 0)
                .disabled(store.captureFocused)
                .accessibilityHidden(store.captureFocused)
        }
        .frame(width: usesColumns ? nil : columns.stackedWidth)
        // Accept a smaller proposal while the columns still have their old widths.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: !usesColumns && columns.stacksOnTrailingSide ? .trailing : .leading)
        .onGeometryChange(for: IOSTodayColumns.self) { geometry in
            IOSTodayColumns.measure(geometry)
        } action: { columns = $0 }
        .preference(key: IOSTodayColumnsPreference.self, value: usesColumns)
    }
}

private struct IOSTodayColumnsPreference: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() }
}

/// Keep tasks first in the view tree, but place the schedule beside them on the leading side.
private struct IOSTodayLayout: Layout {
    let usesColumns: Bool
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let childProposal = ProposedViewSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil }, height: nil)
        let tasks = subviews[0].sizeThatFits(childProposal)
        let schedule = subviews[1].sizeThatFits(childProposal)
        return usesColumns
            ? CGSize(width: tasks.width + spacing + schedule.width, height: max(tasks.height, schedule.height))
            : CGSize(width: max(tasks.width, schedule.width), height: tasks.height + spacing + schedule.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let childProposal = ProposedViewSize(width: bounds.width, height: nil)
        let tasks = subviews[0].sizeThatFits(childProposal)
        let schedule = subviews[1].sizeThatFits(childProposal)
        // SwiftUI mirrors these logical coordinates for right-to-left layouts.
        let tasksX = usesColumns ? bounds.maxX - tasks.width : bounds.minX
        let scheduleX = bounds.minX
        subviews[0].place(at: CGPoint(x: tasksX, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: tasks.width, height: tasks.height))
        subviews[1].place(at: CGPoint(x: scheduleX, y: usesColumns ? bounds.minY : bounds.minY + tasks.height + spacing),
                          anchor: .topLeading, proposal: ProposedViewSize(width: schedule.width, height: schedule.height))
    }
}

private struct IOSTodayColumns: Equatable {
    var hasRoom = false
    var taskWidth: CGFloat?
    var scheduleWidth: CGFloat = 300
    var spacing: CGFloat = 24
    var stackedWidth: CGFloat?
    var stacksOnTrailingSide = false

    static func measure(_ geometry: GeometryProxy) -> Self {
        var result = Self()
        let width = geometry.size.width
        guard width.isFinite, width > 0 else { return result }
        result.hasRoom = width >= 744
        result.taskWidth = max(0, width - result.scheduleWidth - result.spacing)
        if let fold = IOSFoldGeometry.verticalDivision(in: geometry) {
            // ReservedRegion.frame already includes the margins for controls.
            let start = fold.minX
            let end = fold.maxX
            let extra = max(0, 24 - (end - start)) / 2
            let leadingWidth = max(0, start - extra)
            let trailingWidth = max(0, width - end - extra)
            let paneWidth = max(leadingWidth, trailingWidth)
            guard paneWidth > 0, paneWidth.isFinite else { return result }
            result.hasRoom = result.hasRoom && leadingWidth >= 240 && trailingWidth >= 240
            result.scheduleWidth = leadingWidth
            result.taskWidth = trailingWidth
            result.spacing = end - start + extra * 2
            // Large text stacks in one flat pane instead of across the hinge.
            result.stackedWidth = paneWidth
            result.stacksOnTrailingSide = trailingWidth > leadingWidth
        }
        return result
    }
}

enum IOSFoldGeometry {
    static func verticalDivision(in geometry: GeometryProxy) -> CGRect? {
        let width = geometry.size.width
        guard width.isFinite, width > 0 else { return nil }
        // Mirror region frames into the same logical coordinates used by
        // SwiftUI's leading/trailing alignment and custom Layout placement.
        if #available(iOS 27.1, *), let region = geometry.reservedRegions(
            kind: .division, layoutDirectionBehavior: .mirrors
        ).first(where: { region in
            let frame = region.frame
            return region.isActive && frame.minX.isFinite && frame.maxX.isFinite
                && frame.minY.isFinite && frame.maxY.isFinite
                && frame.height > frame.width && frame.maxX >= 0 && frame.minX <= width
                && frame.maxY > 0 && frame.minY < geometry.size.height
        }) {
            let start = max(0, region.frame.minX)
            let end = min(width, region.frame.maxX)
            return CGRect(x: start, y: region.frame.minY, width: end - start, height: region.frame.height)
        }
        return nil
    }

    static func widestPane(in geometry: GeometryProxy) -> (width: CGFloat, alignment: Alignment) {
        guard let fold = verticalDivision(in: geometry) else { return (geometry.size.width, .center) }
        let leadingWidth = fold.minX
        let trailingWidth = geometry.size.width - fold.maxX
        guard max(leadingWidth, trailingWidth) > 0 else { return (geometry.size.width, .center) }
        // verticalDivision explicitly mirrors frames, so these are logical
        // leading/trailing widths; do not mirror them a second time for RTL.
        return leadingWidth >= trailingWidth ? (leadingWidth, .leading) : (trailingWidth, .trailing)
    }
}
#endif
struct TodayHeading: View {
    let timeZone: String
    static func title(timeZone: String) -> String { let f = DateFormatter(); f.locale = Locale(identifier:"en_US"); f.timeZone = TimeZone(identifier:timeZone); f.dateFormat = "EEEE, MMM. d"; return f.string(from:.now) }
    var body: some View {
        Text(Self.title(timeZone:timeZone)).font(.system(size:32,weight:.bold))
    }
}
struct TodayTasks: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var store: WorkspaceStore
    let workspace: Workspace
    var body: some View {
        VStack(alignment:.leading,spacing:24) {
            InlineCaptureCard(store: store)
            if let membership = workspace.membership, let owner = store.watchWorkspaceID, let end = membership.trialEnd {
                MembershipNotice(store: store, membership: membership, owner: owner, end: end)
                    .id(owner + (membership.trialEndsAt ?? ""))
                    .blur(radius: store.captureFocused ? 8 : 0)
                    .disabled(store.captureFocused).accessibilityHidden(store.captureFocused)
            }
            TaskSuggestionsView(store: store)
                .task(id: store.selectedSection == "today" ? workspace.revision : nil) {
                    guard store.selectedSection == "today" else { return }
                    await store.refreshSuggestions(check: true)
                }
                .blur(radius: store.captureFocused ? 8 : 0)
                .disabled(store.captureFocused)
                .accessibilityHidden(store.captureFocused)
            TodayTaskList(store: store, workspace: workspace)
                .blur(radius: store.captureFocused ? 8 : 0)
                .disabled(store.captureFocused)
                .accessibilityHidden(store.captureFocused)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: workspace.todayTasks.map(\.id))
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: store.presentationSuggestions.map(\.id))
    }
}
struct TodayTaskList: View {
    @Bindable var store: WorkspaceStore
    let workspace: Workspace

    var body: some View {
        VStack(alignment:.leading,spacing:24) {
            HStack(alignment:.firstTextBaseline) {
                Text(workspace.todayTasks.isEmpty ? "That’s it for today!" : "Followthrough on these first").font(.system(size:18,weight:.semibold))
                Spacer(minLength:12)
                if !workspace.todayTasks.isEmpty { Text("\(workspace.todayTasks.count) tasks").font(.system(size:13)).foregroundStyle(.secondary).fixedSize() }
            }
            if workspace.todayTasks.isEmpty {
                Button("View all tasks →") { store.selectedSection = "tasks" }.buttonStyle(.plain).foregroundStyle(Color.followLink)
            } else {
                VStack(spacing:0) { ForEach(workspace.todayTasks) { task in
                    TaskRow(
                        task: task, project: workspace.project(task.projectId), timeZone: workspace.settings.timeZone,
                        completionStatus: store.completionStatus(for: task), completionEnabled: store.canComplete(task, in: workspace),
                        blocked: workspace.hasUnfinishedPrerequisites(for: task),
                        warning: workspace.warnings.first { $0.taskId == task.id && ["deadline", "capacity"].contains($0.reason) },
                        onSelect: { store.selectedTask = task }, onComplete: { store.complete(task) },
                        onSplit: { store.splitForDeadline(task) }
                    )
                    if task.id != workspace.todayTasks.last?.id { Divider().padding(.leading,70) }
                } }
                .background(Color.card,in:RoundedRectangle(cornerRadius:18))
                    .overlay { RoundedRectangle(cornerRadius:18).strokeBorder(.primary.opacity(0.06),lineWidth:1) }
            }
        }
    }
}
struct TaskRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let task: FTTask
    let project: FTProject?
    let timeZone: String
    var scopedProjectID: String? = nil
    var completionStatus: String? = nil
    var completionEnabled = true
    var blocked = false
    let warning: FTWarning?
    var searchQuery = ""
    let onSelect: () -> Void
    let onComplete: () -> Void
    let onSplit: () -> Void
    private var completed: Bool { (completionStatus ?? task.status) == "done" }
    private var unavailable: Bool { blocked && !completed }
    private var active: Bool { task.active && !completed }
    var body: some View {
        HStack(alignment:.top,spacing:12) {
            Button(action:onComplete) {
                Image(systemName: completed ? "checkmark.circle.fill" : unavailable ? "circle.fill" : "circle")
                    .font(.system(size:22))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(completed ? Color.followActionLabel : Color.followSupporting, Color.followActionFill)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .frame(width:24,height:24)
                    .frame(width:44,height:44,alignment:.top)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!completionEnabled)
            .accessibilityLabel(completed ? "Reopen \(task.title)" : "Complete \(task.title)")
            .accessibilityValue(completed ? "Completed" : unavailable ? "Blocked by unfinished tasks" : "Not completed")
            .accessibilityIdentifier("completeTask_" + task.id)
            .animation(reduceMotion ? nil : .easeInOut(duration:0.16), value:completed)
            VStack(alignment: .leading, spacing: 4) {
                Button(action:onSelect) {
                    VStack(alignment:.leading,spacing:9) {
                        SearchHighlightedText(text: task.displayTitle(project: project, scopedProjectID: scopedProjectID), query: searchQuery, muted: unavailable).font(.system(size:15,weight:.semibold)).foregroundStyle(unavailable ? Color.secondary : Color.primary).multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                        if let project {
                            HStack(spacing:6) {
                                Image(systemName:"circle.fill").font(.system(size:6)).foregroundStyle(unavailable ? Color.secondary : Color(hex:project.color))
                                SearchHighlightedText(text: project.name, query: searchQuery, muted: unavailable).foregroundStyle(unavailable ? Color.secondary : Color.primary).lineLimit(1)
                            }.font(.system(size:12))
                        }
                        TaskRowMetadata(task: task, timeZone: timeZone, active: active, unavailable: unavailable,
                                        deadlineRisk: warning?.reason == "deadline")
                        if let excerpt = TaskSearch.excerpt(for: task, query: searchQuery) {
                            TaskSearchExcerptView(excerpt: excerpt, muted: unavailable)
                                .accessibilityIdentifier("taskSearchExcerpt_\(task.id)")
                        }
                        if let warning, warning.reason == "capacity", active {
                            Label {
                                Text(warning.message).foregroundStyle(unavailable ? Color.secondary : Color.primary)
                            } icon: {
                                Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(unavailable ? Color.secondary : Color.followWarning)
                            }
                            .font(.system(size:12))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal:false,vertical:true)
                            .accessibilityElement(children:.combine)
                            .accessibilityLabel("Scheduling warning: \(warning.message)")
                            .accessibilityIdentifier("taskSchedulingWarning_\(task.id)")
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                // Keep the warning independently tappable without nesting it in the task button.
                .overlayPreferenceValue(DeadlineIndicatorBounds.self) { indicator in
                    if let indicator {
                        GeometryReader { proxy in
                            let bounds = proxy[indicator.bounds]
                            DeadlineIndicator(alert: indicator.alert)
                                .accessibilityIdentifier("taskSchedulingWarning_\(task.id)")
                                .position(x: bounds.midX, y: bounds.midY)
                        }
                    }
                }
                if let label = warning?.splitActionLabel, active {
                    Button(action: onSplit) {
                        Text(label)
                            #if os(iOS)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            #endif
                    }
                    .buttonStyle(.borderless)
                    .tint(.followLink)
                    .accessibilityIdentifier("splitForDeadline_\(task.id)")
                }
            }
            Image(systemName:"arrow.up.right").font(.system(size:12,weight:.medium)).foregroundStyle(.secondary).padding(.top,5)
        }.padding(.horizontal,14).padding(.vertical,14)
    }
}
private struct DeadlineIndicatorBounds: PreferenceKey {
    typealias Value = (bounds: Anchor<CGRect>, alert: TaskDeadline.Alert)?
    static let defaultValue: Value = nil

    static func reduce(value: inout Value, nextValue: () -> Value) {
        value = nextValue() ?? value
    }
}

private struct DeadlineIndicator: View {
    let alert: TaskDeadline.Alert
    @State private var showingDetails = false
    private var message: LocalizedStringKey {
        alert == .overdue ? "This task is overdue." : "This task may miss its deadline."
    }

    var body: some View {
        Button { showingDetails.toggle() } label: {
            // Match the web icon. A round stroke gives all three corners the same radius.
            Path { triangle in
                triangle.move(to: CGPoint(x: 8, y: 3.6))
                triangle.addLine(to: CGPoint(x: 13.2, y: 12.6))
                triangle.addLine(to: CGPoint(x: 2.8, y: 12.6))
                triangle.closeSubpath()
            }
            .stroke(.red, style: StrokeStyle(lineWidth: 4.5, lineJoin: .round))
            .fill(.red)
            .overlay {
                Path { mark in
                    mark.addRoundedRect(in: CGRect(x: 7.1, y: 5.1, width: 1.8, height: 4.4),
                                        cornerSize: CGSize(width: 0.9, height: 0.9))
                    mark.addEllipse(in: CGRect(x: 7, y: 10.5, width: 2, height: 2))
                }
                .fill(.white)
            }
            .frame(width: 16, height: 16)
            .frame(width: 30, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(message)
        .help(Text(message))
        .popover(isPresented: $showingDetails) {
            Text(message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .presentationCompactAdaptation(.popover)
        }
    }
}

private struct TaskRowMetadata: View {
    let task: FTTask
    let timeZone: String
    let active: Bool
    let unavailable: Bool
    let deadlineRisk: Bool

    private var hasStatus: Bool { unavailable || task.priority == .top || task.priority == .high }

    @ViewBuilder private func indicatorSpace(_ alert: TaskDeadline.Alert?) -> some View {
        if let alert {
            // Align the center of the symbol with the capital letters above the baseline.
            Color.clear.frame(width: 16, height: 9)
                .anchorPreference(key: DeadlineIndicatorBounds.self, value: .bounds) { ($0, alert) }
        }
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            let deadline = TaskDeadline(day: task.dueDate, relativeTo: context.date, timeZone: TimeZone(identifier: timeZone) ?? .current)
            let alert = deadline?.alert(active: active, atRisk: deadlineRisk)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(task.remainingLabel)
                    if let deadline {
                        TaskMetadataSeparator()
                        TaskDeadlineText(deadline: deadline)
                    }
                    if hasStatus {
                        TaskMetadataSeparator()
                        TaskRowStatus(priority: task.priority, unavailable: unavailable)
                    }
                    indicatorSpace(alert)
                }
                .fixedSize(horizontal: true, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(task.remainingLabel).fixedSize()
                        if let deadline {
                            TaskMetadataSeparator()
                            TaskDeadlineText(deadline: deadline)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !hasStatus { indicatorSpace(alert) }
                    }
                    if hasStatus {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            TaskRowStatus(priority: task.priority, unavailable: unavailable)
                            indicatorSpace(alert)
                        }
                    }
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }
}

private struct TaskMetadataSeparator: View {
    var body: some View {
        Text(verbatim: "•")
            .fixedSize()
            .accessibilityHidden(true)
    }
}

private struct TaskRowStatus: View {
    let priority: Priority
    let unavailable: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if unavailable { Text("Blocked") }
            if priority == .top || priority == .high {
                if unavailable { TaskMetadataSeparator() }
                Text("\(priority.title) priority")
                    .fontWeight(.bold)
                    .foregroundStyle(unavailable ? Color.secondary : priority == .top ? Color.red : Color.followHighPriority)
            }
        }
    }
}

private struct TaskDeadlineText: View {
    @Environment(\.locale) private var locale
    let deadline: TaskDeadline

    private var dateFormat: Date.FormatStyle {
        var format = Date.FormatStyle.dateTime.month(.abbreviated).day()
        if deadline.includesYear { format = format.year() }
        format.locale = locale
        format.timeZone = deadline.timeZone
        return format
    }

    var body: some View {
        if deadline.dayOffset == 0 { Text("Due today") }
        else if deadline.dayOffset == 1 { Text("Due tomorrow") }
        else { Text("Due \(deadline.date, format: dateFormat)") }
    }
}
private struct SearchHighlightedText: View {
    let text: String
    let query: String
    var muted = false

    var body: some View { Text(highlighted) }

    private var highlighted: AttributedString {
        let value = TaskSearch.normalizedQuery(query).isEmpty ? text : TaskSearch.normalizedText(text)
        var result = AttributedString(value)
        for match in TaskSearch.ranges(in: value, query: query) {
            if let range = Range(match, in: result) {
                result[range].backgroundColor = Color.followSelection.opacity(0.19)
                result[range].foregroundColor = muted ? Color.secondary : Color.primary
            }
        }
        return result
    }
}

private struct TaskSearchExcerptView: View {
    let excerpt: TaskSearch.Excerpt
    var muted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            fieldLabel.font(.caption).foregroundStyle(.secondary)
            SearchHighlightedText(text: excerpt.text, query: excerpt.matchingText, muted: muted)
                .font(.system(size: 13)).foregroundStyle(.secondary)
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var fieldLabel: Text {
        switch excerpt.field {
        case .originalInput: Text("Original input")
        case .notes: Text("Task notes")
        case .step: Text("Suggested step")
        }
    }
}

struct DaySchedule: View {
    let workspace: Workspace
    let onSelect: (FTTask) -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:20) {
            Text("Your day").font(.system(size:18,weight:.semibold))
            Text("\(WorkTime.display(workspace.settings.workStart))–\(WorkTime.display(workspace.settings.workEnd))").font(.system(size:12)).foregroundStyle(.secondary)
            let rows = scheduleRows()
            if rows.isEmpty { Label("Room to breathe",systemImage:"sun.max").foregroundStyle(.secondary).padding(.vertical,20) }
            ForEach(rows) { row in
                Button { if let task = row.task { onSelect(task) } } label: {
                    HStack(alignment:.top,spacing:12) {
                        VStack(alignment:.leading,spacing:5) { Text(row.start,style:.time); Text(row.end,style:.time).foregroundStyle(.secondary) }.font(.system(size:12)).monospacedDigit().frame(width:62,alignment:.leading)
                        RoundedRectangle(cornerRadius:2).fill(barColor(for: row)).frame(width:3)
                        VStack(alignment:.leading,spacing:7) { Text(row.title).font(.system(size:14,weight:.medium)); Text(row.task == nil ? "Busy time" : "Work session").font(.system(size:12)).foregroundStyle(.secondary) }.frame(maxWidth:.infinity,alignment:.leading)
                    }.fixedSize(horizontal:false,vertical:true).foregroundStyle(.primary).multilineTextAlignment(.leading)
                }.buttonStyle(.plain)
                if row.id != rows.last?.id { Divider() }
            }
        }.padding(22).frame(maxWidth:.infinity,alignment:.leading).background(Color.card,in:RoundedRectangle(cornerRadius:18))
            .overlay { RoundedRectangle(cornerRadius:18).strokeBorder(.primary.opacity(0.06),lineWidth:1) }
    }
    private func barColor(for row: ScheduleRow) -> Color {
        guard let task = row.task else { return Color.secondary.opacity(0.4) }
        return workspace.project(task.projectId).map { Color(hex: $0.color) } ?? .followSupporting
    }
    private func scheduleRows() -> [ScheduleRow] {
        let today = workspace.day(.now)
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(identifier:workspace.settings.timeZone) ?? .current
        let dayStart = calendar.startOfDay(for:.now)
        let dayEnd = calendar.date(byAdding:.day,value:1,to:dayStart)!
        let blocks = workspace.blocks.compactMap { block -> ScheduleRow? in
            guard workspace.day(block.startDate) == today, let task = workspace.tasks.first(where:{$0.id == block.taskId}) else { return nil }
            return ScheduleRow(id:block.id,start:block.startDate,end:block.endDate,title:workspace.label(task),task:task)
        }
        let busy = workspace.busy.compactMap { busy -> ScheduleRow? in
            guard let start = Date.iso(busy.start), let end = Date.iso(busy.end), start < dayEnd, end > dayStart else { return nil }
            return ScheduleRow(id:busy.id,start:max(start,dayStart),end:min(end,dayEnd),title:busy.title,task:nil)
        }
        return (blocks+busy).sorted {$0.start < $1.start}
    }
}
private struct ScheduleRow: Identifiable { var id: String; var start: Date; var end: Date; var title: String; var task: FTTask? }
/// Keep the native glass control, with a filled mint selection circle inside it.
private struct TaskFilterIcon: View {
    let active: Bool
    private var circleSize: CGFloat {
        #if os(iOS)
        32
        #else
        24
        #endif
    }
    private var symbolSize: CGFloat {
        #if os(iOS)
        18
        #else
        14
        #endif
    }

    var body: some View {
        Image(systemName: "line.3.horizontal.decrease")
            .font(.system(size: symbolSize, weight: .medium))
            .foregroundStyle(active ? Color.followSelection : Color.primary)
            .frame(width: circleSize, height: circleSize)
            .background(active ? Color.followSelectionSurface : .clear, in: Circle())
    }
}

struct TasksView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var store: WorkspaceStore
    let workspace: Workspace
    let projectId: String?
    private var toolbarActive: Bool {
        #if os(macOS)
        store.selectedSection == (projectId ?? "tasks")
        #else
        true
        #endif
    }
    @State private var search = ""
    @State private var includeCompleted = false
    @State private var projectFilter: TaskProjectFilter = .all
    @State private var visibleTasks: [FTTask]
    private var searching: Bool { !TaskSearch.normalizedQuery(search).isEmpty }
    private var projectIsFiltered: Bool { !searching && (projectId != nil || projectFilter != .all) }
    private var scopedProjectID: String? {
        guard !searching else { return nil }
        if let projectId { return projectId }
        if case .project(let id) = projectFilter { return id }
        return nil
    }

    init(store: WorkspaceStore, workspace: Workspace, projectId: String?) {
        self.store = store
        self.workspace = workspace
        self.projectId = projectId
        // Render the initial list before navigation starts, rather than
        // animating an empty-to-populated collection during the push.
        _visibleTasks = State(initialValue: workspace.tasksForList(includeCompleted: false).filter { task in
            projectId.map { task.projectId == $0 } ?? true
        })
    }

    var body: some View {
        List {
            if visibleTasks.isEmpty {
                Text("No tasks match these filters").foregroundStyle(.secondary)
            }
            ForEach(visibleTasks) { task in
                TaskRow(
                    task: task, project: workspace.project(task.projectId), timeZone: workspace.settings.timeZone,
                    scopedProjectID: scopedProjectID, completionStatus: store.completionStatus(for: task),
                    completionEnabled: store.canComplete(task, in: workspace), blocked: workspace.hasUnfinishedPrerequisites(for: task),
                    warning: workspace.warnings.first { $0.taskId == task.id && ["deadline", "capacity"].contains($0.reason) },
                    searchQuery: search, onSelect: { store.selectedTask = task }, onComplete: { store.complete(task) },
                    onSplit: { store.splitForDeadline(task) }
                ).listRowInsets(EdgeInsets())
                    .id(task.id)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration:0.28), value:visibleTasks.map(\.id))
        #if os(iOS)
        .searchable(text:$search,prompt:"Search")
        #endif
        .navigationTitle(searching ? "Search results" : workspace.project(projectId)?.name ?? "Your tasks")
        .refreshable { await store.sync() }
        .onChange(of: workspace.tasks, initial: true) { refreshTasks() }
        .onChange(of: search) { refreshTasks() }
        .onChange(of: includeCompleted) { refreshTasks() }
        .onChange(of: projectFilter) { refreshTasks() }
        .onChange(of: projectId) { refreshTasks() }
        .onChange(of: workspace.projects) {
            if case .project(let id) = projectFilter, workspace.project(id) == nil { projectFilter = .all }
            refreshTasks()
        }
        .toolbar {
            if toolbarActive {
                #if os(macOS)
                if projectId != nil {
                    ToolbarItem(placement: .navigation) {
                        Button("Projects", systemImage: "chevron.left") { store.selectSection("projects") }
                            .help("Back to projects")
                            .accessibilityIdentifier("backToProjects")
                    }
                }
                MacTaskToolbar(store: store, text: $search, actionsWidth: 40) {
                    if let project = workspace.project(projectId) {
                        ProjectTaskSettingsMenu(includeCompleted: $includeCompleted, searching: searching) { store.projectEditor = .init(project: project) }
                            .frame(width: 32, height: 30)
                    } else {
                        TaskListFilterMenu(includeCompleted: $includeCompleted, projectFilter: $projectFilter,
                                           projectIsFiltered: projectIsFiltered, allowsProjectSelection: projectId == nil,
                                           projects: workspace.projectsAlphabetically)
                            .disabled(searching)
                            .frame(width: 32, height: 30)
                    }
                }
                #else
                ToolbarItem(placement: .primaryAction) {
                    if let project = workspace.project(projectId) {
                        ProjectTaskSettingsMenu(includeCompleted: $includeCompleted, searching: searching) { store.projectEditor = .init(project: project) }
                    } else {
                        TaskListFilterMenu(includeCompleted: $includeCompleted, projectFilter: $projectFilter,
                                           projectIsFiltered: projectIsFiltered, allowsProjectSelection: projectId == nil,
                                           projects: workspace.projectsAlphabetically)
                            .disabled(searching)
                    }
                }
                #endif
            }
        }
        .modifier(SectionScrollToTop(store: store, section: "tasks", anchor: projectId == nil ? visibleTasks.first?.id : nil))
    }
    private func refreshTasks() {
        if searching {
            visibleTasks = workspace.tasksMatchingSearch(search)
        } else {
            visibleTasks = workspace.tasksForList(includeCompleted: includeCompleted).filter { task in
                projectId.map { task.projectId == $0 } ?? projectFilter.matches(task.projectId)
            }
        }
    }
}
private struct ProjectTaskSettingsMenu: View {
    @Binding var includeCompleted: Bool
    let searching: Bool
    let onEdit: () -> Void

    var body: some View {
        Menu {
            Toggle("Show completed", isOn: $includeCompleted)
                .disabled(searching)
            Divider()
            Button("Edit project", systemImage: "pencil", action: onEdit)
                .accessibilityIdentifier("editProject")
        } label: {
            Label("Project settings", systemImage: "slider.horizontal.3")
        }
        .menuIndicator(.hidden)
        .tint(.followSupporting)
        .help("Project settings")
        .accessibilityIdentifier("projectSettings")
    }
}
private struct TaskListFilterMenu: View {
    @Binding var includeCompleted: Bool
    @Binding var projectFilter: TaskProjectFilter
    let projectIsFiltered: Bool
    let allowsProjectSelection: Bool
    let projects: [FTProject]

    var body: some View {
        Menu {
            Toggle("Show completed", isOn: $includeCompleted)
            if allowsProjectSelection {
                Divider()
                Picker("Project", selection: $projectFilter) {
                    Text("All projects").tag(TaskProjectFilter.all)
                    Text("No project").tag(TaskProjectFilter.unassigned)
                    ForEach(projects) { Text($0.name).tag(TaskProjectFilter.project($0.id)) }
                }
                .pickerStyle(.inline)
                .accessibilityIdentifier("taskProjectFilter")
            }
        } label: {
            TaskFilterIcon(active: projectIsFiltered)
        }
        .menuIndicator(.hidden)
        .tint(projectIsFiltered ? .followSelection : .followSupporting)
        .accessibilityLabel(projectIsFiltered ? "Filter tasks, project filter active" : "Filter tasks")
        .accessibilityIdentifier("tasksFilter")
    }
}

private enum TaskProjectFilter: Hashable {
    case all, unassigned, project(String)
    func matches(_ id: String?) -> Bool {
        switch self {
        case .all: true
        case .unassigned: id == nil
        case .project(let selected): id == selected
        }
    }
}
private enum ProjectLayout: String {
    case grid, list
}
struct ProjectsView: View {
    @Bindable var store: WorkspaceStore
    let projects: [FTProject]
    private var toolbarActive: Bool {
        #if os(macOS)
        store.selectedSection == "projects"
        #else
        true
        #endif
    }
    #if os(macOS)
    @AppStorage("followthrough.mac.projects.layout") private var layout: ProjectLayout = .list
    #else
    @AppStorage("followthrough.projects.layout") private var layout: ProjectLayout = .grid
    #endif
    @State private var taskProject: FTProject?
    @State private var deletingProject: FTProject?
    @State private var confirmDelete = false
    var body: some View {
        Group {
            if projects.isEmpty {
                ContentUnavailableView("No projects yet",systemImage:"folder",description:Text("Create a project to keep related tasks together."))
            } else if layout == .grid {
                ProjectGrid(projects:projects,onSelect:openProject,onEdit:{ store.projectEditor = .init(project: $0) },onDelete:requestDelete)
            } else {
                List(projects) { project in
                    Button { openProject(project) } label: {
                        ProjectListRow(project:project)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("openProject_\(project.id)")
                    .accessibilityHint("Opens project tasks")
                    .id(project.id)
                    .swipeActions(edge:.trailing,allowsFullSwipe:false) {
                        Button("Delete",systemImage:"trash",role:.destructive) { requestDelete(project) }.tint(.red)
                        Button("Edit",systemImage:"pencil") { store.projectEditor = .init(project: project) }.tint(.gray)
                    }
                    .contextMenu {
                        Button("Edit project",systemImage:"pencil") { store.projectEditor = .init(project: project) }
                        Button("Delete project",systemImage:"trash",role:.destructive) { requestDelete(project) }
                    }
                }
                .listStyle(.inset)
                .accessibilityIdentifier("projectsList")
            }
        }
        .background(Color.canvas)
        .navigationTitle("Your projects")
        .modifier(SectionScrollToTop(store: store, section: "projects", anchor: taskProject == nil ? (layout == .grid ? "projectsTop" : projects.first?.id) : nil))
        .onChange(of: store.sectionReselectionIDs["projects"]) {
            if store.selectedSection == "projects", taskProject != nil {
                taskProject = nil
            }
        }
        .toolbar {
            if toolbarActive {
                ToolbarItem(placement: .primaryAction) {
                    Button("New project", systemImage: "plus") { store.projectEditor = .init(project: nil) }
                        .tint(.followLink)
                        .help("New project")
                        .accessibilityIdentifier("newProject")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        layout = layout == .grid ? .list : .grid
                    } label: {
                        Label {
                            Text("Project view")
                        } icon: {
                            Image(systemName: layout == .grid ? "list.bullet" : "square.grid.2x2")
                        }
                    }
                    .labelStyle(.iconOnly)
                    .tint(.followSupporting)
                    .help(layout == .grid ? Text("Switch to list view") : Text("Switch to grid view"))
                    .accessibilityValue(layout == .grid ? Text("Grid") : Text("List"))
                    .accessibilityHint(layout == .grid ? Text("Switches to list view") : Text("Switches to grid view"))
                    .accessibilityIdentifier("projectLayoutToggle")
                }
            }
        }
        .confirmationDialog("Delete this project?",isPresented:$confirmDelete,titleVisibility:.visible) {
            Button("Delete project",role:.destructive) {
                if let project = deletingProject { store.deleteProject(project) }
                deletingProject = nil
            }
            Button("Cancel",role:.cancel) { deletingProject = nil }
        } message: { Text("Its tasks will be kept under No project.") }
        .navigationDestination(item:$taskProject) { project in
            if let workspace = store.presentationWorkspace {
                TasksView(store:store,workspace:workspace,projectId:project.id)
                    #if os(iOS)
                    .modifier(IOSWorkspaceContentInset(store: store))
                    #endif
            }
        }
    }
    private func openProject(_ project: FTProject) {
        #if os(macOS)
        store.selectSection(project.id)
        #else
        taskProject = project
        #endif
    }

    private func requestDelete(_ project: FTProject) {
        deletingProject = project
        confirmDelete = true
    }
}
private struct ProjectGrid: View {
    let projects: [FTProject]
    let onSelect: (FTProject) -> Void
    let onEdit: (FTProject) -> Void
    let onDelete: (FTProject) -> Void
    private var minimumCardWidth: CGFloat {
        #if os(macOS)
        240
        #else
        155
        #endif
    }
    var body: some View {
        ScrollView {
            LazyVGrid(columns:[GridItem(.adaptive(minimum:minimumCardWidth),spacing:16)],spacing:16) {
                ForEach(projects) { project in
                    Button { onSelect(project) } label: {
                        ProjectCard(project:project)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("openProject_\(project.id)")
                    .accessibilityHint("Opens project tasks")
                    .contextMenu {
                        Button("Edit project",systemImage:"pencil") { onEdit(project) }
                        Button("Delete project",systemImage:"trash",role:.destructive) { onDelete(project) }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth:1300)
            .frame(maxWidth:.infinity)
            .id("projectsTop")
        }
        .accessibilityIdentifier("projectsGrid")
    }
}
private struct ProjectCard: View {
    let project: FTProject
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            ProjectFolderIcon(color:project.color).font(.system(size:26,weight:.regular))
            VStack(alignment:.leading,spacing:8) {
                Text(project.name).font(.headline).foregroundStyle(.primary)
                if !project.description.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                    Text(project.description).font(.callout).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
        }
        .padding(20)
        .frame(maxWidth:.infinity,minHeight:174,maxHeight:.infinity,alignment:.topLeading)
        .background(Color.card,in:RoundedRectangle(cornerRadius:16))
        .overlay { RoundedRectangle(cornerRadius:16).strokeBorder(.primary.opacity(0.07),lineWidth:1) }
        .contentShape(RoundedRectangle(cornerRadius:16))
    }
}
private struct ProjectListRow: View {
    let project: FTProject
    var body: some View {
        HStack(alignment:.center,spacing:14) {
            ProjectFolderIcon(color:project.color).font(.title2).frame(width:28)
            VStack(alignment:.leading,spacing:5) {
                Text(project.name).font(.headline).foregroundStyle(.primary)
                if !project.description.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                    Text(project.description).font(.callout).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .padding(.vertical,10)
        .contentShape(Rectangle())
    }
}
private struct ProjectFolderIcon: View {
    let color: String
    var body: some View {
        Image(systemName:"folder.fill")
            .foregroundStyle(Color(hex:color))
            .accessibilityHidden(true)
    }
}
private struct ProjectPaletteColor: Identifiable {
    let name: LocalizedStringResource
    let hex: String
    var id: String { hex }
    static let blue = "#4465FF"
    static let all: [ProjectPaletteColor] = [
        .init(name:"Blue",hex:blue),
        .init(name:"Indigo",hex:"#6554E8"),
        .init(name:"Violet",hex:"#994CFF"),
        .init(name:"Orchid",hex:"#BB40EF"),
        .init(name:"Magenta",hex:"#E832C9"),
        .init(name:"Rose",hex:"#FF4F70"),
        .init(name:"Red",hex:"#F13D49"),
        .init(name:"Coral",hex:"#FF6542"),
        .init(name:"Orange",hex:"#FF8A2B"),
        .init(name:"Amber",hex:"#FFB627"),
        .init(name:"Yellow",hex:"#FFD60A"),
        .init(name:"Lime",hex:"#A3C52D"),
        .init(name:"Green",hex:"#16BF83"),
        .init(name:"Teal",hex:"#00A99A"),
        .init(name:"Cyan",hex:"#00BBD4"),
        .init(name:"Sky",hex:"#24A3FF")
    ]
}
private struct ProjectColorSelection {
    var hex: String = ProjectPaletteColor.blue
    var color: Color {
        get { Color(hex:hex) }
        set {
            #if os(macOS)
            guard let rgb = NSColor(newValue).usingColorSpace(.sRGB) else { return }
            let components = [rgb.redComponent,rgb.greenComponent,rgb.blueComponent]
            #else
            guard let sRGB = CGColorSpace(name:CGColorSpace.sRGB),
                  let rgb = UIColor(newValue).cgColor.converted(to:sRGB,intent:.relativeColorimetric,options:nil),
                  let values = rgb.components, values.count >= 3 else { return }
            let components = Array(values.prefix(3))
            #endif
            let chosenHex = "#" + components.map { String(format:"%02X",Int((min(1,max(0,$0)) * 255).rounded())) }.joined()
            if !matches(chosenHex) { hex = chosenHex }
        }
    }
    var isCustom: Bool { !ProjectPaletteColor.all.contains { matches($0.hex) } }
    func matches(_ other: String) -> Bool { hex.caseInsensitiveCompare(other) == .orderedSame }
}
private struct ProjectColorPalette: View {
    let store: WorkspaceStore
    @Binding var selection: ProjectColorSelection
    #if os(macOS)
    @State private var colorPanel = ProjectColorPanelPresenter()
    #else
    @State private var showingCustomColor = false
    #endif
    var body: some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:44),spacing:6)],spacing:6) {
            ForEach(ProjectPaletteColor.all) { color in
                Button { selection.hex = color.hex } label: {
                    ProjectColorDot(color:Color(hex:color.hex),selected:selection.matches(color.hex))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(color.name))
                .accessibilityValue(selection.matches(color.hex) ? "Selected" : "")
                .accessibilityAddTraits(selection.matches(color.hex) ? .isSelected : [])
                .accessibilityIdentifier("projectColor_\(color.hex)")
                .help(Text(color.name))
            }
            #if os(macOS)
            Button { colorPanel.show(selection:$selection) } label: {
                ProjectSpectrumDot(color:selection.color,selected:selection.isCustom)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Custom color")
            .accessibilityValue(selection.isCustom ? "Selected, \(selection.hex)" : "Choose any color")
            .accessibilityIdentifier("projectCustomColor")
            .help("Choose any color")
            #else
            Button { showingCustomColor = true } label: {
                ProjectSpectrumDot(color:selection.color,selected:selection.isCustom)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Custom color")
            .accessibilityValue(selection.isCustom ? "Selected, \(selection.hex)" : "Choose any color")
            .accessibilityIdentifier("projectCustomColor")
            #endif
        }
        .accessibilityIdentifier("projectColorPalette")
        #if os(macOS)
        .onChange(of:selection.hex) { _, _ in colorPanel.updateColor(selection.color) }
        .onDisappear { colorPanel.close() }
        #else
        .sheet(isPresented:$showingCustomColor) {
            ProjectSystemColorPicker(selection:$selection.color,isPresented:$showingCustomColor)
                .safeAreaInset(edge:.bottom,spacing:0) {
                    HStack {
                        Spacer()
                        Button { showingCustomColor = false } label: {
                            Text("Done").foregroundStyle(Color.followActionLabel)
                        }
                            .buttonStyle(.borderedProminent)
                            .tint(.followActionFill)
                            .controlSize(.large)
                            .accessibilityIdentifier("doneProjectColorPicker")
                    }
                    .padding(.horizontal,20)
                    .padding(.vertical,12)
                    .background(.bar)
                }
                .captureSheet(store)
        }
        #endif
    }
}
#if os(macOS)
@MainActor private final class ProjectColorPanelPresenter: NSObject {
    private static weak var activeOwner: ProjectColorPanelPresenter?
    private var selection: Binding<ProjectColorSelection>?
    func show(selection: Binding<ProjectColorSelection>) {
        Self.activeOwner?.close()
        self.selection = selection
        Self.activeOwner = self
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = NSColor(selection.wrappedValue.color)
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        panel.makeKeyAndOrderFront(nil)
    }
    func updateColor(_ color: Color) {
        guard Self.activeOwner === self else { return }
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.color = NSColor(color)
        panel.setTarget(self)
    }
    func close() {
        guard Self.activeOwner === self else { selection = nil; return }
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.orderOut(nil)
        selection = nil
        Self.activeOwner = nil
    }
    @objc private func colorChanged(_ panel: NSColorPanel) {
        guard Self.activeOwner === self, let selection else { return }
        selection.wrappedValue.color = Color(nsColor:panel.color)
    }
}
#else
private struct ProjectSystemColorPicker: UIViewControllerRepresentable {
    @Binding var selection: Color
    @Binding var isPresented: Bool
    func makeCoordinator() -> Coordinator { Coordinator(parent:self) }
    func makeUIViewController(context: Context) -> UIColorPickerViewController {
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false
        picker.selectedColor = UIColor(selection)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIColorPickerViewController,context: Context) {
        context.coordinator.parent = self
        let selectedColor = UIColor(selection)
        if picker.selectedColor != selectedColor { picker.selectedColor = selectedColor }
    }
    static func dismantleUIViewController(_ picker: UIColorPickerViewController,coordinator: Coordinator) {
        picker.delegate = nil
    }
    @MainActor final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        var parent: ProjectSystemColorPicker
        init(parent: ProjectSystemColorPicker) { self.parent = parent }
        func colorPickerViewController(_ viewController: UIColorPickerViewController,didSelect color: UIColor,continuously: Bool) {
            parent.selection = Color(uiColor:color)
        }
        func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
            parent.isPresented = false
        }
    }
}
#endif
private struct ProjectColorDot: View {
    let color: Color
    let selected: Bool
    var body: some View {
        Circle().fill(color)
            .frame(width:28,height:28)
            .overlay {
                Circle().strokeBorder(.primary.opacity(selected ? 1 : 0),lineWidth:2)
                    .frame(width:36,height:36)
            }
            .frame(width:44,height:44)
            .contentShape(Circle())
    }
}
private struct ProjectSpectrumDot: View {
    let color: Color
    let selected: Bool
    private let spectrum: [Color] = [.red,.orange,.yellow,.green,.cyan,.blue,.purple,.red]
    var body: some View {
        Circle().fill(AngularGradient(colors:spectrum,center:.center))
            .frame(width:28,height:28)
            .overlay {
                Circle().fill(selected ? color : Color.card).frame(width:16,height:16)
                Circle().strokeBorder(.primary.opacity(selected ? 1 : 0),lineWidth:2)
                    .frame(width:36,height:36)
            }
            .frame(width:44,height:44)
            .background(Color.card,in:Circle())
    }
}
private struct ProjectKeywordDraft: Identifiable {
    let id = UUID()
    var text: String
    var suggestion: String?
}

struct ProjectEditor: View {
    let store: WorkspaceStore
    let project: FTProject?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var shortName: String
    @State private var detail: String
    @State private var projectColor: ProjectColorSelection
    @State private var keywords: [ProjectKeywordDraft]
    @State private var keywordInput = ""
    @State private var excludedSuggestions = Set<String>()
    @State private var confirmDiscard = false

    init(store: WorkspaceStore, project: FTProject?) {
        self.store = store
        self.project = project
        _name = State(initialValue: project?.name ?? "")
        _shortName = State(initialValue: project?.shortName ?? "")
        _detail = State(initialValue: project?.description ?? "")
        _projectColor = State(initialValue: ProjectColorSelection(hex: project?.color ?? ProjectPaletteColor.blue))
        _keywords = State(initialValue: (project?.aliases ?? []).map { ProjectKeywordDraft(text: $0) })
    }

    private var validName: Bool { !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    private var hasChanges: Bool {
        name != (project?.name ?? "")
        || shortName != (project?.shortName ?? "")
        || detail != (project?.description ?? "")
        || !projectColor.matches(project?.color ?? ProjectPaletteColor.blue)
        || acceptedKeywords != ProjectKeywords.unique(project?.aliases ?? [])
    }
    private var acceptedKeywords: [String] { ProjectKeywords.unique(keywords.map(\.text) + [keywordInput]) }
    private var suggestions: [String] {
        ProjectKeywords.suggestions(name: name, shortName: shortName, projects: store.workspace?.projects ?? [], projectID: project?.id)
    }
    private var keywordError: String? {
        if acceptedKeywords.count > 20 { return "Use up to 20 keywords." }
        if acceptedKeywords.contains(where: { $0.utf16.count > 100 }) { return "Keep each keyword within 100 characters." }
        return nil
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Project name",text:$name).accessibilityIdentifier("projectName")
                    TextField("Calendar label",text:$shortName)
                    TextField("Description",text:$detail,axis:.vertical).lineLimit(3...6)
                }
                Section("Color") {
                    ProjectColorPalette(store: store, selection:$projectColor)
                }
                ProjectKeywordsEditor(
                    keywords: $keywords, input: $keywordInput,
                    suggestions: suggestions.filter { candidate in
                        let key = ProjectKeywords.normalized(candidate)
                        return !acceptedKeywords.contains { ProjectKeywords.normalized($0) == key } && !excludedSuggestions.contains(key)
                    },
                    error: keywordError,
                    canAdd: !keywordInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && keywordError == nil,
                    onAdd: addKeyword, onSuggestion: addSuggestion, onRemove: removeKeyword
                )
            }
            .formStyle(.grouped)
            .navigationTitle(project == nil ? "New project" : "Edit project")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    EditorCancelButton(onCancel: requestDismiss)
                        .accessibilityIdentifier("cancelProject")
                }
                ToolbarItem(placement:.confirmationAction) {
                    EditorConfirmButton(enabled: validName && hasChanges && keywordError == nil, onSave: save)
                        .accessibilityIdentifier("saveProject")
                }
            }
            .alert("Discard your changes?", isPresented: $confirmDiscard) {
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) { }
            } message: {
                Text("Your changes to this project have not been saved.")
            }
        }
        .interactiveDismissDisabled(hasChanges)
        .onChange(of: name) { refreshSuggestionsForNewProject() }
        .onChange(of: shortName) { refreshSuggestionsForNewProject() }
        #if os(macOS)
        .frame(width:600,height:640)
        #endif
    }

    private func requestDismiss() {
        if hasChanges { confirmDiscard = true }
        else { dismiss() }
    }

    private func save() {
        guard validName && hasChanges && keywordError == nil else { return }
        let values: [String:JSONValue] = ["name":.string(name),"shortName":.string(shortName),"description":.string(detail),"color":.string(projectColor.hex),"aliases":.array(acceptedKeywords.map(JSONValue.string))]
        var fields: [String:JSONValue] = ["project":.object(values)]
        if let project {
            fields["id"] = .string(project.id)
            fields["expectedProject"] = .object([
                "name": .string(project.name), "shortName": project.shortName.map(JSONValue.string) ?? .null,
                "description": .string(project.description), "color": .string(project.color),
                "aliases": .array(project.aliases.map(JSONValue.string))
            ])
        }
        if store.mutate(action:project == nil ? "create_project" : "update_project",title:name,fields:fields) { dismiss() }
    }

    private func refreshSuggestionsForNewProject() {
        guard project == nil else { return }
        let candidates = suggestions
        let keys = Set(candidates.map(ProjectKeywords.normalized))
        keywords = keywords.compactMap { draft in
            var draft = draft
            if draft.suggestion != draft.text { draft.suggestion = nil }
            if draft.suggestion != nil && !keys.contains(ProjectKeywords.normalized(draft.text)) { return nil }
            return draft
        }
        var present = Set(keywords.map { ProjectKeywords.normalized($0.text) })
        for candidate in candidates where keywords.count < 20 {
            let key = ProjectKeywords.normalized(candidate)
            if !excludedSuggestions.contains(key), present.insert(key).inserted {
                keywords.append(ProjectKeywordDraft(text: candidate, suggestion: candidate))
            }
        }
    }
    private func addKeyword() {
        guard keywordError == nil else { return }
        let value = keywordInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if !keywords.contains(where: { ProjectKeywords.normalized($0.text) == ProjectKeywords.normalized(value) }) {
            keywords.append(ProjectKeywordDraft(text: value))
        }
        keywordInput = ""
    }
    private func addSuggestion(_ value: String) {
        guard acceptedKeywords.count < 20 else { return }
        keywords.append(ProjectKeywordDraft(text: value, suggestion: value))
    }
    private func removeKeyword(_ draft: ProjectKeywordDraft) {
        excludedSuggestions.insert(ProjectKeywords.normalized(draft.text))
        keywords.removeAll { $0.id == draft.id }
    }
}

private struct ProjectKeywordsEditor: View {
    @Binding var keywords: [ProjectKeywordDraft]
    @Binding var input: String
    let suggestions: [String]
    let error: String?
    let canAdd: Bool
    let onAdd: () -> Void
    let onSuggestion: (String) -> Void
    let onRemove: (ProjectKeywordDraft) -> Void

    var body: some View {
        Group {
            Section {
                ForEach($keywords) { $keyword in
                    HStack(spacing: 8) {
                        TextField("Keyword", text: $keyword.text, axis: .vertical)
                            .lineLimit(1...3)
                            .accessibilityLabel("Keyword")
                            .accessibilityIdentifier("projectKeyword_\(keyword.id)")
                        if keyword.suggestion == keyword.text {
                            Text("Suggested").font(.caption).foregroundStyle(.secondary)
                        }
                        Button { onRemove(keyword) } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove keyword \(keyword.text)")
                    }
                }
                HStack {
                    TextField("Add a keyword", text: $input)
                        .accessibilityIdentifier("projectKeywordInput")
                        .onSubmit(onAdd)
                    Button(action: onAdd) {
                        Image(systemName: "plus.circle").frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain).foregroundStyle(canAdd ? Color.followLink : Color.secondary).disabled(!canAdd)
                    .accessibilityLabel("Add keyword")
                    .accessibilityIdentifier("projectKeywordAdd")
                }
                if let error { Text(error).foregroundStyle(Color.followError) }
            } header: {
                Text("Keywords")
            } footer: {
                Text("Other names and dictation variants. Suggested keywords can be edited or removed.")
            }
            if !suggestions.isEmpty {
                Section("Suggestions") {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button { onSuggestion(suggestion) } label: {
                            Label(suggestion, systemImage: "plus.circle").frame(minHeight: 44)
                        }
                        .buttonStyle(.plain).tint(.followLink)
                        .disabled(ProjectKeywords.unique(keywords.map(\.text) + [input]).count >= 20)
                        .accessibilityLabel("Add suggested keyword \(suggestion)")
                    }
                }
            }
        }
    }
}
#if os(macOS)
enum MenuBarIconAppearance {
    static let monochromeDefaultsKey = "followthrough.menuBar.monochrome"
    static let monochromeImage: NSImage = {
        let mark = NSImage(resource: .followthroughMark)
        let image = mark.withSymbolConfiguration(.init(pointSize: 16, weight: .regular, scale: .medium)) ?? mark
        image.isTemplate = true
        return image
    }()
    static let mintImage: NSImage = {
        // Bake the brand color into an original image so the menu bar retains it.
        let size = monochromeImage.size
        let image = NSImage(size: size)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let mint = NSColor(Color.followMint).usingColorSpace(.sRGB) ?? NSColor(Color.followMint)
        for scale in [1.0, 2.0] {
            guard let context = CGContext(data: nil, width: Int(size.width * scale),
                                          height: Int(size.height * scale), bitsPerComponent: 8,
                                          bytesPerRow: 0, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            context.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            let rect = NSRect(origin: .zero, size: size)
            monochromeImage.draw(in: rect)
            context.setBlendMode(.sourceIn)
            context.setFillColor(mint.cgColor)
            context.fill(rect)
            NSGraphicsContext.restoreGraphicsState()
            if let rendered = context.makeImage() {
                let representation = NSBitmapImageRep(cgImage: rendered)
                representation.size = size
                image.addRepresentation(representation)
            }
        }
        image.isTemplate = false
        return image
    }()
}

struct MenuBarContent: View {
    @Bindable var store: WorkspaceStore
    @State private var limitedTaskID: String?
    let menuBar: MacMenuBarCapture
    let openMainWindow: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var submittedCaptureID: String?
    @State private var captureError: String?
    @State private var openingHandoff = false
    @State private var preparedHandoff: TaskHandoff?
    @State private var assistantChoiceTask: FTTask?
    @State private var handoffError: String?
    @State private var handoffNotice: String?
    private var nextTask: FTTask? { menuBar.upNext?.task }
    private var submitting: Bool { submittedCaptureID != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let project = store.presentationWorkspace?.projects.first { $0.id == nextTask?.projectId }
            MenuBarHeader(projectName: project?.name, onOpenApp: showMainWindow)
            if let task = nextTask {
                MenuBarTaskSummary(
                    title: task.displayTitle(project: project, scopedProjectID: task.projectId),
                    minutes: task.remainingMinutes,
                    onOpen: { openTask(task) }
                )
                MenuBarTaskActions(
                    completed: store.completionStatus(for: task) == "done",
                    canComplete: store.canComplete(task) && !openingHandoff,
                    openingHandoff: openingHandoff,
                    onComplete: { store.complete(task) },
                    onHandoff: { handoff(task) }
                )
                .popover(item: $assistantChoiceTask) { requested in
                    AssistantChoices { assistant in
                        assistantChoiceTask = nil
                        handoff(requested, assistant: assistant)
                    } cancel: {
                        assistantChoiceTask = nil
                    }
                }
                .taskHandoffInstructions(store: store, handoff: $preparedHandoff, onOpen: openPreparedHandoff)
            } else {
                Text(store.workspace == nil ? "Connect your workspace to get started." : "That’s it for today!")
                    .font(.headline)
                    .accessibilityIdentifier("menuBarEmptyState")
            }
            if let nextTask, limitedTaskID == nextTask.id, store.workspace?.membership?.status == "free" {
                HandoffLimit { openOffer(.handoff) }
            } else if let handoffError { Text(handoffError).font(.callout).foregroundStyle(Color.followError) }
            if let handoffNotice { Text(handoffNotice).font(.callout).foregroundStyle(.secondary) }
            Divider()
            if store.selectedTask != nil || store.captureReceipt?.basicTaskSaved == true && store.weeklyCapturesUsedUp,
               let receipt = store.captureReceipt {
                MenuBarCaptureReceipt(receipt: receipt, connected: store.connected,
                                      onDone: { store.finishCapture() },
                                      onRetry: { if store.connected { store.retry() } else { store.connect() } },
                                      onEdit: store.editBlockedCapture)
            } else {
                MenuBarCaptureComposer(text: $store.captureText, submitting: submitting, basic: store.weeklyCapturesUsedUp,
                                       error: captureError, focusRequestID: menuBar.focusRequestID, onSubmit: submitCapture)
            }
            if store.weeklyCapturesUsedUp, let usage = store.workspace?.membership?.freeUsage?.aiCapturesThisWeek {
                MacCaptureLimit(allowance: usage) { openOffer(.capture) }
            }
        }
        .padding(12)
        .frame(width: 340)
        .onChange(of: nextTask) { previous, current in
            guard previous?.isSameVersion(as: current) != true else { return }
            assistantChoiceTask = nil
            preparedHandoff = nil
            handoffError = nil
            limitedTaskID = nil
            handoffNotice = nil
        }
        .onChange(of: store.workspace?.membership?.freeUsage?.handoffsToday.used) { limitedTaskID = nil }
        .onChange(of: store.captureReceipt?.phase) { _, _ in followCaptureProgress() }
        .onChange(of: store.captureText) { captureError = nil }
        .onAppear(perform: followCaptureProgress)
        .task { await store.refreshWorkspaceIfDue() }
    }

    private func openOffer(_ reason: ProOfferReason) {
        showMainWindow()
        store.presentProOffer(reason)
    }

    private func followCaptureProgress() {
        guard let id = submittedCaptureID else { return }
        guard let receipt = store.captureReceipt, receipt.id == id else {
            submittedCaptureID = nil
            return
        }
        switch receipt.phase {
        case .saved where store.weeklyCapturesUsedUp && receipt.basicTaskSaved: submittedCaptureID = nil
        case .saved, .needsAttention: showCaptureResult()
        case .queued(let message): if message != nil || !store.connected { showCaptureResult() }
        case .sending: break
        }
    }

    private func submitCapture() {
        guard !submitting, !store.captureText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard store.workspace != nil else { showMainWindow(); return }
        if store.captureReceipt != nil { showCaptureResult(); return }
        guard !store.blockedMutation else {
            captureError = "Review your waiting changes in Followthrough before adding a request."; return
        }
        guard store.capture(store.captureText) else {
            captureError = store.error ?? "Could not save this request. Your text is still here."; return
        }
        captureError = nil
        submittedCaptureID = store.captureReceipt?.id
        if !store.connected { showCaptureResult() }
    }

    private func showCaptureResult() {
        submittedCaptureID = nil
        // Keep the result in the menu bar while another task's draft is open.
        // Capture uses its own durable request and must not dismiss that editor.
        guard store.selectedTask == nil else { return }
        store.selectedSection = "today"
        store.focusCapture()
        showMainWindow()
    }

    private func showMainWindow() {
        openMainWindow()
    }

    private func openTask(_ task: FTTask) {
        store.dismissCaptureFocus()
        // Keep an existing editor and its unsaved changes intact.
        if store.selectedTask == nil { store.selectedTask = task }
        showMainWindow()
    }

    private func handoff(_ task: FTTask, assistant: AIAssistant? = nil) {
        // The next task can change while the server or the chooser is open.
        guard !openingHandoff, task.isSameVersion(as: nextTask) else { return }
        handoffError = nil
        limitedTaskID = nil
        handoffNotice = nil
        if assistant == nil && store.askForAssistant {
            assistantChoiceTask = task
            return
        }
        openingHandoff = true
        Task {
            do {
                let handoff = try await store.handoff(task, assistant: assistant)
                openingHandoff = false
                guard task.isSameVersion(as: nextTask) else { return }
                guard let handoff else {
                    assistantChoiceTask = task
                    return
                }
                if handoff.requiresPaste {
                    try handoff.prepareForOpening()
                    preparedHandoff = handoff
                } else { openPreparedHandoff(handoff) }
            } catch {
                openingHandoff = false
                guard task.isSameVersion(as: nextTask) else { return }
                if store.isDailyHandoffLimit(error) { limitedTaskID = task.id }
                else { handoffError = error.localizedDescription }
            }
        }
    }

    private func openPreparedHandoff(_ handoff: TaskHandoff) {
        guard !openingHandoff else { return }
        openingHandoff = true
        Task {
            do {
                try handoff.prepareForOpening()
                if handoff.requiresPaste {
                    handoffNotice = String(localized: handoff.pasteInstructions)
                }
                if await handoff.openApp() { openingHandoff = false }
                else {
                    openURL(handoff.browserURL) { accepted in
                        openingHandoff = false
                        if !accepted { handoffError = String(localized: "Could not open \(handoff.assistant.displayName). Try again.") }
                    }
                }
            } catch {
                openingHandoff = false
                handoffError = error.localizedDescription
            }
        }
    }

}

private struct MenuBarCaptureReceipt: View {
    let receipt: CaptureReceipt
    let connected: Bool
    let onDone: () -> Void
    let onRetry: () -> Void
    let onEdit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch receipt.phase {
            case .sending:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Adding to your plan…")
                }
            case .saved(let tasks):
                if receipt.basicTaskSaved {
                    Text("Saved as a basic task").fontWeight(.semibold)
                    Text(receipt.source).lineLimit(3).foregroundStyle(.secondary)
                } else {
                    Label(tasks.count == 1 ? "1 task added" : "\(tasks.count) tasks added", systemImage: "checkmark.circle.fill")
                        .fontWeight(.semibold)
                }
                Button("Add another", action: onDone)
                    .accessibilityIdentifier("menuBarCaptureAnother")
            case .queued(let message):
                Label("Saved on this device", systemImage: "tray.and.arrow.down")
                    .fontWeight(.semibold)
                Text(message ?? "Waiting to sync with your workspace. Your request will be added when the connection is available.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Keep working", action: onDone)
                    Spacer()
                    Button(connected ? "Retry now" : "Reconnect", action: onRetry)
                        .accessibilityIdentifier("menuBarCaptureRetry")
                }
            case .needsAttention(let message):
                Label("Couldn’t add this request", systemImage: "exclamationmark.circle")
                    .fontWeight(.semibold)
                Text(message).foregroundStyle(.secondary)
                Button("Edit request", action: onEdit)
                    .accessibilityIdentifier("menuBarCaptureEdit")
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menuBarCaptureReceipt")
    }
}

private struct MenuBarCaptureComposer: View {
    @Binding var text: String
    let submitting: Bool
    let basic: Bool
    let error: String?
    let focusRequestID: Int
    let onSubmit: () -> Void
    @FocusState private var inputFocused: Bool

    var body: some View {
        if submitting {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Adding to your plan…").font(.callout)
            }
            .accessibilityIdentifier("menuBarCaptureProgress")
        } else {
            HStack(alignment: .center, spacing: 8) {
                TextField("New task… (⌃⌥F)", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .lineLimit(1...4)
                    .focused($inputFocused)
                    .defaultFocus($inputFocused, true)
                    .task {
                        // The field is recreated after Add another or Edit request.
                        // Wait for it to attach before restoring keyboard focus.
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        inputFocused = true
                    }
                    .onDisappear { inputFocused = false }
                    .onChange(of: focusRequestID) { inputFocused = true }
                    .onSubmit(onSubmit)
                    .onKeyPress(keys: [.return], phases: .down) { key in
                        if key.modifiers.contains(.shift) { return .ignored }
                        onSubmit(); return .handled
                    }
                    .accessibilityLabel("New task")
                    .accessibilityHint("Describe a task, or several, in a single prompt. Rambling and details encouraged. Press Return to add; Shift-Return starts a new line.")
                    .accessibilityIdentifier("menuBarCaptureInput")
                Group {
                    if basic {
                        Button("Save basic task", action: onSubmit)
                            .buttonStyle(.borderedProminent).tint(.followActionFill).foregroundStyle(Color.followActionLabel)
                    } else {
                        Button(action: onSubmit) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 12, weight: .semibold))
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.borderedProminent).tint(.followActionFill)
                        .foregroundStyle(Color.followActionLabel).buttonBorderShape(.circle)
                        .accessibilityLabel("Add to plan")
                    }
                }
                .controlSize(.small)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
                .help(basic ? "Save basic task (Return)" : "Add to plan (Return)")
                .accessibilityIdentifier("menuBarCaptureSubmit")
            }
            .padding(8)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            if let error { Text(error).font(.callout).foregroundStyle(Color.followError) }
        }
    }
}

private struct MenuBarHeader: View {
    let projectName: String?
    let onOpenApp: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if let projectName {
                Text("Up next for \(projectName):")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            } else {
                Text("Up next:").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Open App", action: onOpenApp)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help("Open the Followthrough window")
                .accessibilityIdentifier("menuBarOpenApp")
        }
    }
}

private struct MenuBarTaskSummary: View {
    let title: String
    let minutes: Int
    let onOpen: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button(action: onOpen) {
                Text(title).font(.system(size: 16, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open task in Followthrough")
            .accessibilityIdentifier("menuBarOpenTask")
            MenuBarTaskDuration(minutes: minutes).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct MenuBarTaskDuration: View {
    let minutes: Int
    var body: some View {
        Text("\(FTTask.duration(minutes)) task")
    }
}

private struct MenuBarTaskActions: View {
    let completed: Bool
    let canComplete: Bool
    let openingHandoff: Bool
    let onComplete: () -> Void
    let onHandoff: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Button(action: onComplete) {
                Label(completed ? "Completed" : "Mark as complete", systemImage: completed ? "checkmark.circle.fill" : "checkmark.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.primary)
            .disabled(!canComplete)
            .accessibilityIdentifier("menuBarComplete")
            Button(action: onHandoff) {
                HStack(spacing: 6) {
                    if openingHandoff { ProgressView().controlSize(.mini) }
                    Label("Do this for me", systemImage: "sparkles")
                }.frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.followActionFill).foregroundStyle(Color.followActionLabel)
            .disabled(openingHandoff || completed)
            .accessibilityIdentifier("menuBarHandoff")
        }
        .font(.system(size: 12, weight: .medium))
        .controlSize(.regular)
    }
}
#endif

extension Color {
    static var canvas: Color {
        #if os(macOS)
        Color(nsColor:.windowBackgroundColor)
        #else
        Color(uiColor:.systemGroupedBackground)
        #endif
    }
    static var card: Color {
        #if os(macOS)
        Color(nsColor:NSColor(name:nil) { appearance in
            appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? NSColor(calibratedWhite:0.15,alpha:1) : .white
        })
        #else
        Color(uiColor:.secondarySystemGroupedBackground)
        #endif
    }
    static var fieldSurface: Color {
        #if os(macOS)
        Color(nsColor:NSColor(name:nil) { appearance in
            appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? NSColor(calibratedWhite:0.11,alpha:1) : NSColor(calibratedWhite:0.965,alpha:1)
        })
        #else
        Color(uiColor:.tertiarySystemFill)
        #endif
    }
}
