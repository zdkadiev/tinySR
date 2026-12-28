import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// A snapshot of focus, never the existing contents of an input field.
@MainActor
struct InsertionTarget {
    enum Outcome: Equatable {
        case inserted, pasted, copied, focusChanged, unavailable
    }

    private let pid: pid_t
    private let window: AXUIElement?
    private let field: AXUIElement?
    private let trusted: Bool
    let isSecure: Bool

    init() {
        pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        trusted = AXIsProcessTrusted()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        window = trusted ? Self.element(app, kAXFocusedWindowAttribute) : nil
        field = trusted ? Self.element(app, kAXFocusedUIElementAttribute) : nil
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
        let now = InsertionTarget()
        return !now.isSecure && now.trusted && pid > 0 && pid != ProcessInfo.processInfo.processIdentifier
            && now.pid == pid && now.window == window && now.field == field
    }

    func deliver(_ text: String) async -> Outcome {
        guard !text.isEmpty, !isSecure else { return .unavailable }
        guard trusted else { return Clipboard.copy(text) ? .copied : .unavailable }
        guard stillFocused() else { return .focusChanged }

        // Native editors that implement this attribute need no pasteboard at all.
        if let field {
            var writable = DarwinBoolean(false)
            let attribute = kAXSelectedTextAttribute as CFString
            if AXUIElementIsAttributeSettable(field, attribute, &writable) == .success, writable.boolValue,
               AXUIElementSetAttributeValue(field, attribute, text as CFString) == .success {
                return .inserted
            }
        }

        // Terminals and web editors often support paste but no writable selection.
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        else { return .unavailable }

        let board = NSPasteboard.general
        let snapshot = Clipboard.snapshotIfAllowed(board)
        guard !Task.isCancelled, stillFocused() else { return .focusChanged }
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
