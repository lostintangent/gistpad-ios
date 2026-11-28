import Screens
import Store
import SwiftUI
import Testing
import UIKit

@testable import GistPad

@Suite(.serialized, .timeLimit(.minutes(1)))
struct SettingsHostTests {
    @Test func writingTogglesSaveTheirPreferences() async throws {
        let (saves, save) = AsyncStream<(BooleanPreference, Bool)>.makeStream()
        let window = try TestWindow()
        window.show(UIHostingController(
            rootView: SettingsPreferenceFixture(preferences: .init(metadata: [:])) { save.yield(($0, $1)) }))
        defer { window.close() }
        // The Writing section lists Autosave, Check Spelling and Show Front Matter in order.
        let switches = window.descendants(of: UISwitch.self)
            .sorted { $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY }
        try #require(switches.count >= 3)
        let autosave = switches[0]
        let frontMatter = switches[2]
        var saved = saves.makeAsyncIterator()
        for (toggle, preference) in [(autosave, BooleanPreference.isAutoSaveEnabled), (frontMatter, .showFrontmatter)] {
            let value = !toggle.isOn
            toggle.setOn(value, animated: false)
            toggle.sendActions(for: .valueChanged)
            let last = await saved.next()
            window.layoutIfNeeded()
            #expect(last?.0 == preference)
            #expect(last?.1 == value)
            #expect(toggle.isOn == value)
        }
    }

    private struct SettingsPreferenceFixture: View {
        @State var preferences: GistPadPreferences
        let saved: (BooleanPreference, Bool) -> Void

        var body: some View {
            SettingsSheet(
                account: .init(id: UUID(), github: GitHubUser(id: 1, login: "octavia"), preferences: preferences),
                savePreferences: { changes in
                    guard case .setBoolean(let key, let value) = changes.first else { return }
                    preferences = .init(metadata: preferences.metadata.merging([key.rawValue: .bool(value)]) { $1 })
                    saved(key, value)
                }, connect: {}, signOut: {}
            )
        }
    }
}
