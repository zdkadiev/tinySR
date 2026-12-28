import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Bound to the application, window and focused element where the shortcut was pressed.
@MainActor
final class InsertionTarget: CaretDestination {
    enum Outcome: Equatable {
        case inserted, pasted, copied, focusChanged, unavailable
    }

    private let pid: pid_t
    private let window: AXUIElement?
    private let field: AXUIElement?
    let trusted: Bool
    let isSecure: Bool
    private var clipboard: PasteSequence?

    init() {
        let process = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        pid = process
        trusted = AXIsProcessTrusted()
        let app = AXUIElementCreateApplication(process)
        AXUIElementSetMessagingTimeout(app, 0.15)
        window = trusted ? Self.element(app, kAXFocusedWindowAttribute) : nil
        field = trusted ? Self.element(app, kAXFocusedUIElementAttribute) : nil
        if let field { AXUIElementSetMessagingTimeout(field, 0.15) }
        let role = field.flatMap { Self.attribute($0, kAXSubroleAttribute) as? String }
        isSecure = IsSecureEventInputEnabled() || role == kAXSecureTextFieldSubrole
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func element(_ parent: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(parent, name), CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    var isFrontmost: Bool {
        pid != 0 && pid != ProcessInfo.processInfo.processIdentifier
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    var focused: Bool {
        guard trusted, isFrontmost else { return false }
        let now = InsertionTarget()
        return !now.isSecure && now.trusted && now.pid == pid && now.window == window && now.field == field
    }

    var selection: NSRange? {
        guard let field,
              let value = Self.attribute(field, kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range),
              range.location >= 0, range.location != NSNotFound, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private func writable(_ attribute: String) -> Bool {
        guard let field else { return false }
        var result = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(field, attribute as CFString, &result) == .success && result.boolValue
    }

    var canSelect: Bool { writable(kAXSelectedTextRangeAttribute) }

    private func rangeValue(_ range: NSRange) -> AXValue? {
        var value = CFRange(location: range.location, length: range.length)
        return AXValueCreate(.cfRange, &value)
    }

    func text(in range: NSRange) -> String? {
        guard let field, let requested = rangeValue(range) else { return nil }
        var result: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(
            field, kAXStringForRangeParameterizedAttribute as CFString, requested, &result
        ) == .success, let text = result as? String { return text }
        // Some web editors expose only the current selection.
        guard selection == range else { return nil }
        return Self.attribute(field, kAXSelectedTextAttribute) as? String
    }

    func select(_ range: NSRange) -> Bool {
        guard let field, let value = rangeValue(range) else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    func write(_ text: String, replacing expected: NSRange?) -> Outcome {
        guard !isSecure, focused, selection == expected else { return .focusChanged }
        if let field, writable(kAXSelectedTextAttribute) {
            let status = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
            if status == .success { return .inserted }
            // A timeout may already have changed the field. Never send the text twice.
            if status == .cannotComplete { return .unavailable }
        }
        if text.isEmpty {
            // Only a positively verified selection can be removed. Never backspace
            // by a guessed number of characters in a terminal.
            guard let expected, expected.length > 0 else { return .unavailable }
            return send(key: kVK_Delete, modifiers: [], expected: expected)
        }

        // Terminals and some web editors implement Paste but not AXSelectedText.
        if clipboard == nil { clipboard = PasteSequence(board: .general) }
        guard clipboard?.stage(text) == true else { return .unavailable }
        return send(key: kVK_ANSI_V, modifiers: .maskCommand, expected: expected)
    }

    private func send(key: Int, modifiers: CGEventFlags, expected: NSRange?) -> Outcome {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false)
        else { return .unavailable }
        guard focused, selection == expected else { return .focusChanged }
        down.flags = modifiers
        up.flags = modifiers
        down.postToPid(pid)
        up.postToPid(pid)
        return .pasted
    }

    func endPasting(transcript: String?) {
        guard let clipboard else { return }
        self.clipboard = nil
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            clipboard.finish(transcript: transcript)
        }
    }
}

/// A stream has one pasteboard snapshot. Do not retain a chain of intermediate
/// drafts, and do not overwrite a new copy the user made while speaking.
@MainActor
final class PasteSequence {
    private let board: NSPasteboard
    private let original: [NSPasteboardItem]?
    private var generation: Int

    init(board: NSPasteboard) {
        self.board = board
        generation = board.changeCount
        original = Clipboard.snapshotIfAllowed(board)
    }

    func stage(_ text: String) -> Bool {
        guard board.changeCount == generation else { return false }
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return false }
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        board.prepareForNewContents(with: .currentHostOnly)
        let success = board.writeObjects([item])
        generation = board.changeCount
        return success
    }

    func finish(transcript: String?) {
        guard board.changeCount == generation else { return }
        if let original {
            Clipboard.restore(original, to: board, ifUnchangedSince: generation)
        } else if let transcript {
            Clipboard.copy(transcript, to: board)
        } else {
            board.clearContents()
        }
    }
}

@MainActor
enum Clipboard {
    @discardableResult
    static func copy(_ text: String, to board: NSPasteboard = .general) -> Bool {
        board.prepareForNewContents(with: .currentHostOnly)
        return board.setString(text, forType: .string)
    }

    static func snapshotIfAllowed(_ board: NSPasteboard) -> [NSPasteboardItem]? {
        // Avoid surprising the user with a clipboard-read prompt for dictation.
        if #available(macOS 15.4, *), board.accessBehavior != .alwaysAllow { return nil }
        let original = board.changeCount
        let excluded = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]
        var snapshot = [NSPasteboardItem]()
        var remaining = 4 * 1024 * 1024
        for item in board.pasteboardItems ?? [] {
            guard !item.types.contains(where: { excluded.contains($0.rawValue) }) else { return nil }
            let copy = NSPasteboardItem()
            for type in item.types {
                // AppKit sometimes advertises an extra encoding it cannot deliver.
                guard let data = item.data(forType: type) else { continue }
                guard data.count <= remaining, copy.setData(data, forType: type) else { return nil }
                remaining -= data.count
            }
            guard !copy.types.isEmpty else { return nil }
            snapshot.append(copy)
        }
        return board.changeCount == original ? snapshot : nil
    }

    static func restore(_ items: [NSPasteboardItem], to board: NSPasteboard, ifUnchangedSince count: Int) {
        guard board.changeCount == count else { return }
        board.prepareForNewContents(with: .currentHostOnly)
        if !items.isEmpty { board.writeObjects(items) }
    }
}
