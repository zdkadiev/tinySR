import AppKit
import Testing
@testable import KeyMic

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
