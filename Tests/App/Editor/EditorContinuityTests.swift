@testable import Editor
import Markdown
import Testing
import UIKit

@Suite(.serialized, .timeLimit(.minutes(1)))
struct EditorContinuityTests {
    @Test func sameTextViewSelectionAndUndoSurviveRepeatedResize() throws {
        let source = Self.longNote
        let session = MarkdownEditor(text: source)
        let window = try host(session)
        defer { window.close() }
        session.textView.selectedRange = NSRange(location: 8, length: 0)
        session.textView.undoManager?.beginUndoGrouping()
        session.textView.insertText("📝日本語")
        session.textView.undoManager?.endUndoGrouping()
        let edited = session.textView.text
        let selection = session.textView.selectedRange
        for width in [952.0, 402.0, 800.0, 360.0, 952.0] {
            session.textView.frame.size.width = width
            session.textView.layoutIfNeeded()
            session.highlight()
            #expect(session.textView.text == edited)
            #expect(session.textView.selectedRange == selection)
        }
        session.textView.undoManager?.undo()
        #expect(session.textView.text == source)
    }

    @Test func programmaticMarkedTextSurvivesResizeWithoutHighlighting() throws {
        let session = MarkdownEditor(text: "日本語のノート\n👨‍👩‍👧‍👦")
        let window = try host(session)
        defer { window.close() }
        session.textView.selectedRange = NSRange(location: 0, length: 0)
        session.textView.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0))
        #expect(session.textView.markedTextRange != nil)
        let composing = session.textView.text
        for width in [952.0, 402.0, 952.0] {
            session.textView.frame.size.width = width
            session.textView.layoutIfNeeded()
            session.highlight()
            #expect(session.textView.text == composing)
            #expect(session.textView.markedTextRange != nil)
        }
        session.textView.unmarkText()
        session.highlight()
        #expect(session.textView.text == composing)
    }

    @Test func validatedMutationIsUndoableAndRejectsStaleOrComposingEdits() throws {
        let source = "- [ ] Duplicate\n- [ ] Duplicate"
        let session = MarkdownEditor(text: source)
        let window = try host(session)
        defer { window.close() }
        let edit = session.document.edit(
            replacing: (source as NSString).range(of: "[ ]", options: .backwards), with: "[x]")
        try session.apply(edit)
        #expect(session.document.text == "- [ ] Duplicate\n- [x] Duplicate")
        #expect(throws: MarkdownEditor.Failure.changed) {
            try session.apply(edit)
        }
        session.textView.undoManager?.undo()
        #expect(session.textView.text == source)
        session.textView.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
        #expect(throws: MarkdownEditor.Failure.unsettled) {
            try session.apply(edit)
        }
    }

    @Test func previewMutationDoesNotNeedKeyboardAndPreservesSelection() throws {
        let source = "👨‍👩‍👧‍👦\n- [ ] Duplicate\n- [ ] Duplicate\n日本語"
        let session = MarkdownEditor(text: source)
        let window = try host(session, focused: false)
        defer { window.close() }
        session.textView.selectedRange = NSRange(location: 0, length: 0)
        try session.apply(
            session.document.edit(replacing: (source as NSString).range(of: "[ ]", options: .backwards), with: "[x]"))
        #expect(!session.textView.isFirstResponder)
        #expect(session.textView.selectedRange == NSRange(location: 0, length: 0))
        #expect(session.textView.undoManager?.canUndo == true)
        session.textView.undoManager?.undo()
        #expect(session.textView.text == source)
    }

    @Test func reloadShowsNewerTextOutsideUndoAndOnEdit() throws {
        let session = MarkdownEditor(text: "Old")
        let window = try host(session, focused: false)
        defer { window.close() }
        var edits = 0
        session.onEdit = { _, _ in edits += 1 }
        session.reload("Newer")
        #expect(session.textView.text == "Newer")
        #expect(edits == 0)
        #expect(session.textView.undoManager?.canUndo != true)
    }

    @Test func readingAnchorSurvivesReflow() throws {
        let source = Self.longNote
        let session = MarkdownEditor(text: source)
        let window = try host(session, focused: false)
        defer { window.close() }
        let view = session.textView
        let manager = try #require(view.textLayoutManager)
        manager.ensureLayout(for: try #require(manager.textContentManager?.documentRange))
        view.scrollRangeToVisible(NSRange(location: source.utf16.count / 2, length: 0))
        view.layoutIfNeeded()
        try #require(
            view.contentOffset.y > 0,
            "The reading-anchor fixture must scroll to its middle source range before measuring.")
        view.layoutIfNeeded()
        let point = CGPoint(
            x: view.textContainerInset.left,
            y: view.contentOffset.y + view.adjustedContentInset.top + 1)
        let position = try #require(view.closestPosition(to: point))
        let offset = view.offset(from: view.beginningOfDocument, to: position)
        try #require(offset > 0)
        let originalY = view.caretRect(for: position).minY - view.contentOffset.y
        let selection = view.selectedRange
        for width in [900.0, 360.0, 700.0, 402.0] {
            view.frame.size.width = width
            view.layoutIfNeeded()
            session.highlight()
            let restored = try #require(view.position(from: view.beginningOfDocument, offset: offset))
            let caret = view.caretRect(for: restored)
            let nextLine = try #require(view.position(from: restored, in: .down, offset: 1))
            let lineHeight = view.caretRect(for: nextLine).minY - caret.minY
            try #require(lineHeight > 0)
            let scale = view.traitCollection.displayScale
            let currentY = caret.minY - view.contentOffset.y
            #expect(
                (abs(currentY - originalY) * scale).rounded() <= (lineHeight * scale).rounded(),
                "Width \(width), anchor \(offset), original Y \(originalY), current Y \(currentY)")
            #expect(view.selectedRange == selection)
            #expect(session.generation == 0)
            #expect(session.document.text.utf8.elementsEqual(source.utf8))
        }
    }

    /// A long note with front matter, code, several scripts and Markdown on every line, so a
    /// resize reflows real text.
    private static let longNote =
        """
        ---
        title: A notebook that keeps its place
        ---

        ```swift
        let notebook = "Markdown is the source of truth"
        ```

        """
        + (1...240).map { index in
            """

            ## Field note \(index)

            A quiet notebook keeps its words through every change of shape. Line \(index) contains **Markdown**, `let note = "unchanged"` and a [reference](https://gistpad.dev).

            日本語の入力を途中で止めても、文章と選択範囲を保ちます。ひらがな、カタカナ、漢字。
            العربية تظل كما كتبتها. עברית נשארת ללא שינוי.
            Emoji: 👨‍👩‍👧‍👦 🧑🏽‍💻 🏳️‍🌈 🇯🇵 cafe\u{301} 📝

            - [ ] Duplicate task
            - [ ] Duplicate task
            - [x] This is a synthetic fixture, not a real gist.

            """
        }.joined()
}
