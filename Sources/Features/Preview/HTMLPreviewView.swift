#if os(iOS)
import SwiftUI
import WebKit

/// An HTML document, sandboxed the way gistpad.dev shows one: its scripts run in an opaque origin
/// with no persistent storage, popups or dialogs, its forms don't submit, a fragment link scrolls
/// the page and a web or mail link opens through `openURL`.
public struct HTMLPreviewView: View {
    private let html: String
    @State private var links: Links
    @State private var page: WebPage
    @Environment(\.openURL) private var openURL

    public init(html: String) {
        self.html = html
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = .nonPersistent()
        let links = Links()
        _links = State(initialValue: links)
        _page = State(initialValue: WebPage(configuration: configuration, navigationDecider: links))
    }

    public var body: some View {
        WebView(page)
            .webViewLinkPreviews(.disabled)
            .webViewBackForwardNavigationGestures(.disabled)
            // Platform gap: WebView doesn't hand this style to its scroll view, so the bar keeps a hard
            // edge over the page. Remove this comment once the soft edge shows, as on every other pane.
            .scrollEdgeEffectStyle(.soft, for: .all)
            .task(id: html) {
                links.openURL = openURL
                // Forms can't submit, as in the web's sandbox. An author's viewport replaces this one and
                // their own policy can only narrow it. The page is about:blank, so it sends no referrer.
                page.load(html: """
                    <!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">\
                    <meta http-equiv="Content-Security-Policy" content="form-action 'none'">
                    """ + html)
            }
    }
}

/// Lets the page load and follow its own fragments, hands web and mail links to `openURL`, and stops
/// everything else, such as a script navigation, a refresh, a frame or another scheme.
private final class Links: WebPage.NavigationDeciding {
    var openURL: OpenURLAction?

    func decidePolicy(
        for action: WebPage.NavigationAction, preferences: inout WebPage.NavigationPreferences
    ) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        switch action.navigationType {
        case .other where url.absoluteString == "about:blank":
            return .allow
        case .linkActivated where url.absoluteString.hasPrefix("about:blank#"):
            return .allow
        case .linkActivated where ["http", "https", "mailto"].contains(url.scheme):
            openURL?(url)
            return .cancel
        default:
            return .cancel
        }
    }
}
#endif
