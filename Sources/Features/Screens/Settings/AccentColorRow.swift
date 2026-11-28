#if os(iOS)
import Appearance
import Store
import SwiftUI

struct AccentColorRow: View {
    let savedHex: String?
    let save: @MainActor (String) async throws -> Void
    @State private var picked: RGBColor?
    @State private var error: String?
    @Environment(\.self) private var environment

    private var saved: RGBColor { Accent(savedHex: savedHex).color }

    var body: some View {
        ColorPicker(
            String(localized: "Accent Color", bundle: .module),
            selection: Binding(
                get: { (picked ?? saved).color },
                set: { picked = RGBColor($0.resolve(in: environment)) }),
            supportsOpacity: false
        )
        .accessibilityIdentifier("settings-accent-color")
        // Platform gap: ColorPicker reports every drag step and never says when a pick settles, as
        // UIColorPickerViewController's `continuously` flag does. Remove the wait when it does.
        .task(id: picked) {
            guard let picked, picked != saved else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            do {
                try await save(picked.hex)
                error = nil
            } catch {
                self.error = Failure(error).message
            }
        }
        if let error {
            Text(verbatim: error)
                .font(.footnote)
                .foregroundStyle(.red)
                .accessibilityIdentifier("settings-accent-error")
        }
    }
}
#endif
