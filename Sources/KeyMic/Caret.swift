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

/// Read only what KeyMic has already written. No full-document reads.
@MainActor
protocol CaretDestination: AnyObject {
    var focused: Bool { get }
    var selection: NSRange? { get }
    var canSelect: Bool { get }
    func text(in range: NSRange) -> String?
    func select(_ range: NSRange) -> Bool
    func write(_ text: String, replacing selection: NSRange?) -> InsertionTarget.Outcome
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

    init(_ destination: any CaretDestination) {
        self.destination = destination
        anchor = destination.selection
        canRevise = anchor?.length == 0 && destination.canSelect
    }

    /// Keep a user's pre-existing selection intact until the final result.
    var canStream: Bool { (anchor?.length ?? 0) == 0 }

    func preview(_ update: LiveText) async {
        guard accepting, blocked == nil, canStream else { return }
        let next = canRevise ? update.visible : update.committed
        guard !next.isEmpty, next != written else { return }
        await waitForPaste()
        guard accepting, !Task.isCancelled else { return }
        _ = apply(next)
    }

    func stopPreviews() { accepting = false }

    func finish(_ transcript: String) async -> InsertionTarget.Outcome {
        stopPreviews()
        await waitForPaste()
        guard !Task.isCancelled, !transcript.isEmpty else { return .unavailable }
        return apply(transcript)
    }

    /// Losing focus ends this insertion permanently, even if the user switches back.
    func detach() { blocked = .focusChanged }

    @discardableResult
    func cancel() -> Bool {
        stopPreviews()
        guard !written.isEmpty else { return true }
        guard canRevise, blocked == nil else { return false }
        let outcome = apply("")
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

    private func apply(_ next: String) -> InsertionTarget.Outcome {
        if let blocked { return blocked }
        let expected = expectedSelection
        guard destination.focused, destination.selection == expected else {
            return stop(.focusChanged)
        }
        if next == written { return .inserted }

        let edit = CaretEdit(start: anchor?.location ?? 0, from: written, to: next)
        var selected = expected
        if canRevise, let anchor, !written.isEmpty {
            let owned = NSRange(location: anchor.location, length: written.utf16.count)
            if let actual = destination.text(in: owned), !actual.utf16.elementsEqual(written.utf16) {
                return stop(.focusChanged)
            }
        }
        if edit.range.length > 0 {
            // Without a verifiable range (for example a terminal), commits only append.
            guard canRevise, let expected, destination.focused, destination.selection == expected,
                  destination.select(edit.range) else { return stop(.focusChanged) }
            selected = edit.range
            guard destination.focused, destination.selection == selected,
                  let actual = destination.text(in: edit.range),
                  actual.utf16.elementsEqual(edit.previous.utf16) else {
                restoreSelection(from: edit.range, to: expected)
                return stop(.focusChanged)
            }
        }
        let result = destination.write(edit.replacement, replacing: selected)
        switch result {
        case .inserted, .pasted:
            written = next
            if result == .pasted { pendingPaste = .now.advanced(by: .milliseconds(90)) }
        case .copied, .unavailable, .focusChanged:
            if edit.range.length > 0, let expected { restoreSelection(from: edit.range, to: expected) }
            return stop(result)
        }
        return result
    }

    private func restoreSelection(from selected: NSRange, to original: NSRange) {
        if destination.focused, destination.selection == selected { _ = destination.select(original) }
    }

    private func stop(_ outcome: InsertionTarget.Outcome) -> InsertionTarget.Outcome {
        blocked = outcome
        return outcome
    }
}
