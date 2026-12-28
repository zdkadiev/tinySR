import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// AX messages may block for the target application's response. Keep all
/// AXUIElement references and calls on this executor, including focus checks.
@globalActor
actor AccessibilityWork {
    static let shared = AccessibilityWork()
}

@AccessibilityWork
final class InsertionTarget {
    enum Outcome: Equatable, Sendable {
        case inserted, pasted, copied, focusChanged, unavailable
    }

    nonisolated private let pid: pid_t
    private let window: AXUIElement?
    private let field: AXUIElement?
    nonisolated private let trusted: Bool
    nonisolated let isSecure: Bool

    init(pid: pid_t) {
        self.pid = pid
        trusted = AXIsProcessTrusted()
        let app = AXUIElementCreateApplication(pid)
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

    private func stillFocused() -> Bool {
        guard !Task.isCancelled, pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        let now = InsertionTarget(pid: pid)
        return !now.isSecure && now.trusted && now.window == window && now.field == field
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    /// A nil result means this editor needs the paste fallback.
    private func insert(_ text: String) -> Outcome? {
        guard stillFocused() else { return .focusChanged }

        // Native editors that implement this attribute need no pasteboard at all.
        if let field {
            var writable = DarwinBoolean(false)
            let attribute = kAXSelectedTextAttribute as CFString
            let query = AXUIElementIsAttributeSettable(field, attribute, &writable)
            if query != .success { return Self.writeOutcome(query) }
            if writable.boolValue {
                guard !Task.isCancelled, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      !IsSecureEventInputEnabled() else { return .focusChanged }
                return Self.writeOutcome(AXUIElementSetAttributeValue(field, attribute, text as CFString))
            }
        }
        return nil
    }

    // A timed-out editor may already have applied the write. Only a
    // definitive lack of support permits a second insertion method.
    nonisolated static func writeOutcome(_ result: AXError) -> Outcome? {
        switch result {
        case .success: .inserted
        case .attributeUnsupported, .notImplemented: nil
        default: .unavailable
        }
    }

    @MainActor
    func deliver(_ text: String, using board: NSPasteboard = .general) async -> Outcome {
        guard !Task.isCancelled, !text.isEmpty, !isSecure else { return .unavailable }
        guard trusted else { return Clipboard.copy(text, to: board) ? .copied : .unavailable }
        if let outcome = await insert(text) { return outcome }
        guard !Task.isCancelled else { return .unavailable }

        // Terminals and web editors often support paste but no writable selection.
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        else { return .unavailable }

        let before = board.changeCount
        let snapshot = Clipboard.snapshotIfAllowed(board)
        guard await stillFocused(), !Task.isCancelled, board.changeCount == before,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              !IsSecureEventInputEnabled() else { return .focusChanged }
        guard Clipboard.copy(text, to: board) else { return .unavailable }
        let generation = board.changeCount
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        if let snapshot {
            try? await Task.sleep(for: .milliseconds(350))
            Clipboard.restore(snapshot, to: board, ifUnchangedSince: generation)
        }
        return .pasted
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
