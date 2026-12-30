// Created by Cory McCabe
#if os(iOS)
import AppIntents
import SwiftUI
import UIKit

struct QuickCaptureSettings: View {
    var body: some View {
        Section {
            NavigationLink {
                QuickCaptureGuide()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "square.and.pencil")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.followMint)
                        .frame(width: 32, height: 32)
                        .background(Color.followNavy, in: .rect(cornerRadius: 9))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Quick Capture").font(.headline).foregroundStyle(Color.primary)
                        if UIDevice.current.userInterfaceIdiom == .phone {
                            Text("Control Center, Lock Screen and Back Tap")
                        } else {
                            Text("Control Center and Lock Screen")
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("quickCaptureSettings")
        }
    }
}

private enum CaptureSource: String, CaseIterable {
    case controlCenter, lockScreen, backTap

    var title: LocalizedStringResource {
        switch self {
        case .controlCenter: "Control Center"
        case .lockScreen: "Lock Screen"
        case .backTap: "Back Tap"
        }
    }

    var tagline: LocalizedStringResource {
        switch self {
        case .controlCenter: "Type a task without leaving your app."
        case .lockScreen: "Capture a task right from your Lock Screen."
        case .backTap: "Tap the back of your iPhone to start typing."
        }
    }

    var steps: [GuideStep] {
        switch self {
        case .controlCenter:
            [
                GuideStep(.addControl, "Add a control",
                          "Swipe down from the top right. Tap +, then Add a Control.",
                          "Open Control Center by swiping down from the top-right corner. Tap + at the top left, then Add a Control at the bottom."),
                GuideStep(.runShortcut, "Pick Run Shortcut",
                          "Search for “Shortcut” and tap the stacked shapes under Shortcuts.",
                          "Search for “Shortcut”. In the Shortcuts section, tap Run Shortcut with the stacked shapes icon."),
                GuideStep(.choose, "Set the shortcut",
                          "Tap Choose, then Followthrough → Capture task.",
                          "Tap Choose. Find Followthrough in the app list and select Capture task. Tap outside the card to finish editing."),
                GuideStep(.prompt, "Try it from another app",
                          "Your current app stays open.",
                          "Open Control Center and tap Capture task. Type or dictate a task and tap Done. To try it without saving, tap Cancel.")
            ]
        case .lockScreen:
            [
                GuideStep(.emptySlot, "Customize the Lock Screen",
                          "Touch and hold, then tap Customize. Tap − on a bottom control, then +.",
                          "Touch and hold your Lock Screen and tap Customize. Unlock if asked. Tap − on the bottom control you want to replace, then tap + in the empty slot."),
                GuideStep(.lockShortcut, "Pick Run Shortcut",
                          "Look for the stacked shapes icon or search for “Shortcut”.",
                          "Tap Run Shortcut with the stacked shapes icon. If you don’t see it, enter “Shortcut” in Search Controls."),
                GuideStep(.lockChoose, "Set the shortcut",
                          "Choose → Followthrough → Capture task. Tap Done.",
                          "Tap Choose, then Followthrough, then Capture task. Tap outside the card and tap Done to save your Lock Screen."),
                GuideStep(.lockPrompt, "Try it from the Lock Screen",
                          "Unlock if asked.",
                          "Press and hold your new control. Unlock if asked, then type or dictate a task and tap Done. Tap Cancel to try it without saving.")
            ]
        case .backTap:
            [
                GuideStep(.saveShortcut, "Add the shortcut",
                          "Confirm Add Shortcut, then come back here.",
                          "Confirm Add Shortcut in Shortcuts, then return here. If you already have a capture shortcut, tap Next."),
                GuideStep(.touchSettings, "Find Back Tap",
                          "Open iPhone Settings → Accessibility → Touch → Back Tap.",
                          "In your iPhone’s Settings app, open Accessibility, then Touch. Scroll down and tap Back Tap."),
                GuideStep(.gesture, "Choose a gesture",
                          "Choose Double Tap or Triple Tap, then select your capture shortcut.",
                          "Tap Double Tap or Triple Tap. Under Shortcuts, select your capture shortcut. Look for “Followthrough Quick Capture” or “Capture a task in Followthrough”."),
                GuideStep(.prompt, "Try Back Tap",
                          "Keep your current app open.",
                          "While using another app, tap the back of your iPhone two or three times. If asked, tap Allow to run the Followthrough action. Type or dictate a task and tap Done, or tap Cancel to try it without saving.")
            ]
        }
    }
}

private struct GuideStep: Identifiable {
    let id: GuideIllustration
    let title: LocalizedStringResource
    let summary: LocalizedStringResource
    let instructions: LocalizedStringResource

    init(_ id: GuideIllustration, _ title: LocalizedStringResource, _ summary: LocalizedStringResource,
         _ instructions: LocalizedStringResource) {
        self.id = id
        self.title = title
        self.summary = summary
        self.instructions = instructions
    }
}

private struct QuickCaptureGuide: View {
    @State private var source = CaptureSource.controlCenter
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let steps = source.steps
        ScrollView {
            VStack(spacing: 18) {
                let picker = Picker("Capture from", selection: $source) {
                    ForEach(CaptureSource.allCases, id: \.self) { item in
                        if item != .backTap || UIDevice.current.userInterfaceIdiom == .phone {
                            Text(item.title).tag(item)
                        }
                    }
                }
                .accessibilityIdentifier("quickCaptureSource")
                if typeSize.isAccessibilitySize {
                    picker.pickerStyle(.menu)
                } else {
                    picker.pickerStyle(.segmented)
                }

                NavigationLink {
                    GuideWalkthrough(source: source, step: steps.count - 1)
                } label: {
                    CapturePromptPreview()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Preview the typing prompt")
                .accessibilityIdentifier("quickCapturePreview")

                Text(source.tagline)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if source == .backTap {
                    CaptureShortcutSetup()
                }

                VStack(spacing: 0) {
                    ForEach(Array(steps.dropLast().enumerated()), id: \.element.id) { number, step in
                        if number > 0 { Divider().padding(.leading, 56) }
                        NavigationLink {
                            GuideWalkthrough(source: source, step: number)
                        } label: {
                            GuideRow(step: step, number: number + 1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("quickCaptureStep\(number + 1)")
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
            }
            .frame(maxWidth: 520)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Quick Capture")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private enum CaptureShortcut {
    static let name = "Followthrough Quick Capture"
    static var editor: URL? {
        var url = URLComponents()
        url.scheme = "shortcuts"
        url.host = "open-shortcut"
        url.queryItems = [URLQueryItem(name: "name", value: name)]
        return url.url
    }
}

private struct AddCaptureShortcutButton: View {
    @State private var showError = false

    var body: some View {
        Button(action: openShortcut) {
            Label("Add Capture Task Shortcut", systemImage: "plus")
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(Color.followPrimaryFill)
        .foregroundStyle(Color.followPrimaryText)
        .accessibilityIdentifier("addCaptureShortcut")
        .alert("Couldn’t open the shortcut", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Make sure Apple’s Shortcuts app is installed and try again. You can also create a shortcut with Followthrough’s Capture a task action and leave the text blank.")
        }
    }

    private func openShortcut() {
        guard let data = NSDataAsset(name: "QuickCaptureShortcut")?.data else {
            showError = true
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(CaptureShortcut.name)
            .appendingPathExtension("shortcut")
        do {
            try data.write(to: url, options: .atomic)
            // SwiftUI's OpenURLAction rejects local files. Let iOS open the
            // signed document in Shortcuts so the user can review it first.
            UIApplication.shared.open(url) { opened in
                if !opened { showError = true }
            }
        } catch {
            showError = true
        }
    }
}

private struct CaptureShortcutSetup: View {
    var body: some View {
        VStack(spacing: 6) {
            AddCaptureShortcutButton()
            NavigationLink {
                CaptureShortcutIconGuide()
            } label: {
                HStack(spacing: 8) {
                    Image(.followthroughMark)
                        .foregroundStyle(Color.followMint)
                        .frame(width: 24, height: 24)
                        .background(Color.followNavy, in: .rect(cornerRadius: 6))
                        .accessibilityHidden(true)
                    Text("Use the Followthrough logo")
                    Image(systemName: "chevron.forward")
                        .font(.caption.bold())
                        .accessibilityHidden(true)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.followAccent)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("captureShortcutLogoOptions")
        }
    }
}

private struct CaptureShortcutIconGuide: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GuideArtwork(illustration: .shortcutLogo)
                if let editor = CaptureShortcut.editor {
                    Text("Keep the teal tile")
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Already added **Followthrough Quick Capture**? Open it below. Tap **Edit** if shown, then tap the runner beside the name. Choose **Followthrough** under **Apps**.")
                        .foregroundStyle(.secondary)
                    Link(destination: editor) {
                        Label("Edit Installed Shortcut", systemImage: "arrow.up.forward")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .tint(Color.followPrimaryFill)
                    .foregroundStyle(Color.followPrimaryText)
                    .accessibilityIdentifier("editCaptureShortcutIcon")
                    Divider()
                }
                Text("Start with the logo")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Open Shortcuts below. Touch and hold **Capture task**, then tap **New Shortcut**. Shortcuts adds the logo and picks the tile color.")
                    .foregroundStyle(.secondary)
                ShortcutsLink()
                    .accessibilityIdentifier("nativeCaptureLink")
                    .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Shortcut Icon")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct GuideRow: View {
    let step: GuideStep
    let number: Int

    var body: some View {
        HStack(spacing: 12) {
            Text(number, format: .number)
                .font(.subheadline.bold())
                .foregroundStyle(Color.followAccent)
                .frame(minWidth: 30, minHeight: 30)
                .background(Color.followSettingsAccent.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(step.title).font(.body.weight(.semibold))
                Text(step.summary).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.forward")
                .font(.footnote.bold())
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(14)
        .contentShape(Rectangle())
    }
}

private struct GuideWalkthrough: View {
    let source: CaptureSource
    @State var step: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let steps = source.steps
        let last = step == steps.count - 1
        TabView(selection: $step) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, item in
                GuideStepPage(item: item, number: index + 1, count: steps.count)
                    .tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 12) {
                if step > 0 {
                    Button("Back") { move(to: step - 1) }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("quickCapturePrevious")
                }
                Button {
                    if last { dismiss() } else { move(to: step + 1) }
                } label: {
                    HStack {
                        if last {
                            Text("Done")
                        } else {
                            Text("Next")
                            Image(systemName: "arrow.forward")
                        }
                    }
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.followPrimaryFill)
                .foregroundStyle(Color.followPrimaryText)
                .accessibilityIdentifier("quickCaptureNext")
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .frame(maxWidth: 520)
            .padding()
            .background(.regularMaterial)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(Text(source.title))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func move(to index: Int) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            step = index
        }
    }
}

private struct GuideStepPage: View {
    let item: GuideStep
    let number: Int
    let count: Int

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GuideArtwork(illustration: item.id)
                if number == count {
                    Text(item.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                HStack {
                    Text("Step \(number) of \(count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.followAccent)
                    Spacer()
                    HStack(spacing: 5) {
                        ForEach(1...count, id: \.self) { position in
                            Capsule()
                                .fill(position == number ? Color.followAccent : Color.secondary.opacity(0.35))
                                .frame(width: position == number ? 18 : 7, height: 7)
                        }
                    }
                    .accessibilityHidden(true)
                }
                Text(item.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(item.instructions).foregroundStyle(.secondary)
                if item.id == .saveShortcut {
                    CaptureShortcutSetup()
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
    }
}
#endif
