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

/// Types a finished dictation at the cursor of the frontmost app by pasting
/// it, then puts the user's clipboard back. Nothing is ever sent: no Return
/// is pressed.
///
/// A paste goes through the app's own input, so it lands the same way in a
/// native field, a web page's search box, an Electron app such as Slack and
/// Figma's canvas editor. Inserting through Accessibility did not: web
/// fields reported success without the words appearing, or the page never
/// saw them, and Electron apps expose no field at all until a screen reader
/// turns their accessibility on (user, 2026-12-15).
struct DictationInserter {
    /// What has the keyboard in the frontmost app, as far as Accessibility can tell.
    enum Focus: Equatable {
        /// A text field, area or editor.
        case text
        /// Nothing readable: an app that exposes no focused element, such as
        /// an Electron app, or one whose element says nothing either way.
        case unknown
        /// Something that clearly takes no text, such as a Finder list.
        case notText
    }

    /// The clipboard, reduced to what the paste needs.
    struct Pasteboard {
        typealias Snapshot = [[(NSPasteboard.PasteboardType, Data)]]
        var snapshot: () -> Snapshot
        var restore: (Snapshot) -> Void
        var writeString: (String) -> Void
        var changeCount: () -> Int
    }

    var accessibilityTrusted: () -> Bool
    var focus: () -> Focus
    var pasteboard: Pasteboard
    /// Posts Command-V to the frontmost app.
    var postPaste: () -> Bool
    /// Runs the clipboard restore once the target app has read the paste.
    var afterPaste: (@escaping () -> Void) -> Void

    /// How long the target app gets to read a pasted dictation before the
    /// clipboard is put back; Electron apps read it a beat late.
    static let pasteRestoreDelay: TimeInterval = 0.5

    func insert(_ text: String) -> DictationOutcome {
        // Posting Command-V to another app needs Accessibility too.
        guard accessibilityTrusted() else {
            pasteboard.writeString(text)
            return .copiedNeedsAccessibility
        }
        guard focus() != .notText else {
            pasteboard.writeString(text)
            return .copiedNoTextField
        }
        // The user's clipboard comes back afterwards, unless something else
        // replaced the dictation on it meanwhile.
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
        focus: { liveFocus() },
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

    /// Roles that never take typed text: with one of these focused the
    /// words are copied rather than pasted into, say, a Finder list.
    static let nonTextRoles: Set<String> = [
        kAXButtonRole as String, kAXCheckBoxRole as String, kAXRadioButtonRole as String,
        kAXListRole as String, kAXOutlineRole as String, kAXTableRole as String, kAXRowRole as String,
        kAXImageRole as String, kAXMenuRole as String, kAXMenuItemRole as String, kAXMenuBarRole as String,
        kAXSliderRole as String, kAXPopUpButtonRole as String, kAXTabGroupRole as String, "AXCell",
    ]

    static func focus(role: String?, selectedTextSettable: Bool) -> Focus {
        if selectedTextSettable || role.map(textRoles.contains) == true { return .text }
        if let role, nonTextRoles.contains(role) { return .notText }
        return .unknown
    }

    private static func liveFocus() -> Focus {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 1.0)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return .unknown }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 1.0)
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        var settable = DarwinBoolean(false)
        let canSetSelection = AXUIElementIsAttributeSettable(
            element, kAXSelectedTextAttribute as CFString, &settable
        ) == .success && settable.boolValue
        return focus(role: role as? String, selectedTextSettable: canSetSelection)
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
