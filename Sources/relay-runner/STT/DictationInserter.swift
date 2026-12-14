import AppKit
import ApplicationServices

/// What happened to a finished dictation (RR-640).
enum DictationOutcome: Equatable {
    /// The words are at the cursor of the focused text field.
    case typed
    /// No text field had the cursor, so the words are on the clipboard.
    case copiedNoTextField
    /// Accessibility is not granted, so the words are on the clipboard.
    case copiedNeedsAccessibility

    /// The pill's brief confirmation.
    var pillTitle: String {
        switch self {
        case .typed: return "Typed"
        case .copiedNoTextField: return "Copied: no text field"
        case .copiedNeedsAccessibility: return "Copied: allow Accessibility in Settings > Permissions"
        }
    }

    /// The notch's brief label.
    var notchLabel: String {
        switch self {
        case .typed: return "Typed"
        case .copiedNoTextField, .copiedNeedsAccessibility: return "Copied"
        }
    }
}

/// Types a finished dictation at the cursor of the frontmost app's focused
/// text field. Accessibility inserts it first; if the field refuses, the
/// words are pasted and the user's clipboard is put back. Nothing is ever
/// sent: no Return is pressed.
struct DictationInserter {
    /// The focused text element, reduced to what insertion needs.
    struct Field {
        /// Replaces the selection (or inserts at the caret) through
        /// Accessibility. False when the field refused or ignored it.
        var insertSelectedText: (String) -> Bool
    }

    /// The clipboard, reduced to what the paste fallback needs.
    struct Pasteboard {
        typealias Snapshot = [[(NSPasteboard.PasteboardType, Data)]]
        var snapshot: () -> Snapshot
        var restore: (Snapshot) -> Void
        var writeString: (String) -> Void
        var changeCount: () -> Int
    }

    var accessibilityTrusted: () -> Bool
    var focusedField: () -> Field?
    var pasteboard: Pasteboard
    /// Posts Command-V to the frontmost app.
    var postPaste: () -> Bool
    /// Runs the clipboard restore once the target app has read the paste.
    var afterPaste: (@escaping () -> Void) -> Void

    /// How long the target app gets to read a pasted dictation before the
    /// clipboard is put back.
    static let pasteRestoreDelay: TimeInterval = 0.5

    func insert(_ text: String) -> DictationOutcome {
        guard accessibilityTrusted() else {
            pasteboard.writeString(text)
            return .copiedNeedsAccessibility
        }
        guard let field = focusedField() else {
            pasteboard.writeString(text)
            return .copiedNoTextField
        }
        if field.insertSelectedText(text) { return .typed }

        // Paste fallback: the user's clipboard comes back afterwards, unless
        // something else replaced the dictation on it meanwhile.
        let saved = pasteboard.snapshot()
        pasteboard.writeString(text)
        let written = pasteboard.changeCount()
        guard postPaste() else { return .copiedNoTextField }
        afterPaste { [pasteboard] in
            guard pasteboard.changeCount() == written else { return }
            pasteboard.restore(saved)
        }
        return .typed
    }
}

extension DictationInserter {
    static let live = DictationInserter(
        accessibilityTrusted: { AXIsProcessTrusted() },
        focusedField: { liveFocusedField() },
        pasteboard: .general,
        postPaste: {
            let commandV: CGKeyCode = 9
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: commandV, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: commandV, keyDown: false)
            else { return false }
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            return true
        },
        afterPaste: { restore in
            DispatchQueue.main.asyncAfter(deadline: .now() + pasteRestoreDelay, execute: restore)
        }
    )

    static let textRoles: Set<String> = [
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXComboBoxRole as String,
        "AXSearchField",
    ]

    /// The system-wide focused element when it takes text: a text role, or
    /// any element whose selected text can be set (web and custom editors).
    private static func liveFocusedField() -> Field? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 1.0)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 1.0)

        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        var settable = DarwinBoolean(false)
        let canSetSelection = AXUIElementIsAttributeSettable(
            element, kAXSelectedTextAttribute as CFString, &settable
        ) == .success && settable.boolValue
        guard canSetSelection || (role as? String).map(textRoles.contains) == true else { return nil }

        return Field(insertSelectedText: { text in
            let before = stringValue(of: element)
            guard AXUIElementSetAttributeValue(
                element, kAXSelectedTextAttribute as CFString, text as CFString
            ) == .success else { return false }
            // Some fields report success without inserting. A readable value
            // that did not change means the words are not there.
            if let before, let after = stringValue(of: element), after == before { return false }
            return true
        })
    }

    private static func stringValue(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }
}

extension DictationInserter.Pasteboard {
    static var general: Self {
        let board = NSPasteboard.general
        return Self(
            snapshot: {
                (board.pasteboardItems ?? []).map { item in
                    item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
                }
            },
            restore: { saved in
                board.clearContents()
                let items = saved.map { entries -> NSPasteboardItem in
                    let item = NSPasteboardItem()
                    for (type, data) in entries { item.setData(data, forType: type) }
                    return item
                }
                if !items.isEmpty { board.writeObjects(items) }
            },
            writeString: { text in
                board.clearContents()
                board.setString(text, forType: .string)
            },
            changeCount: { board.changeCount }
        )
    }
}
