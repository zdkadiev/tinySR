import Foundation

/// AX offsets are UTF-16. Find the shared prefix by whole characters so a correction
/// cannot split a combining sequence or a surrogate pair.
struct CaretEdit: Equatable {
    let range: NSRange
    let previous: String
    let replacement: String

    init(start: Int, from old: String, to new: String) {
        var before = old.startIndex
        var after = new.startIndex
        while before != old.endIndex, after != new.endIndex,
              old[before].utf8.elementsEqual(new[after].utf8) {
            old.formIndex(after: &before)
            new.formIndex(after: &after)
        }
        let offset = before.utf16Offset(in: old)
        range = NSRange(location: start + offset, length: old.utf16.count - offset)
        previous = String(old[before...])
        replacement = String(new[after...])
    }
}

/// Read only what TinySR has already written. No full-document reads.
protocol CaretDestination: AnyObject, Sendable {
    var bundleID: String? { get }
    var focused: Bool { get async }
    var selection: NSRange? { get async }
    var canSelect: Bool { get async }
    var usesScreenCoordinates: Bool { get async }
    func text(in range: NSRange) async -> String?
    func select(_ range: NSRange) async -> Bool
    func write(_ text: String, replacing selection: NSRange?) async -> InsertionTarget.Outcome
    func appendWithoutFocus(_ text: String, at caret: NSRange) async -> Bool
    @MainActor func endPasting(transcript: String?)
}

extension CaretDestination {
    var bundleID: String? { nil }
    var usesScreenCoordinates: Bool { false }
    @MainActor func endPasting(transcript: String?) {}

    /// The empty cursor of a terminal can move when the screen reflows.
    /// A nonempty selection must always be checked exactly.
    func matchesSelection(_ actual: NSRange?, expected: NSRange?, screenCoordinates: Bool) -> Bool {
        actual == expected || (screenCoordinates && (actual?.length ?? 0) == 0 && (expected?.length ?? 0) == 0)
    }
}

@MainActor
final class CaretWriter {
    private let destination: any CaretDestination
    private var anchor: NSRange?
    let canRevise: Bool
    private var written = ""
    private(set) var sealed = false
    private(set) var lastCommit: InsertedPhrase?

    func seal(_ text: String) async -> Bool {
        let resume = accepting
        let result = await finish(text)
        guard result == .inserted || result == .pasted else { return false }
        lastCommit = await receipt()
        anchor = expectedSelection
        written = ""
        sealed = true
        accepting = resume && blocked == nil
        return true
    }
    private var accepting = true
    private var editing = false
    private var blocked: InsertionTarget.Outcome?
    private var pendingPaste: ContinuousClock.Instant?

    init(_ destination: any CaretDestination) async {
        self.destination = destination
        anchor = await destination.selection
        let selectable = await destination.canSelect
        let screenCoordinates = await destination.usesScreenCoordinates
        canRevise = !screenCoordinates && anchor?.length == 0 && selectable
    }

    /// Keep a user's pre-existing selection intact until the final result.
    var canStream: Bool { (anchor?.length ?? 0) == 0 }
    var insertionStopped: Bool { blocked != nil }
    var hasWritten: Bool { !written.isEmpty }

    /// Only a new empty caret in a range-aware editor counts as a move.
    /// Ignore our own temporary replacement selections and terminal reflows.
    func caretMoved() async -> Bool {
        guard accepting, !editing, canRevise, let expected = expectedSelection,
              pendingPaste.map({ $0 <= .now }) ?? true,
              let actual = await destination.selection, actual.length == 0 else { return false }
        return accepting && !editing && expectedSelection == expected && actual != expected
    }

    func endPasting(transcript: String? = nil) {
        destination.endPasting(transcript: transcript)
    }

    func preview(_ update: LiveText) async {
        guard accepting, blocked == nil, canStream else { return }
        let next = canRevise ? update.visible : update.committed
        guard !next.isEmpty, next != written else { return }
        await waitForPaste()
        guard accepting, !Task.isCancelled else { return }
        _ = await apply(next)
    }

    // Updates are cumulative even in a terminal. Replacing a pending update
    // cannot lose an append. apply() computes the suffix after the last write.
    private var pending: LiveText?
    private var delivery: Task<Void, Never>?

    func enqueue(_ update: LiveText) {
        guard accepting, blocked == nil else { return }
        pending = update
        guard delivery == nil else { return }
        delivery = Task {
            while let update = pending {
                pending = nil
                await preview(update)
            }
            delivery = nil
        }
    }

    func stopPreviews() {
        accepting = false
        pending = nil
    }

    func settle() async { await delivery?.value }

    func finish(_ transcript: String) async -> InsertionTarget.Outcome {
        stopPreviews()
        await settle()
        await waitForPaste()
        guard !Task.isCancelled, !transcript.isEmpty else { return .unavailable }
        return await apply(transcript)
    }

    /// Stop previews permanently, even if the user later returns to this field.
    func detach() {
        stopPreviews()
        blocked = .focusChanged
    }

    /// A delayed decode can still contain unsent words. Never select, erase or
    /// synthesize a paste in a field that has lost focus.
    func finishPrevious(_ transcript: String) async -> String? {
        await settle()
        guard !Task.isCancelled, transcript != written else { return nil }
        guard transcript.hasPrefix(written) else {
            // A revised hypothesis can't safely replace the abandoned draft.
            return transcript
        }
        let suffix = String(transcript.dropFirst(written.count))
        guard canRevise, let anchor, let caret = expectedSelection else { return suffix }
        if !written.isEmpty {
            let owned = NSRange(location: anchor.location, length: written.utf16.count)
            guard let actual = await destination.text(in: owned),
                  actual.utf16.elementsEqual(written.utf16) else { return suffix }
        }
        return await destination.appendWithoutFocus(suffix, at: caret) ? nil : suffix
    }

    @discardableResult
    func cancel() async -> Bool {
        stopPreviews()
        await settle()
        guard !written.isEmpty else { return true }
        guard canRevise, blocked == nil else { return false }
        let outcome = await apply("")
        return outcome == .inserted || outcome == .pasted
    }

    private func waitForPaste() async {
        if let deadline = pendingPaste, deadline > .now {
            try? await Task.sleep(until: deadline, clock: .continuous)
        }
    }

    private var expectedSelection: NSRange? {
        guard let anchor else { return nil }
        if written.isEmpty { return anchor }
        return NSRange(location: anchor.location + written.utf16.count, length: 0)
    }

    private func apply(_ next: String) async -> InsertionTarget.Outcome {
        if let blocked { return blocked }
        editing = true
        defer { editing = false }
        guard await destination.focused else { return stop(.focusChanged) }
        let selection = await destination.selection
        let screenCoordinates = await destination.usesScreenCoordinates
        guard destination.matchesSelection(selection, expected: expectedSelection, screenCoordinates: screenCoordinates) else {
            return stop(.focusChanged)
        }
        if next == written { return .inserted }

        let edit = CaretEdit(start: anchor?.location ?? 0, from: written, to: next)
        var selected = selection
        if canRevise, let anchor, !written.isEmpty {
            let owned = NSRange(location: anchor.location, length: written.utf16.count)
            if let actual = await destination.text(in: owned), !actual.utf16.elementsEqual(written.utf16) {
                return stop(.focusChanged)
            }
        }
        if edit.range.length > 0 {
            // Without a verifiable range (for example a terminal), commits only append.
            guard canRevise, let expected = selection, await destination.focused, await destination.selection == expected,
                  await destination.select(edit.range) else { return stop(.focusChanged) }
            selected = edit.range
            guard await destination.focused, await destination.selection == selected,
                  let actual = await destination.text(in: edit.range),
                  actual.utf16.elementsEqual(edit.previous.utf16) else {
                await restoreSelection(from: edit.range, to: expected)
                return stop(.focusChanged)
            }
        }
        guard blocked == nil, !Task.isCancelled else {
            if edit.range.length > 0, let selection { await restoreSelection(from: edit.range, to: selection) }
            return stop(.focusChanged)
        }
        let result = await destination.write(edit.replacement, replacing: selected)
        switch result {
        case .inserted, .pasted:
            written = next
            if result == .pasted { pendingPaste = .now.advanced(by: .milliseconds(90)) }
        case .copied, .unavailable, .focusChanged:
            if edit.range.length > 0, let selection { await restoreSelection(from: edit.range, to: selection) }
            return stop(result)
        }
        return result
    }

    private func restoreSelection(from selected: NSRange, to original: NSRange) async {
        if await destination.focused, await destination.selection == selected { _ = await destination.select(original) }
    }

    private func stop(_ outcome: InsertionTarget.Outcome) -> InsertionTarget.Outcome {
        blocked = outcome
        return outcome
    }
}

/// Only verified insertions with an initially empty caret may survive a recording.
struct InsertedPhrase {
    let destination: any CaretDestination
    let range: NSRange
    let text: String

    func verified() async -> Bool {
        guard await destination.focused,
              await destination.selection == NSRange(location: NSMaxRange(range), length: 0),
              let actual = await destination.text(in: range) else { return false }
        return actual.utf16.elementsEqual(text.utf16)
    }
}

extension CaretWriter {
    func receipt() async -> InsertedPhrase? {
        guard canRevise, let anchor, !written.isEmpty, blocked == nil else { return nil }
        await waitForPaste()
        let phrase = InsertedPhrase(destination: destination,
                                    range: NSRange(location: anchor.location, length: written.utf16.count),
                                    text: written)
        return await phrase.verified() ? phrase : nil
    }
}

extension InsertedPhrase {
    @MainActor
    func undo() async -> Bool {
        let caret = NSRange(location: NSMaxRange(range), length: 0)
        guard !Task.isCancelled, await verified(), await destination.focused,
              await destination.selection == caret, await destination.select(range) else { return false }
        if await destination.focused, await destination.selection == range,
           let actual = await destination.text(in: range), actual.utf16.elementsEqual(text.utf16),
           !Task.isCancelled {
            let result = await destination.write("", replacing: range)
            if result == .inserted || result == .pasted { return true }
        }
        if await destination.focused, await destination.selection == range { _ = await destination.select(caret) }
        return false
    }
}
