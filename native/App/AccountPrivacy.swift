// Created by Cory McCabe
import SwiftUI

struct DeletionTarget: Identifiable { let id: String }

struct DeleteAccountScreen: View {
    let store: WorkspaceStore
    let account: String
    @Environment(\.dismiss) private var dismiss
    @State private var confirmation = ""
    @State private var deleting = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "trash").font(.largeTitle).foregroundStyle(Color.followError)
                    .accessibilityHidden(true)
                Text("Delete your account?").font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text("This permanently deletes your Followthrough account, tasks, projects, settings and connections across devices. You can’t undo this.")
                if !store.pending.isEmpty || !store.photoCaptures.isEmpty {
                    Text("You’ll also lose unsynced changes and shared drafts on this device.")
                        .foregroundStyle(Color.followError)
                }
                Text("Deletion won’t cancel a subscription with Apple. Cancel it separately to stop future charges. You’ll lose access to purchases linked to this account, including Lifetime.")
                    .font(.callout).foregroundStyle(.secondary)
                Link("Manage Apple subscriptions", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
                    .tint(.followLink)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Type DELETE to confirm").font(.headline)
                    TextField("DELETE", text: $confirmation)
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        #endif
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("deleteConfirmation")
                }
                if let error { Text(error).foregroundStyle(Color.followError) }
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if deleting { ProgressView() }
                    Button("Delete Account", role: .destructive) { submit() }
                        .buttonStyle(.borderedProminent).tint(.red)
                        .disabled(confirmation != "DELETE" || store.liveWorkspaceID != account || store.purchases.busy)
                        .accessibilityIdentifier("confirmDeleteAccount")
                }.controlSize(.large)
            }
            .frame(maxWidth: 490, alignment: .leading)
            .padding(26)
            .frame(maxWidth: .infinity)
            .disabled(deleting)
        }
        .interactiveDismissDisabled(deleting)
        #if os(macOS)
        .frame(width: 470, height: 510)
        #endif
    }

    private func submit() {
        guard !deleting, confirmation == "DELETE" else { return }
        deleting = true
        error = nil
        Task {
            defer { deleting = false }
            do {
                _ = try await store.deleteAccount(for: account, confirmation: confirmation)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
