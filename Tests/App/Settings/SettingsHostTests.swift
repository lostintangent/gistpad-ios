import Screens
import Store
import SwiftUI
import Testing
import UIKit

@testable import GistPad

@Suite(.serialized, .timeLimit(.minutes(1)))
struct SettingsHostTests {
    @Test func settingsPersistAutosaveAndKeepFrontMatterHiddenByDefault() async throws {
        let (saves, save) = AsyncStream<(BooleanPreference, Bool)>.makeStream()
        let host = try SettingsHost(
            SettingsPreferenceFixture(preferences: .init(metadata: [:])) { save.yield(($0, $1)) })
        defer { host.close() }
        // The Writing section lists Autosave, Check Spelling and Show Front Matter in order.
        let switches = host.switches
        try #require(switches.count >= 3)
        let autosave = switches[0]
        let frontMatter = switches[2]
        #expect(autosave.isOn)
        #expect(!frontMatter.isOn)
        var saved = saves.makeAsyncIterator()
        for (toggle, preference) in [(autosave, BooleanPreference.isAutoSaveEnabled), (frontMatter, .showFrontmatter)] {
            let value = !toggle.isOn
            toggle.setOn(value, animated: false)
            toggle.sendActions(for: .valueChanged)
            let last = await saved.next()
            host.window.layoutIfNeeded()
            #expect(last?.0 == preference)
            #expect(last?.1 == value)
            #expect(toggle.isOn == value)
        }
    }

    private struct SettingsPreferenceFixture: View {
        @State var preferences: GistPadPreferences
        let saved: @MainActor (BooleanPreference, Bool) -> Void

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

private final class SettingsHost {
    let window: UIWindow
    private let previous: UIWindow?

    init(_ root: some View) throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.windows.first(where: \.isKeyWindow)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    var switches: [UISwitch] {
        descendants(window).compactMap { $0 as? UISwitch }
            .sorted { $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY }
    }

    func close() {
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKeyAndVisible()
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }
}
