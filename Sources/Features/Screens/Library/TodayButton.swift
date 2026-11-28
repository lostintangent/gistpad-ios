#if os(iOS)
import Store
import SwiftUI

struct TodayButton: View {
    let summary: DailyNote
    let action: @MainActor () -> Void

    var body: some View {
        // Filled when today has a page.
        ToolbarBadgeToggle(
            title: String(localized: "Today", bundle: .module), systemImage: "calendar",
            count: summary.progress?.remaining, isOn: summary.progress != nil, action: action)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("library-today")
    }

    private var accessibilityLabel: Text {
        let title = Text("Today", bundle: .module)
        if let count = summary.progress?.remaining {
            let status = count == 0
                ? Text("No unfinished tasks", bundle: .module)
                : Text("\(count) unfinished tasks", bundle: .module)
            return Text("\(title), \(status)", bundle: .module)
        } else {
            return title
        }
    }
}
#endif
