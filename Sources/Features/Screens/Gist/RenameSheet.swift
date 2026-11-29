#if os(iOS)
import Store
import SwiftUI

public struct RenameSheet: View {
    public enum Kind { case title, filename, addFile }

    let kind: Kind
    let save: @MainActor (String) async throws -> Void
    @State private var value: String
    @State private var isSaving = false
    @State private var error: String?
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    public init(
        kind: Kind, initialValue: String = "", save: @escaping @MainActor (String) async throws -> Void
    ) {
        self.kind = kind
        self.save = save
        _value = State(initialValue: initialValue)
    }

    private var isFilename: Bool { kind != .title }
    private var isBlank: Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var heading: String {
        switch kind {
        case .title: String(localized: "Rename Gist", bundle: .module)
        case .filename: String(localized: "Rename File", bundle: .module)
        case .addFile: String(localized: "Add File", bundle: .module)
        }
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        isFilename
                            ? String(localized: "Filename", bundle: .module)
                            : String(localized: "Name", bundle: .module),
                        text: $value)
                        .textInputAutocapitalization(isFilename ? .never : .sentences)
                        .autocorrectionDisabled(isFilename)
                        .focused($isFocused)
                        .submitLabel(.done)
                        .onSubmit(commit)
                } footer: {
                    if isFilename { Text("Use a Markdown filename ending in .md.", bundle: .module) }
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.primary)
                    }
                }
            }
            .navigationTitle(heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(role: .confirm, action: commit)
                            .disabled(isBlank)
                    }
                }
            }
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .task { isFocused = true }
        }
    }

    private func commit() {
        guard !isSaving, !isBlank else { return }
        isSaving = true
        Task.immediate {
            defer { isSaving = false }
            do {
                try await save(value)
                dismiss()
            } catch {
                self.error = Failure(error).message
            }
        }
    }
}
#endif
