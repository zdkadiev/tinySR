import AppKit
import Testing
@testable import TinySR

@MainActor @Test func pasteRestoresMultipleFormatsAndItems() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let one = NSPasteboardItem()
    one.setString("Before", forType: .string)
    one.setData(Data([7, 8, 9]), forType: .rtf)
    let two = NSPasteboardItem()
    two.setString("Second", forType: .string)
    #expect(board.writeObjects([one, two]))
    let snapshot = try #require(Clipboard.snapshotIfAllowed(board))
    #expect(Clipboard.copy("Привет", to: board))
    #expect(board.string(forType: .string) == "Привет")
    Clipboard.restore(snapshot, to: board, ifUnchangedSince: board.changeCount)
    #expect(board.pasteboardItems?.count == 2)
    #expect(board.pasteboardItems?.first?.data(forType: .rtf) == Data([7, 8, 9]))
    #expect(board.pasteboardItems?.last?.string(forType: .string) == "Second")
}

@MainActor @Test func aNewCopyAlwaysWins() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    Clipboard.copy("old", to: board)
    let snapshot = try #require(Clipboard.snapshotIfAllowed(board))
    Clipboard.copy("transcript", to: board)
    let generation = board.changeCount
    Clipboard.copy("new", to: board)
    Clipboard.restore(snapshot, to: board, ifUnchangedSince: generation)
    #expect(board.string(forType: .string) == "new")
}

@MainActor @Test func aWholeStreamUsesOneClipboardSnapshot() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    Clipboard.copy("before live typing", to: board)
    let paste = PasteSequence(board: board)
    #expect(paste.stage("Open the door"))
    #expect(paste.stage("project."))
    #expect(board.string(forType: .string) == "project.")
    #expect(board.types?.contains(.init("org.nspasteboard.TransientType")) == true)
    paste.finish()
    #expect(board.string(forType: .string) == "before live typing")
}

@MainActor @Test func aNewCopyInterruptsThePasteSequence() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    Clipboard.copy("original", to: board)
    let paste = PasteSequence(board: board)
    #expect(paste.stage("part"))
    Clipboard.copy("manual copy", to: board)
    #expect(!paste.stage("next"))
    paste.finish()
    #expect(board.string(forType: .string) == "manual copy")
}

@Test func uncertainSelectionWritesNeverTriggerASecondPaste() {
    #expect(InsertionTarget.writeOutcome(.success) == .inserted)
    #expect(InsertionTarget.writeOutcome(.attributeUnsupported) == nil)
    #expect(InsertionTarget.writeOutcome(.notImplemented) == nil)
    for result in [AXError.cannotComplete, .failure, .invalidUIElement, .apiDisabled] {
        #expect(InsertionTarget.writeOutcome(result) == .unavailable)
    }
}

@MainActor @Test(arguments: [false, true])
func overlappingPastesShareOneSnapshot(manual: Bool) {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    Clipboard.copy("original", to: board)
    let coordinator = PasteCoordinator(board: board)
    let first = PasteSequence(coordinator: coordinator)
    #expect(first.stage("first"))
    let second = PasteSequence(coordinator: coordinator)
    #expect(second.stage("second"))
    #expect(!first.ownsCurrentPaste)
    #expect(second.ownsCurrentPaste)
    first.finish()
    #expect(board.string(forType: .string) == "second")
    if manual { Clipboard.copy("mine", to: board) }
    #expect(second.stage("last") == !manual)
    second.finish()
    #expect(board.string(forType: .string) == (manual ? "mine" : "original"))
}

@MainActor @Test func concealedAndOversizedItemsAreNeverSnapshotted() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
    #expect(Clipboard.snapshotIfAllowed(board) == nil)
    let protected = PasteSequence(board: board)
    #expect(!protected.stage("never"))
    protected.finish()
    #expect(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
    board.clearContents()
    board.setData(Data(count: 4 * 1024 * 1024 + 1), forType: .rtf)
    #expect(Clipboard.snapshotIfAllowed(board) == nil)
}
