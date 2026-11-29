import SwiftUI
import Testing
import UIKit
import WebKit
import Preview

@Suite("HTML preview", .timeLimit(.minutes(1)))
struct HTMLPreviewTests {
    @Test("A page runs no script and submits no form, and its links scroll it or go to openURL")
    func sandboxedPage() async throws {
        let opened = OpenedLinks()
        let controller = UIHostingController(rootView: HTMLPreviewView(html: """
            <h1>Static</h1>
            <script>document.querySelector("h1").textContent = "Ran"</script>
            <form action="https://example.com/form"><button>Send</button></form>
            <a id="down" href="#end">Down</a>
            <a id="out" href="https://example.com/link">Out</a>
            <p id="end" style="margin-top: 3000px">End</p>
            """).environment(\.openURL, OpenURLAction { url in
                opened.urls.append(url)
                return .handled
            }))
        let window = try TestWindow(size: CGSize(width: 402, height: 874))
        window.show(controller)
        defer { window.close() }
        controller.view.layoutIfNeeded()
        let webView = try #require(controller.view.descendants(of: WKWebView.self).first)
        // The preview loads its page once it appears.
        await until(webView.scrollView, \.contentSize) { $0.height > 3_000 }
        func evaluate(_ script: String) async throws -> Any? {
            try await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        }

        #expect(try await evaluate(#"return document.querySelector("h1").textContent;"#) as? String == "Static")
        let blocked = try await evaluate("""
            const blocked = new Promise(resolve => document.addEventListener(
                "securitypolicyviolation", event => resolve(event.violatedDirective), { once: true }));
            document.querySelector("form").requestSubmit();
            return await blocked;
            """) as? String
        #expect(blocked == "form-action")

        _ = try await evaluate(#"document.getElementById("down").click();"#)
        await until(webView.scrollView, \.contentOffset) { $0.y > 2_000 }
        _ = try await evaluate(#"document.getElementById("out").click();"#)
        await until { !opened.urls.isEmpty }
        #expect(opened.urls == [URL(string: "https://example.com/link")!])
        #expect(webView.url?.absoluteString == "about:blank#end")
    }
}

@Observable
private final class OpenedLinks {
    var urls: [URL] = []
}
