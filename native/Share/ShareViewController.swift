// Created by Cory McCabe
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
final class ShareViewController: NSViewController {
    override func loadView() {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let size = NSSize(width: 460, height: 480)
        let capture = ShareCaptureView(items: items, finish: { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        let host = NSHostingView(rootView: capture.frame(width: size.width, height: size.height))
        host.setFrameSize(size)
        preferredContentSize = size
        view = host
    }
}
#else
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let host = UIHostingController(rootView: ShareCaptureView(items: items, finish: { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }))
        addChild(host)
        view.addSubview(host.view)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.didMove(toParent: self)
    }
}
#endif

@MainActor @Observable final class ShareCaptureModel {
    var text = ""
    var context = ""
    var selectedProjectID: String? {
        didSet { error = nil }
    }
    var imageCount = 0
    var error: String?
    private(set) var canEditContext = false
    private(set) var suggestionsUnavailable = false
    private(set) var photoIntake: PhotoCaptureIntake?
    private(set) var projects: [FTProject] = []
    private(set) var timeZone: TimeZone = .current
    private(set) var hasAddedTasks = false
    private let directory: URL?
    private var loaded = false
    private var reading = true
    private var saved = false
    private let stagingDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var imageFiles: [URL] = []
    private struct PreparedPhotos {
        let intake: PhotoCaptureIntake
        let sharedText: String
        let hints: [String]
        let blankPhotos: Set<URL>
    }
    private var prepared: PreparedPhotos?
    struct AnalysisContext: Equatable {
        let note: String
        let projectID: String?
    }
    private var analyzedContext: AnalysisContext?
    private var dismissedTitles = Set<String>()

    init(directory: URL? = SharedStorage.extensionsAvailable ? SharedStorage.directory : nil) {
        self.directory = directory
    }

    deinit { try? FileManager.default.removeItem(at: stagingDirectory) }

    private var note: String { context.trimmingCharacters(in: .whitespacesAndNewlines) }
    var contextTooLong: Bool { note.utf16.count > 8000 }
    var analysisContext: AnalysisContext? {
        guard prepared != nil, !contextTooLong else { return nil }
        return AnalysisContext(note: note, projectID: selectedProjectID)
    }
    var loading: Bool { reading || (!contextTooLong && analyzedContext != analysisContext) }
    var drafts: [PhotoTaskDraft] {
        guard !loading, !contextTooLong else { return [] }
        return photoIntake?.drafts ?? []
    }
    var canSave: Bool {
        guard !loading && !saved else { return false }
        if imageCount > 0 { return !drafts.isEmpty }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf16.count <= 8000
    }
    var canSaveForReview: Bool {
        guard !loading, !saved, !contextTooLong, photoIntake != nil, drafts.isEmpty else { return false }
        if selectedProjectID != nil || !note.isEmpty { return true }
        #if os(macOS)
        return suggestionsUnavailable || photoIntake?.interpretation != nil
        #else
        return false
        #endif
    }

    func load(_ items: [NSExtensionItem]) async {
        guard !loaded else { return }
        loaded = true
        let providers = items.flatMap { $0.attachments ?? [] }
        imageCount = providers.count(where: PhotoTextExtractor.isImageAttachment)
        defer { reading = false }
        guard imageCount <= PhotoTextExtractor.maximumImages else {
            error = "Share up to 5 photos at a time."
            return
        }
        let identity = directory.flatMap { PhotoCaptureInbox.boundIdentity(directory: $0) }
        if imageCount > 0 {
            guard let directory, let identity else {
                error = "Open Followthrough and connect your workspace first."
                return
            }
            let workspace = PhotoSuggestionWorkspace.load(identity: identity, directory: directory)
            timeZone = workspace?.timeZone ?? .current
            projects = workspace?.projects.sorted(by: FTProject.alphabetically) ?? []
            canEditContext = true
        }
        let canUnderstandImages = imageCount > 0 && PhotoImageUnderstanding.isAvailable
        var sharedFragments = items.compactMap { $0.attributedContentText?.string }
        var photoFragments: [String] = []
        var photoHints: [String] = []
        var blankPhotos = Set<URL>()
        var warnings: [String] = []
        var photoIndex = 0
        for provider in providers {
            guard !Task.isCancelled else { return }
            if PhotoTextExtractor.isImageAttachment(provider) {
                photoIndex += 1
                do {
                    let result = try await PhotoTextExtractor.extract(from: provider, recognitionLevel: canUnderstandImages ? .fast : .accurate)
                    try Task.checkCancellation()
                    guard let data = result.imageData else { continue }
                    if imageFiles.isEmpty {
                        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
                    }
                    let file = stagingDirectory.appendingPathComponent("\(photoIndex).jpg")
                    try data.write(to: file, options: .atomic)
                    imageFiles.append(file)
                    photoHints.append(result.text)
                    if result.isVisuallyBlank { blankPhotos.insert(file) }
                    if let warning = result.warning { warnings.append("Photo \(photoIndex): \(warning)") }
                    if !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        photoFragments.append(imageCount == 1 ? result.text : "Photo \(photoIndex):\n\(result.text)")
                        if result.uncertain { warnings.append("Photo \(photoIndex): Some text may be inaccurate. Check names, numbers, and dates.") }
                    }
                } catch {
                    warnings.append("Photo \(photoIndex): \(error.localizedDescription)")
                }
            } else {
                for type in [UTType.plainText.identifier, UTType.url.identifier] where provider.hasItemConformingToTypeIdentifier(type) {
                    if let value = try? await provider.loadItem(forTypeIdentifier: type) {
                        if let text = value as? String { sharedFragments.append(text) }
                        else if let url = value as? URL, !url.isFileURL { sharedFragments.append(url.absoluteString) }
                    }
                    break
                }
            }
        }
        guard !Task.isCancelled else { return }
        var seen = Set<String>()
        let source = (sharedFragments + photoFragments).filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "\n\n")
        guard imageCount > 0, let identity else {
            text = source
            return
        }
        guard !imageFiles.isEmpty else {
            canEditContext = false
            error = warnings.first ?? "Couldn’t read the shared photos."
            return
        }
        let intake = PhotoCaptureIntake(identity: identity,
            source: PhotoCaptureIntake.source(context: "", supportingText: source),
            imageCount: imageCount, warnings: warnings, imageNames: imageFiles.map(\.lastPathComponent))
        let sharedText = PhotoCaptureIntake.source(context: "", supportingText: sharedFragments.joined(separator: "\n\n"))
        prepared = PreparedPhotos(intake: intake, sharedText: sharedText,
                                  hints: photoHints, blankPhotos: blankPhotos)
    }

    // Reuse the staged images and original OCR. The picker starts a new pass
    // immediately, while typing waits for a pause. Only the latest pass can save.
    func refreshSuggestions() async {
        guard let prepared, let input = analysisContext, input != analyzedContext, !Task.isCancelled else { return }
        let noteChanged = input.note != (analyzedContext?.note ?? "")
        analyzedContext = nil
        if noteChanged {
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
        }
        guard !Task.isCancelled, input == analysisContext else { return }
        var intake = prepared.intake
        intake.source = PhotoCaptureIntake.source(context: input.note, supportingText: intake.source)
        let hasContext = !input.note.isEmpty || !prepared.sharedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let indexes = imageFiles.indices.filter { hasContext || !prepared.blankPhotos.contains(imageFiles[$0]) }
        var unavailable = false
        if !indexes.isEmpty {
            do {
                let result = try await interpret(prepared, indexes: indexes, input: input)
                try Task.checkCancellation()
                try intake.applyImageUnderstanding(result, projects: projects)
                let excluded = Set(dismissedTitles.map(ProjectKeywords.normalized))
                intake.drafts?.removeAll { excluded.contains(ProjectKeywords.normalized($0.title)) }
                if intake.drafts?.isEmpty == true { intake.drafts = nil }
            } catch {
                unavailable = true
            }
        }
        guard !Task.isCancelled, input == analysisContext else { return }
        error = nil
        suggestionsUnavailable = unavailable
        photoIntake = intake
        analyzedContext = input
    }

    private func interpret(_ photos: PreparedPhotos, indexes: [Int], input: AnalysisContext) async throws -> PhotoUnderstandingResult {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = timeZone
        let multiplePhotos = imageFiles.count > 1
        let context = multiplePhotos ? photos.sharedText : photos.intake.source
        return try await PhotoImageUnderstanding.interpret(
            images: indexes.map { imageFiles[$0] }, context: context, projects: projects,
            localDate: formatter.string(from: .now), photoHints: multiplePhotos ? indexes.map { photos.hints[$0] } : [],
            shareNote: input.note, selectedProjectID: input.projectID, excludedTitles: dismissedTitles)
    }

    func dismiss(_ draftID: UUID) {
        if let draft = drafts.first(where: { $0.id == draftID }) { dismissedTitles.insert(draft.title) }
        photoIntake?.drafts?.removeAll { $0.id == draftID }
        error = nil
    }

    // Returns true when the share sheet can close.
    func save(_ draftID: UUID? = nil, forReview: Bool = false) -> Bool {
        if saved { return true }
        guard forReview ? canSaveForReview : canSave else { return false }
        do {
            if imageCount > 0 {
                guard var photoIntake, let directory else { return false }
                guard PhotoCaptureInbox.boundIdentity(directory: directory) == photoIntake.identity else {
                    throw PhotoCaptureError.message("Your connected workspace changed. Share the photo again for the current workspace.")
                }
                if let selectedProjectID, PhotoSuggestionWorkspace.load(identity: photoIntake.identity, directory: directory)?
                    .projects.contains(where: { $0.id == selectedProjectID }) != true {
                    throw PhotoCaptureError.message("That project is no longer available. Choose another project or Automatic.")
                }
                photoIntake.selectedProjectID = selectedProjectID
                photoIntake.drafts = forReview ? nil : drafts
                if let draftID {
                    guard let draft = drafts.first(where: { $0.id == draftID }) else { return false }
                    photoIntake.id = UUID().uuidString
                    photoIntake.drafts = [draft]
                }
                let images = try imageFiles.map { try Data(contentsOf: $0, options: .mappedIfSafe) }
                photoIntake.approvedInShareSheet = forReview ? nil : true
                try PhotoCaptureInbox.save(photoIntake, images: images, directory: directory)
                if let draftID {
                    hasAddedTasks = true
                    dismiss(draftID)
                    if !drafts.isEmpty { return false }
                }
                try? FileManager.default.removeItem(at: stagingDirectory)
            } else {
                try SharedStorage.capture(text)
            }
            saved = true
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
}

private struct PhotoSuggestionWorkspace: Decodable {
    private struct CachedWorkspace: Decodable {
        let identity: String
        let workspace: PhotoSuggestionWorkspace
    }

    let projects: [FTProject]
    let settings: FTSettings
    var timeZone: TimeZone? { TimeZone(identifier: settings.timeZone) }

    static func load(identity: String, directory: URL) -> Self? {
        let file = directory.appendingPathComponent("workspace.json")
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              let cached = try? JSONDecoder().decode(CachedWorkspace.self, from: data),
              cached.identity == identity else { return nil }
        return cached.workspace
    }
}

private extension View {
    func followShareConfirmation() -> some View {
        buttonStyle(.borderedProminent)
            .tint(.followActionFill)
            .foregroundStyle(Color.followActionLabel)
    }
}

struct ShareCaptureView: View {
    let items: [NSExtensionItem]
    let finish: () -> Void
    @State private var model = ShareCaptureModel()

    var body: some View {
        PlatformShareCaptureView(model: model, finish: finish)
            .tint(.followLink)
            .task { await model.load(items) }
            .task(id: model.analysisContext) { await model.refreshSuggestions() }
    }
}

#if os(iOS)
private struct PlatformShareCaptureView: View {
    @Bindable var model: ShareCaptureModel
    let finish: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                if model.imageCount > 0 {
                    ShareImageContent(model: model, finish: finish, onDismiss: { id in
                        model.dismiss(id)
                        if model.drafts.isEmpty { finish() }
                    })
                    if model.canSaveForReview {
                        Button {
                            if model.save(forReview: true) { finish() }
                        } label: {
                            Text("Save for Review").frame(maxWidth: .infinity)
                        }
                        .accessibilityIdentifier("shareSaveForReview")
                    }
                } else if model.loading {
                    ProgressView("Reading shared content…")
                        .accessibilityIdentifier("shareReading")
                } else {
                    Section("Your request") {
                        TextEditor(text: $model.text)
                            .frame(minHeight: 180)
                            .accessibilityLabel("Text and context")
                            .accessibilityIdentifier("shareSource")
                        Text("\(model.text.utf16.count) / 8,000 characters")
                            .font(.caption).foregroundStyle(model.text.utf16.count > 8000 ? .red : .secondary)
                    }
                    Text("Save on this device, then open Followthrough to add it to your plan.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let error = model.error { Text(error).foregroundStyle(Color.followError).accessibilityIdentifier("shareError") }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Followthrough")
            .navigationBarTitleDisplayMode(model.imageCount > 0 ? .inline : .automatic)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.hasAddedTasks ? "Close" : "Cancel", action: finish)
                        .tint(.primary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.loading && model.imageCount > 0 {
                        Button("Add") {}
                            .disabled(true)
                            .accessibilityIdentifier("shareSave")
                    } else if !model.drafts.isEmpty {
                        Button {
                            if model.save() { finish() }
                        } label: {
                            Text(model.drafts.count == 1 ? "Add" : "Add all")
                        }
                        .followShareConfirmation()
                        .disabled(!model.canSave)
                        .accessibilityIdentifier("shareSave")
                    } else if model.imageCount == 0 {
                        Button("Save") {
                            if model.save() { finish() }
                        }
                        .followShareConfirmation()
                        .disabled(!model.canSave)
                        .accessibilityIdentifier("shareSave")
                    }
                }
            }
        }
    }
}
#else
private struct PlatformShareCaptureView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isClosing = false
    let model: ShareCaptureModel
    let finish: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Followthrough")
                .font(.headline)
                .padding(16)
            Form {
                ShareImageContent(model: model, finish: finish, onDismiss: dismissDraft)
            }
            .formStyle(.grouped)
            .opacity(isClosing ? 0 : 1)
            if let error = model.error {
                Text(error)
                    .foregroundStyle(Color.followError)
                    .padding([.horizontal, .bottom], 16)
                    .accessibilityIdentifier("shareError")
            }
            Divider()
            HStack {
                Spacer()
                Button(model.hasAddedTasks ? "Close" : "Cancel", action: finish)
                    .keyboardShortcut(.cancelAction)
                if !model.drafts.isEmpty {
                    Button(model.drafts.count == 1 ? "Add" : "Add all") {
                        if model.save() { finish() }
                    }
                    .followShareConfirmation()
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSave)
                    .accessibilityIdentifier("shareSave")
                } else if model.canSaveForReview {
                    Button("Save for Review") {
                        if model.save(forReview: true) { finish() }
                    }
                    .followShareConfirmation()
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("shareSaveForReview")
                }
            }
            .padding(16)
        }
        .disabled(isClosing)
    }

    private func dismissDraft(_ id: UUID) {
        guard !isClosing, model.drafts.contains(where: { $0.id == id }) else { return }
        let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.24)
        if model.drafts.count == 1 {
            withAnimation(animation) {
                isClosing = true
            } completion: {
                finish()
            }
        } else {
            withAnimation(animation) {
                model.dismiss(id)
            }
        }
    }
}

#endif

private struct ShareImageContent: View {
    let model: ShareCaptureModel
    let finish: () -> Void
    let onDismiss: (UUID) -> Void

    var body: some View {
        if model.canEditContext {
            ShareImageContext(model: model)
        }
        if model.contextTooLong {
            Text("Shorten the context to 8,000 characters or fewer.")
                .foregroundStyle(.red)
                .accessibilityIdentifier("shareContextError")
        } else if model.loading {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Finding tasks…").foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("shareReading")
        } else if !model.drafts.isEmpty {
            SharePhotoSuggestions(drafts: model.drafts, projects: model.projects, timeZone: model.timeZone,
                somePhotosUnreadable: (model.photoIntake?.imageNames?.count ?? model.imageCount) < model.imageCount,
                onAdd: { if model.save($0) { finish() } }, onDismiss: onDismiss)
        } else if model.error == nil {
            if model.suggestionsUnavailable {
                ContentUnavailableView("Suggestions unavailable", systemImage: "photo",
                    description: model.canSaveForReview
                        ? Text("Save the image and context to review in Followthrough.")
                        : Text("Add context to save the image for review."))
                    .accessibilityIdentifier("sharePhotoUnavailable")
            } else if model.imageCount == 0 {
                ContentUnavailableView("No images to share", systemImage: "photo")
            } else {
                ContentUnavailableView("No tasks could be determined", systemImage: "photo",
                    description: Text("Try adding more context"))
            }
        }
    }
}

private struct ShareImageContext: View {
    @Bindable var model: ShareCaptureModel
    @FocusState private var editing: Bool

    var body: some View {
        Section {
            if !model.projects.isEmpty {
                Picker("Project", selection: $model.selectedProjectID) {
                    Text("Automatic").tag(String?.none)
                    ForEach(model.projects) { project in
                        Text(project.name).tag(Optional(project.id))
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("shareProject")
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Add context (optional)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Add context", text: $model.context,
                          prompt: Text("Project name, deadline, or other details…"), axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .focused($editing)
                    .accessibilityLabel("Add context (optional)")
                    .accessibilityIdentifier("shareContext")
                    // Reinterpreting the entire image after a partial save can
                    // suggest the already approved task a second time.
                    .disabled(model.hasAddedTasks)
            }
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { if !model.hasAddedTasks { editing = true } }
            #if os(iOS)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { editing = false }
                }
            }
            #endif
        }
    }
}

private struct SharePhotoSuggestions: View {
    let drafts: [PhotoTaskDraft]
    let projects: [FTProject]
    let timeZone: TimeZone
    let somePhotosUnreadable: Bool
    let onAdd: (UUID) -> Void
    let onDismiss: (UUID) -> Void

    var body: some View {
        if !drafts.isEmpty {
            Section {
                ForEach(drafts) { draft in
                    SharePhotoSuggestionRow(draft: draft, project: projects.first { $0.id == draft.projectId },
                        timeZone: timeZone, onAdd: { onAdd(draft.id) }, onDismiss: { onDismiss(draft.id) })
                    #if os(macOS)
                    .transition(.opacity)
                    #endif
                }
            } header: {
                Text("Suggested tasks")
            } footer: {
                Text("Syncs when you open Followthrough.")
            }
        }
        if somePhotosUnreadable {
            Text("Some photos couldn’t be read.").foregroundStyle(.secondary)
        }
    }
}

private struct SharePhotoSuggestionRow: View {
    let draft: PhotoTaskDraft
    let project: FTProject?
    let timeZone: TimeZone
    let onAdd: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                Text(draft.title).accessibilityIdentifier("shareSuggestedTask")
                HStack(spacing: 6) {
                    if let project {
                        Circle().fill(Color(hex: project.color)).frame(width: 8, height: 8).accessibilityHidden(true)
                        Text(project.name).accessibilityLabel(Text("Suggested project: \(project.name)"))
                    } else {
                        Text("No project suggested")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                let duration = FTTask.duration(draft.estimateMinutes)
                Group {
                    if let date = deadlineLabel {
                        Text("Est. \(duration) · Due \(date)")
                    } else {
                        Text("Est. \(duration)")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onAdd) {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.followActionLabel)
                    .frame(width: 28, height: 28)
                    .background(Color.followActionFill, in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(Text("Add \(draft.title)"))
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(Text("Dismiss \(draft.title)"))
        }
        .buttonStyle(.plain)
    }

    private var deadlineLabel: String? {
        guard let deadline = TaskDeadline(day: draft.dueDate, relativeTo: .now, timeZone: timeZone) else { return nil }
        var format = Date.FormatStyle().month(.abbreviated).day()
        if deadline.includesYear { format = format.year() }
        format.timeZone = deadline.timeZone
        return deadline.date.formatted(format)
    }
}
