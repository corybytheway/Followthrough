// Created by Cory McCabe
import SwiftUI

private enum MinuteField { case worked, left }

struct TaskEditor: View {
    let store: WorkspaceStore
    let task: FTTask
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft: FTTask
    @FocusState private var minuteFocus: MinuteField?
    @State private var time: TaskTimeDraft
    @State private var saved: FTTask
    @State private var confirmDelete = false
    @State private var confirmDiscard = false
    @State private var saveFailed = false
    @State private var closing = false
    @State private var handoffError: String?
    @State private var dailyHandoffLimit = false
    @State private var showHandoffOffer = false
    @State private var openingHandoff = false
    @State private var preparedHandoff: TaskHandoff?
    @State private var choosingAssistant = false

    init(store: WorkspaceStore, task: FTTask) {
        self.store = store
        self.task = task
        // Keep exact stored durations, including values outside the presets.
        var draft = task
        draft.splitPreference = task.savedSplitPreference
        _draft = State(initialValue: draft)
        _time = State(initialValue: TaskTimeDraft(task))
        _saved = State(initialValue: task)
    }

    private var pendingChanges: [String: JSONValue] {
        draft.edits(since: saved).merging(time.changes) { _, value in value }
    }

    private var hasChanges: Bool { time.invalid || !pendingChanges.isEmpty }

    var body: some View {
        let workspace = store.presentationWorkspace
        let changes = pendingChanges
        let validationError = hasChanges ? self.validationError(in: workspace) : nil
        let canHandoff = handoffTask != nil
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    TaskPrimaryActions(
                        completed: draft.status == "done",
                        active: draft.active,
                        canComplete: validationError == nil && store.canComplete(draft, in: workspace),
                        canHandoff: canHandoff,
                        openingHandoff: openingHandoff,
                        assistant: store.askForAssistant ? nil : store.defaultAssistant,
                        choosingAssistant: $choosingAssistant,
                        onComplete: {
                            if draft.status == "done" && time.remaining == 0 {
                                draft.status = "ready"
                            } else {
                                performAction(store.complete)
                            }
                        },
                        onHandoff: handoff
                    )
                    .onChange(of: canHandoff) {
                        if !canHandoff { choosingAssistant = false; preparedHandoff = nil }
                    }
                    .taskHandoffInstructions(store: store, handoff: $preparedHandoff, onOpen: openPreparedHandoff)
                    if dailyHandoffLimit, store.workspace?.membership?.status == "free" {
                        HandoffLimit { showHandoffOffer = true }
                    }
                    if let handoffError { Text(handoffError).foregroundStyle(Color.followError) }
                    TaskIdentityFields(draft: $draft, projects: workspace?.projectsAlphabetically ?? [])
                    TaskSecondaryActions(
                        onPostpone: { performAction { store.postpone($0, nextWeek: false) } },
                        onNextWeek: { performAction { store.postpone($0, nextWeek: true) } }
                    )
                    .disabled(validationError != nil || store.isTaskPaused(task.id))
                    BasecampTaskAction(store: store, task: currentTask,
                                       canSend: draft.active && canHandoff && !openingHandoff)
                    TaskPlanningFields(draft: $draft, time: $time, minuteFocus: $minuteFocus, sessionMinutes: sessionMinutes,
                                       canLog: draft.active, canFinish: workspace?.hasUnfinishedPrerequisites(for: draft) != true)
                    if !draft.steps.isEmpty { SuggestedStepsSection(steps: $draft.steps) }
                    TaskNotesField(notes: $draft.notes)
                    TaskPrerequisitesSection(
                        groups: TaskPrerequisites.groups(
                            tasks: workspace?.tasks ?? [],
                            projects: workspace?.projects ?? [],
                            excluding: task.id, projectID: draft.projectId
                        ),
                        blockers: $draft.blockers
                    )
                    TaskOriginalInput(source: saved.source, createdAt: saved.createdAt)
                    Button("Delete task", role: .destructive) { confirmDelete = true }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .controlSize(.large)
                        .disabled(store.isTaskPaused(task.id))
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("taskEditorScroll")
            .background(Color.canvas)
            .navigationTitle("Task details")
            .safeAreaInset(edge: .bottom) {
                if let problem = validationError ?? saveProblem {
                    Label(problem, systemImage: validationError != nil || saveFailed ? "exclamationmark.triangle" : "info.circle")
                        .font(.callout)
                        .foregroundStyle(validationError != nil || saveFailed ? Color.followError : Color.secondary)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(.regularMaterial)
                        .accessibilityIdentifier("taskSaveProblem")
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark", action: requestDismiss)
                        #if os(macOS)
                        .labelStyle(.titleOnly)
                        .buttonStyle(.bordered)
                        #else
                        .labelStyle(.iconOnly)
                        #endif
                        .tint(.primary)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("closeTask")
                }
            }
            .confirmationDialog("Delete this task?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete task", role: .destructive) {
                    if store.deleteTask(currentTask) { close() }
                }
            }
            .alert("Discard unsaved changes?", isPresented: $confirmDiscard) {
                Button("Discard changes", role: .destructive, action: close)
                Button("Keep editing", role: .cancel) { }
            } message: {
                Text(validationError ?? saveProblem ?? String(localized: "Your latest changes could not be saved."))
            }
        }
        .interactiveDismissDisabled(validationError != nil || saveFailed)
        .onChange(of: incomingTask, initial: true) { refreshFromWorkspace() }
        .onChange(of: hasChanges) {
            if !hasChanges { refreshFromWorkspace() }
        }
        // Work logs are cumulative. A pause between digits must never record
        // a partial entry. Save when leaving both fields or closing the editor.
        .onChange(of: minuteFocus) {
            if minuteFocus == nil { saveIfNeeded() }
        }
        .onChange(of: time) {
            if minuteFocus == nil { saveIfNeeded() }
        }
        .task(id: draft) {
            guard !changes.isEmpty else { saveFailed = false; return }
            guard minuteFocus == nil || !time.hasInput else { return }
            if changes.keys.allSatisfy({ $0 == "title" || $0 == "notes" }) {
                do { try await Task.sleep(for: .milliseconds(400)) }
                catch { return }
            }
            if !Task.isCancelled { saveIfNeeded() }
        }
        .onChange(of: scenePhase) {
            if scenePhase != .active { saveIfNeeded() }
        }
        .onDisappear { saveIfNeeded() }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            saveIfNeeded()
        }
        .frame(width: 660, height: 620)
        .font(.system(size: 14))
        #endif
        .sheet(isPresented: $showHandoffOffer) {
            #if os(macOS)
            MacMembershipSheet(store: store, reason: .handoff)
            #else
            PhoneMembershipScreen(store: store, reason: .handoff)
                .captureSheet(store)
            #endif
        }
    }

    private var incomingTask: FTTask? {
        guard !store.hasPendingEdits(for: task.id), !store.isTaskPaused(task.id) else { return nil }
        return store.workspace?.tasks.first { $0.id == task.id }
    }

    private func refreshFromWorkspace() {
        guard !closing, let latest = incomingTask, latest != saved else { return }
        if latest.deletedAt != nil {
            if !hasChanges { close() }
            return
        }
        guard let updated = TaskEditReconciliation.refreshedDraft(draft, saved: saved, latest: latest,
                                                                 editingTime: time.hasInput) else { return }
        if !latest.isSameVersion(as: saved) {
            choosingAssistant = false
            preparedHandoff = nil
            confirmDelete = false
        }
        saved = latest
        draft = updated
        if !time.hasInput {
            let logging = time.logging
            time = TaskTimeDraft(updated)
            time.logging = logging && updated.active
        }
    }

    private func validationError(in workspace: Workspace?) -> String? {
        if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(localized: "Enter a task name.") }
        if draft.title.utf16.count > 200 { return String(localized: "Use up to 200 characters for the task name.") }
        if draft.notes.utf16.count > 10_000 { return String(localized: "Use up to 10,000 characters for task notes.") }
        if !time.valid(for: draft.status) { return String(localized: "Check the time worked and how many minutes are left.") }
        if let due = draft.dueDate, let start = draft.notBefore, due < start {
            return String(localized: "The deadline must be on or after the start date.")
        }
        if draft.blockers.count > 50 { return String(localized: "Choose up to 50 blocking tasks.") }
        if draft.blockers != saved.blockers, workspace?.wouldCreateCycle(draft) == true {
            return String(localized: "Choose a different blocking task to avoid a circular dependency.")
        }
        if draft.status == "done", workspace?.hasUnfinishedPrerequisites(for: draft) == true {
            return String(localized: "Complete the blocking tasks first.")
        }
        return nil
    }

    private var saveProblem: String? {
        if saveFailed { return store.storageError ?? String(localized: "Couldn’t save on this device. Close to retry.") }
        if store.isTaskPaused(task.id) { return String(localized: "Close task details to review the sync conflict.") }
        if store.hasPendingEdits(for: task.id) {
            if !store.syncing && (store.error != nil || !store.connected || store.blockedMutation) {
                return String(localized: "Changes are saved on this device and waiting to sync.")
            }
        } else if saved.matchingVersion(in: store.workspace) == nil {
            return String(localized: "This task changed elsewhere. Reopen it to see the latest details.")
        }
        return nil
    }

    private var currentTask: FTTask { saved.matchingVersion(in: store.workspace) ?? saved }

    private var handoffTask: FTTask? {
        guard !closing, !hasChanges,
              !store.hasPendingEdits(for: task.id), !store.isTaskPaused(task.id) else { return nil }
        return saved.matchingVersion(in: store.workspace)
    }

    @discardableResult private func saveIfNeeded() -> Bool {
        guard !closing else { return false }
        let changes = pendingChanges
        guard !changes.isEmpty || time.invalid else { saveFailed = false; return true }
        guard validationError(in: store.presentationWorkspace) == nil else { return false }
        let base = currentTask
        guard store.updateTask(base, fields: changes) else { saveFailed = true; return false }
        // The outbox is durable now. The next edit, including a reversal, must
        // be relative to this write even if the network is still catching up.
        saved = TaskEditReconciliation.applying(changes, to: base)
        if !time.changes.isEmpty {
            time = TaskTimeDraft(saved)
            draft.estimateMinutes = saved.estimateMinutes
            draft.remainingMinutes = saved.remainingMinutes
            draft.loggedMinutes = saved.loggedMinutes
            draft.splitPreference = saved.savedSplitPreference
        }
        saveFailed = false
        return true
    }

    private func performAction(_ action: (FTTask) -> Bool) {
        if saveIfNeeded() && action(currentTask) { close() }
    }

    private var sessionMinutes: Int? {
        guard let block = store.workspace?.blocks.first(where: { $0.taskId == task.id && $0.endDate > .now }) else { return nil }
        let minutes = Int(block.endDate.timeIntervalSince(block.startDate) / 60)
        return (1...FTTask.maxTaskMinutes).contains(minutes) ? minutes : nil
    }

    private func close() {
        closing = true
        dismiss()
    }

    private func requestDismiss() {
        if saveIfNeeded() { close() }
        else { confirmDiscard = true }
    }

    private func handoff(assistant: AIAssistant? = nil) {
        guard !openingHandoff, let requested = handoffTask else { return }
        handoffError = nil
        dailyHandoffLimit = false
        if assistant == nil && store.askForAssistant {
            choosingAssistant = true
            return
        }
        openingHandoff = true
        Task {
            do {
                let result = try await store.handoff(requested, assistant: assistant)
                openingHandoff = false
                // The editor stays editable while the saved task is fetched.
                guard requested.isSameVersion(as: handoffTask) else { return }
                guard let handoff = result else {
                    choosingAssistant = true
                    return
                }
                if handoff.requiresPaste {
                    try handoff.prepareForOpening()
                    preparedHandoff = handoff
                } else { openPreparedHandoff(handoff) }
            } catch {
                openingHandoff = false
                if store.isDailyHandoffLimit(error) {
                    dailyHandoffLimit = true
                    return
                }
                handoffError = error.localizedDescription
            }
        }
    }

    private func openPreparedHandoff(_ handoff: TaskHandoff) {
        guard !openingHandoff, handoffTask != nil else { return }
        openingHandoff = true
        Task {
            do {
                try handoff.prepareForOpening()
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

private struct TaskPrimaryActions: View {
    let completed: Bool
    let active: Bool
    let canComplete: Bool
    let canHandoff: Bool
    let openingHandoff: Bool
    let assistant: AIAssistant?
    @Binding var choosingAssistant: Bool
    let onComplete: () -> Void
    let onHandoff: (AIAssistant?) -> Void
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                completeButton
                handoffButton
            }

            VStack(alignment: .leading, spacing: 12) {
                completeButton
                handoffButton
            }
        }
        .controlSize(.large)
        #if os(macOS)
        .popover(isPresented: $choosingAssistant) {
            AssistantChoices { assistant in
                choosingAssistant = false
                onHandoff(assistant)
            } cancel: {
                choosingAssistant = false
            }
        }
        #endif
    }

    private var completeButton: some View {
        Button(action: onComplete) {
            Label(completed ? "Reopen task" : "Mark complete", systemImage: "checkmark.circle")
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(FollowthroughActionButtonStyle(fill: .primary.opacity(0.12), foreground: .primary))
        .disabled(!canComplete)
        .accessibilityHint(!canComplete && !completed ? "Blocked by unfinished tasks. Complete those tasks first." : "")
    }

    private var handoffButton: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { onHandoff(nil) } label: {
                HStack(spacing: 8) {
                    if openingHandoff { ProgressView().controlSize(.small) }
                    Label(openingHandoff ? "Opening…" : "Do this for me", systemImage: "sparkles")
                }
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(FollowthroughActionButtonStyle(fill: .followHandoffFill, foreground: .followHandoffLabel))
            .disabled(!active || !canHandoff || openingHandoff)
            .accessibilityIdentifier("taskHandoff")
            #if os(iOS)
            .confirmationDialog("Choose an assistant", isPresented: $choosingAssistant, titleVisibility: .visible) {
                ForEach(AIAssistant.allCases, id: \.self) { assistant in
                    // The system dialog uses a fixed row height even for wrapped labels.
                    let compactName = dynamicTypeSize.isAccessibilitySize && assistant == .geminiAIStudio
                    Button { onHandoff(assistant) } label: {
                        Text(verbatim: compactName ? "AI Studio" : assistant.displayName)
                    }
                    .accessibilityLabel(Text(verbatim: assistant.displayName))
                    .accessibilityIdentifier("chooseAssistant-\(assistant.rawValue)")
                }
                Button("Cancel", role: .cancel) {}
                    .accessibilityIdentifier("cancelAssistantChoice")
            }
            .tint(.primary)
            #endif
            if active, let assistant, !assistant.supportsBrowserDraft {
                Text("Copy task details and open \(assistant.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct TaskIdentityFields: View {
    @Binding var draft: FTTask
    let projects: [FTProject]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            EditorField(title: "Task name") {
                TextField("Task name", text: $draft.title, axis: .vertical)
                    .labelsHidden()
                    .accessibilityLabel("Task name")
                    .accessibilityIdentifier("taskTitle")
                    .font(.title3.weight(.semibold))
                    .lineLimit(1...4)
            }
            EditorField(title: "Project", nativeControl: true) {
                Picker("Project", selection: $draft.projectId) {
                    Text("No project").tag(nil as String?)
                    ForEach(projects) { Text($0.name).tag(Optional($0.id)) }
                }
                .labelsHidden()
                .accessibilityLabel("Project")
                .accessibilityIdentifier("taskProjectPicker")
            }
        }
    }
}

private struct TaskPlanningFields: View {
    @Binding var draft: FTTask
    @Binding var time: TaskTimeDraft
    let minuteFocus: FocusState<MinuteField?>.Binding
    let sessionMinutes: Int?
    let canLog: Bool
    let canFinish: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Planning").font(.headline)
            TaskTimeFields(time: $time, minuteFocus: minuteFocus, status: $draft.status, sessionMinutes: sessionMinutes,
                           canLog: canLog, canFinish: canFinish)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], spacing: 18) {
                EditorField(title: "Priority", nativeControl: true) {
                    Picker("Priority", selection: $draft.priority) {
                        ForEach(Priority.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden().accessibilityLabel("Priority")
                }
                EditorField(title: "Status", nativeControl: true) {
                    Picker("Status", selection: $draft.status) {
                        Text("Ready").tag("ready")
                        Text("Waiting").tag("waiting")
                        Text("Done").tag("done").disabled(!canFinish && draft.status != "done")
                        Text("Archived").tag("archived")
                    }.labelsHidden().accessibilityLabel("Status")
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 16)], spacing: 18) {
                OptionalDayField(title: "Deadline", value: $draft.dueDate)
                OptionalDayField(title: "Start on or after", value: $draft.notBefore)
            }
            if time.estimate >= TaskSplitPreference.minimumMinutes {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Split task into shorter calendar events if needed", isOn: Binding(
                        get: { draft.savedSplitPreference.allowsSplitting(estimate: time.estimate) },
                        set: { draft.allowsSplitting = $0 }
                    ))
                        .tint(.followSwitchOn)
                        .toggleStyle(.switch)
                        .accessibilityHint("If the whole task can't fit in one opening, Followthrough schedules parts of it where available.")
                    Text("If the whole task can't fit in one opening, Followthrough schedules parts of it where available.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(20)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct EditorField<Content: View>: View {
    let title: String
    var nativeControl = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            #if os(macOS)
            if nativeControl {
                content
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 8))
                    .tint(.primary)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                fieldContent
            }
            #else
            fieldContent
            #endif
        }
    }

    private var fieldContent: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .textFieldStyle(.plain)
            .tint(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.fieldSurface, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.08), lineWidth: 1) }
    }
}

private struct TaskTimeFields: View {
    @Binding var time: TaskTimeDraft
    let minuteFocus: FocusState<MinuteField?>.Binding
    @Binding var status: String
    let sessionMinutes: Int?
    let canLog: Bool
    let canFinish: Bool

    private var open: Bool { status != "done" && status != "archived" }
    private var exhausted: Bool { open && (time.projected ?? 1) <= 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 16) {
                EditorField(title: "Estimated total", nativeControl: true) {
                    Picker("Estimated total", selection: Binding(
                        get: { time.estimate },
                        set: { time.selectedEstimate = $0; time.left = "" }
                    )) {
                        ForEach(FTTask.durationOptions([time.savedEstimate, time.selectedEstimate, time.estimate]), id: \.self) { minutes in
                            Text(FTTask.duration(minutes)).tag(minutes)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .accessibilityLabel("Estimated total")
                }
                if canLog {
                    Button {
                        time.logging.toggle()
                        time.worked = ""
                        time.left = ""
                    } label: {
                        if time.logging { Text("Cancel log") } else { Text("Log work") }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .tint(.primary)
                }
            }
            if time.logging {
                MinutesField(title: "Minutes worked", placeholder: "Enter minutes", text: $time.worked, minuteFocus: minuteFocus, field: .worked)
                if let sessionMinutes {
                    Button("Use \(FTTask.duration(sessionMinutes)) session") {
                        time.worked = String(sessionMinutes)
                    }
                    .buttonStyle(.bordered)
                    .tint(.primary)
                }
            }
            if time.projected == nil {
                Text("Previously \(FTTask.duration(time.savedEstimate)) total and \(FTTask.duration(time.savedRemaining)) left. Confirm how much time is left for the new total.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if time.logging || exhausted || time.projected == nil || !time.left.isEmpty {
                MinutesField(title: exhausted ? "How much longer? (minutes)" : "Minutes left",
                             placeholder: (time.projected ?? 0) > 0 ? "Automatic (\(time.projected ?? 0))" : "Enter minutes",
                             text: $time.left, minuteFocus: minuteFocus, field: .left)
            }
            if time.invalid {
                Text("Use whole minutes from 1 to \(FTTask.maxTaskMinutes) and keep the total within this range.")
                    .font(.callout).foregroundStyle(.red)
            } else if exhausted && (time.remaining ?? 0) <= 0 {
                Text("All estimated time is used. Enter more time or finish the task.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Complete task") { status = "done" }
                    .buttonStyle(.bordered).disabled(!canFinish)
            } else if time.logged > 0 || time.unconfirmed || time.estimate != time.savedEstimate {
                HStack(spacing: 4) {
                    if time.logged > 0 { Text("\(FTTask.duration(time.logged)) logged") }
                    if let remaining = time.remaining, open {
                        if time.logged > 0 { Text("·") }
                        Text("\(FTTask.duration(remaining)) left")
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct MinutesField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    let minuteFocus: FocusState<MinuteField?>.Binding
    let field: MinuteField

    var body: some View {
        EditorField(title: title) {
            TextField(placeholder, text: $text)
                .focused(minuteFocus, equals: field)
                .labelsHidden()
                .accessibilityLabel(title)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
        }
    }
}

private struct TaskNotesField: View {
    @Binding var notes: String
    var body: some View {
        EditorField(title: "Task notes") {
            TextField("Add a note…", text: $notes, axis: .vertical)
                .labelsHidden()
                .accessibilityLabel("Task notes")
                .accessibilityIdentifier("taskNotes")
                .lineLimit(3...12)
        }
    }
}

private struct SuggestedStepsSection: View {
    @Binding var steps: [FTStep]
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Suggested steps").font(.headline)
                Spacer()
                Text("\(steps.filter(\.done).count)/\(steps.count)").foregroundStyle(.secondary)
            }
            ForEach($steps) { $step in
                Toggle(step.title, isOn: $step.done).toggleStyle(.completedChecklist)
            }
        }
    }
}

private struct TaskSecondaryActions: View {
    let onPostpone: () -> Void
    let onNextWeek: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Task actions").font(.headline)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    Button("Postpone 1 day", action: onPostpone)
                    Button("Push to next week", action: onNextWeek)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Button("Postpone 1 day", action: onPostpone)
                    Button("Push to next week", action: onNextWeek)
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: 8))
            .tint(.primary)
            .controlSize(.large)
        }
    }

}

private struct TaskPrerequisitesSection: View {
    let groups: [TaskPrerequisiteGroup]
    @Binding var blockers: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Blocked by").font(.headline)
            Text("Tasks selected here must be completed first before this current task gets scheduled on your calendar.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(groups) { group in
                        TaskPrerequisiteProjectGroup(group: group, blockers: $blockers)
                    }
                }.padding(16)
            }
            .frame(maxHeight: 220)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityIdentifier("taskPrerequisites")
        }
    }
}

private struct TaskPrerequisiteProjectGroup: View {
    let group: TaskPrerequisiteGroup
    @Binding var blockers: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "folder.fill").accessibilityHidden(true)
                if let project = group.project { Text(project.name) }
                else { Text("No project") }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(group.project.map { Color(hex: $0.color) } ?? Color.secondary)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("prerequisiteProject_" + (group.project?.id ?? "unassigned"))
            if group.tasks.isEmpty {
                Text(group.project == nil ? "No other open tasks without a project." : "No other open tasks in this project.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.top, 6)
            } else {
                ForEach(group.tasks) { candidate in
                    Toggle(candidate.title, isOn: $blockers[prerequisite: candidate.id])
                        .toggleStyle(.checklist)
                        .frame(minHeight: 44, alignment: .leading)
                        .accessibilityIdentifier("prerequisiteTask_" + candidate.id)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TaskOriginalInput: View {
    let source: String
    let createdAt: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Original input").font(.headline)
                if let date = Date.iso(createdAt) {
                    Text("Created \(date, format: .dateTime.year().month().day())")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(source.isEmpty ? "No original input" : source)
                .textSelection(.enabled)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color.card, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct OptionalDayField: View {
    let title: String
    @Binding var value: String?
    var body: some View {
        EditorField(title: title, nativeControl: true) {
            HStack {
                if value == nil {
                    Button("Set date") { value = formatted(.now) }
                        .buttonStyle(.plain).foregroundStyle(.primary)
                    Spacer()
                    #if !os(macOS)
                    Image(systemName: "calendar").foregroundStyle(.secondary)
                    #endif
                } else {
                    DatePicker(title, selection: Binding(get: { parsed }, set: { value = formatted($0) }), displayedComponents: .date)
                        .labelsHidden().accessibilityLabel(title)
                        #if os(macOS)
                        .fixedSize()
                        #endif
                    #if !os(macOS)
                    Spacer(minLength: 4)
                    #endif
                    Button { value = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear \(title)")
                        #if os(macOS)
                        .padding(.leading, 8)
                        #endif
                    #if os(macOS)
                    Spacer(minLength: 0)
                    #endif
                }
            }
            .frame(minHeight: 20)
        }
    }
    private var parsed: Date { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.date(from: value ?? "") ?? .now }
    private func formatted(_ date: Date) -> String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.string(from: date) }
}

struct ChecklistStyle: ToggleStyle {
    var strikeWhenChecked = false
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(configuration.isOn ? Color.followActionLabel : Color.followSupporting, Color.followActionFill).font(.title3)
                configuration.label
                    .foregroundStyle(configuration.isOn && strikeWhenChecked ? Color.secondary : Color.primary)
                    .strikethrough(configuration.isOn && strikeWhenChecked)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
        .accessibilityValue(configuration.isOn ? "Checked" : "Unchecked")
    }
}
extension ToggleStyle where Self == ChecklistStyle {
    static var checklist: ChecklistStyle { ChecklistStyle() }
    static var completedChecklist: ChecklistStyle { ChecklistStyle(strikeWhenChecked: true) }
}


private struct TaskHandoffInstructions: ViewModifier {
    let store: WorkspaceStore
    @Binding var handoff: TaskHandoff?
    let onOpen: (TaskHandoff) -> Void

    func body(content: Content) -> some View {
        #if os(iOS)
        content.sheet(isPresented: Binding(
            get: { handoff != nil },
            set: { if !$0 { handoff = nil } }
        )) {
            if let prepared = handoff {
                TaskHandoffConfirmation(prepared: prepared) {
                    handoff = nil
                } onOpen: {
                    handoff = nil
                    onOpen(prepared)
                }
                .captureSheet(store)
            }
        }
        #else
        content.alert("Task details copied", isPresented: Binding(
            get: { handoff != nil },
            set: { if !$0 { handoff = nil } }
        ), presenting: handoff) { prepared in
            Button("Open \(prepared.assistant.displayName)") { onOpen(prepared) }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: { prepared in
            Text(prepared.pasteInstructions)
        }
        #endif
    }
}

#if os(iOS)
private struct TaskHandoffConfirmation: View {
    let prepared: TaskHandoff
    let onCancel: () -> Void
    let onOpen: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Task details copied")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(prepared.pasteInstructions)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { cancelButton; openButton }
                    VStack(spacing: 12) { openButton; cancelButton }
                }
            }
            .padding(24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.card)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(320), .large])
        .presentationDragIndicator(.visible)
    }

    private var cancelButton: some View {
        Button(role: .cancel, action: onCancel) {
            Text("Cancel")
                .font(.body.weight(.semibold))
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(FollowthroughActionButtonStyle(fill: .primary.opacity(0.1), foreground: .primary))
        .accessibilityIdentifier("handoffCancel")
    }

    private var openButton: some View {
        Button(action: onOpen) {
            Text("Open \(prepared.assistant.displayName)")
                .font(.body.weight(.semibold))
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(FollowthroughActionButtonStyle(fill: .followHandoffFill, foreground: .followHandoffLabel))
        .accessibilityIdentifier("handoffOpen")
    }
}
#endif

#if os(macOS)
struct AssistantChoices: View {
    let select: (AIAssistant) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Which AI assistant would you like to use?")
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            ForEach(AIAssistant.allCases, id: \.self) { assistant in
                Button { select(assistant) } label: {
                    Text(verbatim: assistant.displayName).frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("chooseAssistant-\(assistant.rawValue)")
            }
            Divider()
            Button(role: .cancel, action: cancel) {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("cancelAssistantChoice")
            .keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.bordered)
        .tint(.primary)
        .padding()
        .frame(width: 270)
    }
}
#endif

extension View {
    func taskHandoffInstructions(store: WorkspaceStore, handoff: Binding<TaskHandoff?>, onOpen: @escaping (TaskHandoff) -> Void) -> some View {
        modifier(TaskHandoffInstructions(store: store, handoff: handoff, onOpen: onOpen))
    }
}
