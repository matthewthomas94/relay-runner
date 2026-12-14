import AppKit

/// Pasting into the chat's text box (user, 2026-11-29): copied files attach
/// as they are, and a copied image, such as a screenshot, is saved as a PNG
/// and attached. Anything else is left to the text box's own paste.
enum AgentChatPaste {
    /// Where pasted images are kept, so the agent can still read them later.
    static var standardDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("relay-runner/chat-pastes", isDirectory: true)
    }

    /// The files to attach for what is on `pasteboard`, or nil when it holds
    /// no files or image and the text box should paste as usual.
    static func attachments(from pasteboard: NSPasteboard, imageDirectory: URL?) -> [URL]? {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty { return files }
        // Copied text can carry a picture of itself (PDF or RTFD); text wins.
        guard let directory = imageDirectory,
              pasteboard.string(forType: .string) == nil,
              NSImage.canInit(with: pasteboard),
              let image = NSImage(pasteboard: pasteboard),
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return nil }
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = folder.appendingPathComponent("Pasted image.png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: url)
        } catch {
            NSLog("[AgentChat] Pasted image could not be saved: \(error.localizedDescription)")
            return nil
        }
        return [url]
    }

    /// Whether `event` is Command-V with no other modifier.
    static func isPaste(_ event: NSEvent) -> Bool {
        event.type == .keyDown
            && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
            && event.charactersIgnoringModifiers == "v"
    }
}
