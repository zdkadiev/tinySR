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
    var focused: Bool { get async }
    var selection: NSRange? { get async }
    var canSelect: Bool { get async }
    var usesScreenCoordinates: Bool { get async }
    func text(in range: NSRange) async -> String?
    func select(_ range: NSRange) async -> Bool
    func write(_ text: String, replacing selection: NSRange?) async -> InsertionTarget.Outcome
}

extension CaretDestination {
    var usesScreenCoordinates: Bool { false }

    /// The empty cursor of a terminal can move when the screen reflows.
    /// A nonempty selection must always be checked exactly.
    func matchesSelection(_ actual: NSRange?, expected: NSRange?, screenCoordinates: Bool) -> Bool {
        actual == expected || (screenCoordinates && (actual?.length ?? 0) == 0 && (expected?.length ?? 0) == 0)
    }
}

@MainActor
final class CaretWriter {
    private let destination: any CaretDestination
    private let anchor: NSRange?
    let canRevise: Bool
    private var written = ""
    private var accepting = true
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

    func preview(_ update: LiveText) async {
        guard accepting, blocked == nil, canStream else { return }
        let next = canRevise ? update.visible : update.committed
        guard !next.isEmpty, next != written else { return }
        await waitForPaste()
        guard accepting, !Task.isCancelled else { return }
        _ = await apply(next)
    }

    func stopPreviews() { accepting = false }

    func finish(_ transcript: String) async -> InsertionTarget.Outcome {
        stopPreviews()
        await waitForPaste()
        guard !Task.isCancelled, !transcript.isEmpty else { return .unavailable }
        return await apply(transcript)
    }

    /// Losing focus ends this insertion permanently, even if the user switches back.
    func detach() { blocked = .focusChanged }

    @discardableResult
    func cancel() async -> Bool {
        stopPreviews()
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
