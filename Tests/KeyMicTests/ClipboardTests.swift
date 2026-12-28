import AppKit
import Testing
@testable import KeyMic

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

@Test func uncertainSelectionWritesNeverTriggerASecondPaste() {
    #expect(InsertionTarget.writeOutcome(.success) == .inserted)
    #expect(InsertionTarget.writeOutcome(.attributeUnsupported) == nil)
    #expect(InsertionTarget.writeOutcome(.notImplemented) == nil)
    for result in [AXError.cannotComplete, .failure, .invalidUIElement, .apiDisabled] {
        #expect(InsertionTarget.writeOutcome(result) == .unavailable)
    }
}
