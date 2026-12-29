import AppKit
import Testing
@testable import TinySR

/// Use AppKit's actual accessibility implementation, without opening a window
/// or sending keyboard events to another process.
@MainActor
final class LocalEditor: CaretDestination {
    let view: NSTextView
    var focused = true
    var canSelect = true
    var reportsRange = true
    var supportsReadback = true
    var rejectWrite = false
    var allowsInactiveAppend = false
    private(set) var changes: [String] = []
    private(set) var selections: [NSRange] = []

    init(_ initial: String, at caret: Int) {
        _ = NSApplication.shared
        view = NSTextView(frame: NSRect(x: 0, y: 0, width: 720, height: 240))
        view.isRichText = false
        view.string = initial
        view.setSelectedRange(NSRange(location: caret, length: 0))
    }

    var selection: NSRange? { reportsRange ? view.accessibilitySelectedTextRange() : nil }
    func text(in range: NSRange) -> String? {
        guard supportsReadback, NSMaxRange(range) <= view.string.utf16.count else { return nil }
        return view.accessibilityString(for: range)
    }

    func select(_ range: NSRange) -> Bool {
        guard canSelect else { return false }
        selections.append(range)
        view.setAccessibilitySelectedTextRange(range)
        return true
    }

    func appendWithoutFocus(_ text: String, at caret: NSRange) -> Bool {
        guard allowsInactiveAppend, !focused, selection == caret else { return false }
        view.setAccessibilitySelectedText(text)
        changes.append(text)
        return true
    }

    func write(_ text: String, replacing expected: NSRange?) -> InsertionTarget.Outcome {
        guard focused, selection == expected else { return .focusChanged }
        guard !rejectWrite else { return .unavailable }
        view.setAccessibilitySelectedText(text)
        changes.append(text)
        return .inserted
    }
}

private func draft(_ text: String) -> LiveText {
    LiveText(committed: "", visible: text)
}

@MainActor @Test func revisesOnlyTheDictatedSuffixAtTheCaret() async {
    let prefix = "A 🧑‍💻 "
    let editor = LocalEditor(prefix + " · original suffix", at: prefix.utf16.count)
    let writer = await CaretWriter(editor)
    await writer.preview(draft("Please open"))
    #expect(editor.view.string == prefix + "Please open · original suffix")
    await writer.preview(draft("Please open the door."))
    await writer.preview(draft("Please open the project"))
    #expect(editor.changes == ["Please open", " the door.", "project"])
    #expect(editor.selections == [NSRange(location: (prefix + "Please open the ").utf16.count, length: 5)])
    #expect(await writer.finish("Please open the project.") == .inserted)
    let expected = prefix + "Please open the project."
    #expect(editor.view.string == expected + " · original suffix")
    #expect(editor.selection == NSRange(location: expected.utf16.count, length: 0))
}

@MainActor @Test func correctsPunctuationAndComplexUnicode() async {
    let editor = LocalEditor("<>", at: 1)
    let writer = await CaretWriter(editor)
    await writer.preview(draft("😎 Добрый день..."))
    await writer.preview(draft("😎 Добрий день!"))
    await writer.preview(draft("😎 Добрий день!"))
    #expect(await writer.finish("😎 Добрий день!") == .inserted)
    #expect(editor.view.string == "<😎 Добрий день!>")
    #expect(editor.changes.count == 2)
    #expect(editor.selections.first?.location == 1 + "😎 Добр".utf16.count)
    #expect(CaretEdit(start: 0, from: "🍎", to: "🍏").range == NSRange(location: 0, length: 2))
    #expect(CaretEdit(start: 4, from: "e\u{301}", to: "é").range == NSRange(location: 4, length: 2))
}

@MainActor @Test func movingCaretStopsEvenFinalInsertion() async {
    let editor = LocalEditor("left|right", at: 4)
    let writer = await CaretWriter(editor)
    await writer.preview(draft("One"))
    editor.view.setSelectedRange(NSRange(location: 0, length: 0))
    await writer.preview(draft("One more"))
    editor.view.setSelectedRange(NSRange(location: 7, length: 0))
    #expect(await writer.finish("One more.") == .focusChanged)
    #expect(await writer.cancel() == false)
    #expect(editor.view.string == "leftOne|right")
    #expect(editor.changes.count == 1)
}

@MainActor @Test func switchingFieldsOrApplicationsStopsEdits() async {
    let editor = LocalEditor("A", at: 1)
    let writer = await CaretWriter(editor)
    await writer.preview(draft("test"))
    editor.focused = false
    await writer.preview(draft("testing"))
    editor.focused = true
    #expect(await writer.finish("testing.") == .focusChanged)
    let second = await CaretWriter(editor)
    second.detach()
    #expect(await second.finish("other") == .focusChanged)
    #expect(editor.view.string == "Atest")
}

@MainActor @Test func externalEditAtSameCaretIsNeverReplaced() async {
    let editor = LocalEditor("ab", at: 1)
    let writer = await CaretWriter(editor)
    await writer.preview(draft("old"))
    editor.view.string = "aNEWb"
    editor.view.setSelectedRange(NSRange(location: 4, length: 0))
    #expect(await writer.finish("corrected") == .focusChanged)
    #expect(await writer.cancel() == false)
    #expect(editor.view.string == "aNEWb")
}

@MainActor @Test func cancellationRemovesOnlyTheLiveDraftAndRejectsLateAudio() async {
    let editor = LocalEditor("before after", at: 6)
    let writer = await CaretWriter(editor)
    await writer.preview(draft("Привет!"))
    #expect(await writer.cancel())
    await writer.preview(draft("late"))
    #expect(editor.view.string == "before after")
    #expect(editor.selection == NSRange(location: 6, length: 0))
}

@MainActor @Test func existingSelectionIsReplacedOnlyOnRelease() async {
    let editor = LocalEditor("left middle right", at: 0)
    editor.view.setSelectedRange(NSRange(location: 5, length: 6))
    let writer = await CaretWriter(editor)
    #expect(!writer.canStream)
    await writer.preview(draft("unstable"))
    #expect(editor.view.string == "left middle right")
    #expect(await writer.finish("center") == .inserted)
    #expect(editor.view.string == "left center right")
}

@MainActor @Test func unverifiedRevisionFailsWithoutDeleting() async {
    for readable in [true, false] {
        let editor = LocalEditor("Header ", at: 7)
        let writer = await CaretWriter(editor)
        await writer.preview(draft("start"))
        editor.supportsReadback = readable
        editor.rejectWrite = true
        let result = await writer.finish("other")
        #expect(result == (readable ? .unavailable : .focusChanged))
        #expect(editor.view.string == "Header start")
        #expect(editor.selection == NSRange(location: 12, length: 0))
    }
}

@MainActor @Test func terminalWithoutRangesAppendsOnlyFinalizedPhrases() async {
    let editor = LocalEditor("$ ", at: 2)
    editor.canSelect = false
    editor.reportsRange = false
    let writer = await CaretWriter(editor)
    #expect(!writer.canRevise)
    await writer.preview(draft("wrong"))
    await writer.preview(LiveText(committed: "Hello.", visible: "Hello. Worl"))
    await writer.preview(LiveText(committed: "Hello.", visible: "Hello. World"))
    #expect(editor.view.string == "$ Hello.")
    #expect(await writer.finish("Hello. World!") == .inserted)
    #expect(editor.changes == ["Hello.", " World!"])
    #expect(editor.view.string == "$ Hello. World!")
    #expect(editor.selections.isEmpty)
    #expect(await writer.cancel() == false)
}

/// A terminal can expose the cursor as a screen offset that changes on
/// redraw or disappears between paints. Its buffer is not an editable string.
@MainActor private final class TerminalPane: CaretDestination {
    var focused = true
    let canSelect = false
    var usesScreenCoordinates = true
    var selection: NSRange? = NSRange(location: 74, length: 0)
    private(set) var received = ""

    func text(in range: NSRange) -> String? { nil }
    func select(_ range: NSRange) -> Bool { Issue.record("Selected terminal output"); return false }
    func appendWithoutFocus(_ text: String, at caret: NSRange) -> Bool {
        Issue.record("Tried to write into a background terminal")
        return false
    }
    func write(_ text: String, replacing expected: NSRange?) -> InsertionTarget.Outcome {
        guard focused, selection == expected, (expected?.length ?? 0) == 0 else { return .focusChanged }
        received += text
        return .inserted
    }
}

@MainActor @Test func rexContinuesAcrossSoftWrapsScrollAndMissingCursorReports() async {
    let pane = TerminalPane()
    let writer = await CaretWriter(pane)
    var sentence = ""
    for i in 1...150 {
        sentence += " part " + String(i)
        await writer.preview(LiveText(committed: sentence, visible: sentence + " draft"))
        let offset = (74 + sentence.utf16.count) % 80
        pane.selection = i.isMultiple(of: 7) ? nil : NSRange(location: offset, length: 0)
    }
    #expect(!writer.insertionStopped)
    #expect(pane.received == sentence)
    #expect(await writer.finish(sentence + ".") == .inserted)
    #expect(pane.received == sentence + ".")
}

@MainActor @Test func terminalDoesNotFollowSelectionOrFocusChanges() async {
    for changedField in [false, true] {
        let pane = TerminalPane()
        let writer = await CaretWriter(pane)
        await writer.preview(LiveText(committed: "start", visible: "start"))
        if changedField { pane.focused = false }
        else { pane.selection = NSRange(location: 3, length: 5) }
        await writer.preview(LiveText(committed: "start more", visible: "start more"))
        #expect(writer.insertionStopped)
        pane.focused = true
        pane.selection = nil
        #expect(await writer.finish("start more.") == .focusChanged)
        #expect(pane.received == "start")
    }
}

@MainActor @Test func nonTerminalReadOnlyRangesStillRequireTheOriginalCaret() async {
    let pane = TerminalPane()
    pane.usesScreenCoordinates = false
    let writer = await CaretWriter(pane)
    await writer.preview(LiveText(committed: "start", visible: "start"))
    pane.selection = NSRange(location: 1, length: 0)
    #expect(await writer.finish("start more.") == .focusChanged)
    #expect(pane.received == "start")
}

@MainActor @Test func delayedSpeechCanOnlyAppendToTheVerifiedOriginalField() async {
    let a = LocalEditor("A: ", at: 3)
    let b = LocalEditor("B: ", at: 3)
    a.allowsInactiveAppend = true
    let writer = await CaretWriter(a)
    await writer.preview(draft("Привет"))
    a.focused = false
    writer.detach()
    let other = await CaretWriter(b)
    await other.preview(draft("Новая фраза"))
    await writer.preview(draft("запоздалый результат"))
    #expect(await writer.finishPrevious("Привет, мир.") == nil)
    #expect(a.view.string == "A: Привет, мир.")
    #expect(await other.finish("Новая фраза.") == .inserted)
    #expect(b.view.string == "B: Новая фраза.")
    #expect(a.selections.isEmpty)
}

@MainActor @Test func inactiveEditsNeverOverwriteChangesOrPasteIntoTerminals() async {
    for changed in [true, false] {
        let field = LocalEditor(">", at: 1)
        field.allowsInactiveAppend = true
        let writer = await CaretWriter(field)
        await writer.preview(draft("Old"))
        field.focused = false
        writer.detach()
        if changed {
            field.view.string = ">New"
            field.view.setSelectedRange(NSRange(location: 4, length: 0))
        } else {
            field.view.setSelectedRange(NSRange(location: 0, length: 0))
        }
        #expect(await writer.finishPrevious("Old tail") == " tail")
        #expect(field.changes == ["Old"])
    }
    let pane = TerminalPane()
    let writer = await CaretWriter(pane)
    await writer.preview(LiveText(committed: "start", visible: "start draft"))
    pane.focused = false
    writer.detach()
    #expect(await writer.finishPrevious("start here") == " here")
    #expect(pane.received == "start")
}

@MainActor @Test func newCaretIsDistinctFromDictationEditsAndTerminalReflow() async {
    let editor = LocalEditor("one\ntwo", at: 3)
    let writer = await CaretWriter(editor)
    await writer.preview(draft(" first"))
    await writer.preview(draft(" changed"))
    #expect(await !writer.caretMoved())
    editor.view.setSelectedRange(NSRange(location: 0, length: 3))
    #expect(await !writer.caretMoved())
    editor.view.setSelectedRange(NSRange(location: editor.view.string.utf16.count, length: 0))
    #expect(await writer.caretMoved())
    let pane = TerminalPane()
    let terminal = await CaretWriter(pane)
    pane.selection = NSRange(location: 12, length: 0)
    #expect(await !terminal.caretMoved())
}

@MainActor @Test func pendingDraftsCoalesceWithoutLosingTerminalWords() async {
    let editor = LocalEditor("$ ", at: 2)
    editor.canSelect = false
    let writer = await CaretWriter(editor)
    for words in ["one", "one two", "one two three"] {
        writer.enqueue(LiveText(committed: words, visible: "unstable"))
    }
    await writer.settle()
    #expect(editor.changes == ["one two three"])
    writer.enqueue(LiveText(committed: "one two three four", visible: "unstable"))
    await writer.settle()
    #expect(editor.changes == ["one two three", " four"])
    writer.detach()
    writer.enqueue(LiveText(committed: "late", visible: "late"))
    #expect(editor.view.string == "$ one two three four")
}

@MainActor @Test func undoChecksExactUTF16CaretAndField() async throws {
    let editor = LocalEditor("A", at: 1)
    let writer = await CaretWriter(editor)
    #expect(await writer.finish("é🧑‍💻") == .inserted)
    let phrase = try #require(await writer.receipt())
    editor.focused = false
    #expect(await !phrase.undo())
    editor.focused = true
    let caret = editor.view.selectedRange()
    editor.view.setSelectedRange(NSRange(location: 0, length: 0))
    #expect(await !phrase.undo())
    editor.view.setSelectedRange(caret)
    editor.view.string = "Ax🧑‍💻"
    editor.view.setSelectedRange(caret)
    #expect(await !phrase.undo())
    editor.view.string = "Aé🧑‍💻"
    editor.view.setSelectedRange(caret)
    #expect(await phrase.undo())
    #expect(editor.view.string == "A")
    #expect(await !phrase.undo())
}

@MainActor @Test func continuousCancelKeepsFrozenPhrases() async {
    let editor = LocalEditor("", at: 0)
    let writer = await CaretWriter(editor)
    await writer.preview(draft("Dra"))
    #expect(await writer.seal("First."))
    #expect(await writer.seal(" Second."))
    await writer.preview(draft(" Unfinished"))
    #expect(editor.view.string == "First. Second. Unfinished")
    #expect(await writer.cancel())
    #expect(editor.view.string == "First. Second.")
}
