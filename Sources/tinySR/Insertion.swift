import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Serial executor for potentially blocking Accessibility calls.
@globalActor
actor AccessibilityWork {
    static let shared = AccessibilityWork()
}

/// Bound to a single application, window and field for one stretch of speech.
@AccessibilityWork
final class InsertionTarget: CaretDestination {
    enum Outcome: Equatable, Sendable {
        case inserted, pasted, copied, focusChanged, unavailable
    }

    nonisolated private let pid: pid_t
    nonisolated let bundleID: String?
    private let terminal: Bool
    private let window: AXUIElement?
    private let field: AXUIElement?
    nonisolated let trusted: Bool
    nonisolated let isSecure: Bool
    @MainActor private var clipboard: PasteSequence?

    init(pid: pid_t) {
        self.pid = pid
        bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        terminal = ["com.superlogical.rex", "com.apple.Terminal", "com.googlecode.iterm2",
                    "com.mitchellh.ghostty"].contains(bundleID ?? "")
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
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &result)
        // A busy terminal can time out during a repaint. Only retry reads.
        if status == .cannotComplete {
            return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
        }
        guard status == .success else { return nil }
        return result
    }

    private static func element(_ parent: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(parent, name), CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    nonisolated var isFrontmost: Bool {
        pid != 0 && pid != ProcessInfo.processInfo.processIdentifier
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    func matches(_ other: InsertionTarget) -> Bool {
        pid == other.pid && trusted == other.trusted && isSecure == other.isSecure
            && window == other.window && field == other.field
    }

    var acceptsDictation: Bool {
        guard trusted, !isSecure, isFrontmost, let field else { return false }
        let role = Self.attribute(field, kAXRoleAttribute) as? String
        if role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole { return true }
        return terminal || selection != nil || writable(kAXSelectedTextAttribute)
    }

    var focused: Bool {
        guard trusted, isFrontmost else { return false }
        let now = InsertionTarget(pid: pid)
        return !now.isSecure && now.matches(self) && isFrontmost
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

    // Rex also has ordinary editable controls, such as its search field.
    // Only the paste-only terminal uses screen-relative offsets.
    private(set) lazy var usesScreenCoordinates: Bool = {
        guard terminal, let field else { return false }
        let role = Self.attribute(field, kAXRoleAttribute) as? String
        return role != kAXTextFieldRole && role != kAXComboBoxRole && !writable(kAXSelectedTextAttribute)
    }()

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

    func write(_ text: String, replacing expected: NSRange?) async -> Outcome {
        guard !Task.isCancelled, !isSecure, focused, matchesSelection(selection, expected: expected, screenCoordinates: usesScreenCoordinates) else { return .focusChanged }
        if !usesScreenCoordinates, let field {
            var settable = DarwinBoolean(false)
            let attribute = kAXSelectedTextAttribute as CFString
            let query = AXUIElementIsAttributeSettable(field, attribute, &settable)
            if query != .success, let outcome = Self.writeOutcome(query) { return outcome }
            if query == .success, settable.boolValue {
                guard !Task.isCancelled, isFrontmost, !IsSecureEventInputEnabled() else { return .focusChanged }
                let status = AXUIElementSetAttributeValue(field, attribute, text as CFString)
                if let outcome = Self.writeOutcome(status) { return outcome }
            }
        }
        if text.isEmpty {
            // Only a positively verified selection can be removed. Never backspace
            // by a guessed number of characters in a terminal.
            guard let expected, expected.length > 0 else { return .unavailable }
            return await send(key: kVK_Delete, modifiers: [], expected: expected)
        }

        // Terminals and some web editors implement Paste but not AXSelectedText.
        guard await stagePaste(text) else { return .unavailable }
        return await send(key: kVK_ANSI_V, modifiers: .maskCommand, expected: expected)
    }

    /// Only address the retained element directly. An unfocused terminal or web
    /// editor without a stable, writable AX range must never receive key events.
    func appendWithoutFocus(_ text: String, at caret: NSRange) -> Bool {
        guard !Task.isCancelled, trusted, !isSecure, let field, let window,
              caret.length == 0, !usesScreenCoordinates, writable(kAXSelectedTextAttribute),
              Self.element(field, kAXWindowAttribute) == window,
              Self.attribute(field, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              Self.attribute(field, kAXFocusedAttribute) as? Bool == false,
              selection == caret, !IsSecureEventInputEnabled(), !Task.isCancelled else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    // A timed-out editor may already have applied the write.
    nonisolated static func writeOutcome(_ result: AXError) -> Outcome? {
        switch result {
        case .success: .inserted
        case .attributeUnsupported, .notImplemented: nil
        default: .unavailable
        }
    }

    @MainActor private func stagePaste(_ text: String) async -> Bool {
        await PasteCoordinator.shared.waitForPaste()
        guard !Task.isCancelled else { return false }
        if clipboard == nil { clipboard = PasteSequence(coordinator: .shared) }
        return clipboard?.stage(text) == true
    }

    @MainActor
    func deliver(_ text: String, through writer: CaretWriter? = nil, using board: NSPasteboard = .general) async -> Outcome {
        guard !Task.isCancelled, !text.isEmpty, !isSecure else { return .unavailable }
        guard trusted else { return Clipboard.copy(text, to: board) ? .copied : .unavailable }
        let destination: CaretWriter
        if let writer { destination = writer } else { destination = await CaretWriter(self) }
        let result = await destination.finish(text)
        endPasting()
        return result
    }

    private func send(key: Int, modifiers: CGEventFlags, expected: NSRange?) async -> Outcome {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false)
        else { return .unavailable }
        guard focused, matchesSelection(selection, expected: expected, screenCoordinates: usesScreenCoordinates), !Task.isCancelled, isFrontmost, !IsSecureEventInputEnabled() else { return .focusChanged }
        if key == kVK_ANSI_V {
            guard await clipboard?.ownsCurrentPaste == true, isFrontmost, !Task.isCancelled,
                  !IsSecureEventInputEnabled() else { return .unavailable }
        }
        down.flags = modifiers
        up.flags = modifiers
        down.postToPid(pid)
        up.postToPid(pid)
        return .pasted
    }

    @MainActor func endPasting() {
        guard let clipboard else { return }
        self.clipboard = nil
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            clipboard.finish()
        }
    }
}

/// A delayed finish may overlap another field or even another recording.
/// All leases share the first snapshot until the last paste has settled.
@MainActor
final class PasteCoordinator {
    static let shared = PasteCoordinator(board: .general)
    private let board: NSPasteboard
    private var original: [NSPasteboardItem]?
    private var generation = 0
    private var leases = Set<UUID>()
    private var lastWriter: UUID?
    private var protectedContents = false
    private var deadline = ContinuousClock.now

    init(board: NSPasteboard) { self.board = board }

    func begin() -> UUID {
        if leases.isEmpty {
            generation = board.changeCount
            original = Clipboard.snapshotIfAllowed(board)
            protectedContents = original == nil && Clipboard.readAllowed(board)
        }
        let id = UUID()
        leases.insert(id)
        return id
    }

    func waitForPaste() async {
        while deadline > .now && !Task.isCancelled {
            try? await Task.sleep(until: deadline, clock: .continuous)
        }
        deadline = .now.advanced(by: .milliseconds(90))
    }

    func ownsPaste(_ id: UUID) -> Bool {
        lastWriter == id && leases.contains(id) && board.changeCount == generation
    }

    func stage(_ text: String, for id: UUID) -> Bool {
        guard !protectedContents, leases.contains(id), board.changeCount == generation else { return false }
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return false }
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        board.prepareForNewContents(with: .currentHostOnly)
        lastWriter = id
        let success = board.writeObjects([item])
        generation = board.changeCount
        return success
    }

    func finish(_ id: UUID) {
        guard leases.remove(id) != nil, leases.isEmpty else { return }
        defer { original = nil; lastWriter = nil }
        guard lastWriter != nil, board.changeCount == generation else { return }
        Clipboard.restore(original ?? [], to: board, ifUnchangedSince: generation)
    }
}

@MainActor
final class PasteSequence {
    private let coordinator: PasteCoordinator
    private let id: UUID

    convenience init(board: NSPasteboard) { self.init(coordinator: PasteCoordinator(board: board)) }

    init(coordinator: PasteCoordinator) {
        self.coordinator = coordinator
        id = coordinator.begin()
    }

    func stage(_ text: String) -> Bool { coordinator.stage(text, for: id) }
    var ownsCurrentPaste: Bool { coordinator.ownsPaste(id) }
    func finish() { coordinator.finish(id) }
}

@MainActor
enum Clipboard {
    @discardableResult
    static func copy(_ text: String, to board: NSPasteboard = .general) -> Bool {
        board.prepareForNewContents(with: .currentHostOnly)
        return board.setString(text, forType: .string)
    }

    static func readAllowed(_ board: NSPasteboard) -> Bool {
        if #available(macOS 15.4, *) { return board.accessBehavior == .alwaysAllow }
        return true
    }

    static func snapshotIfAllowed(_ board: NSPasteboard) -> [NSPasteboardItem]? {
        // Avoid surprising the user with a clipboard-read prompt for dictation.
        guard readAllowed(board) else { return nil }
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
