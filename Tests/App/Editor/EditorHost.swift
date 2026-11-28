@testable import Editor
import SwiftUI
import UIKit

/// Shows `editor`'s text view in a test window, focused unless `focused` is false.
func host(_ editor: MarkdownEditor, focused: Bool = true) throws -> TestWindow {
    let controller = UIViewController()
    editor.textView.frame = controller.view.bounds
    editor.textView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    controller.view.addSubview(editor.textView)
    let window = try TestWindow(size: phone)
    window.show(controller)
    if focused { editor.textView.becomeFirstResponder() }
    return window
}

/// Shows `editor` in its `MarkdownEditorView`, with the keyboard bar, focused in a test window.
func hostEditor(
    _ editor: MarkdownEditor, title: String? = nil, intelligence: (() -> Void)? = nil
) throws -> TestWindow {
    let window = try TestWindow(size: phone)
    window.show(UIHostingController(
        rootView: MarkdownEditorView(editor: editor, title: title, intelligence: intelligence)))
    editor.textView.becomeFirstResponder()
    return window
}

/// A phone-sized window lays out the same in either of the Duo's postures.
private let phone = CGSize(width: 390, height: 844)
