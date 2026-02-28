import AppKit

// MARK: - Entry Point

let timestamp = Int(Date().timeIntervalSince1970)
let tempPath = "/tmp/blurshot_\(timestamp).png"

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
process.arguments = ["-i", tempPath]

do {
    try process.run()
    process.waitUntilExit()
} catch {
    fputs("screencapture failed: \(error)\n", stderr)
    exit(1)
}

guard FileManager.default.fileExists(atPath: tempPath),
      let image = NSImage(contentsOfFile: tempPath) else {
    try? FileManager.default.removeItem(atPath: tempPath)
    if process.terminationStatus != 0 {
        fputs("Capture failed. If you just granted screen recording permission, run blurshot again.\n", stderr)
        fputs("(macOS requires a restart of the app after granting permission.)\n", stderr)
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = BlurShotApp(image: image, tempPath: tempPath)
app.delegate = delegate
app.run()

// MARK: - App Delegate

class BlurShotApp: NSObject, NSApplicationDelegate {
    let image: NSImage
    let tempPath: String
    var window: NSWindow?

    init(image: NSImage, tempPath: String) {
        self.image = image
        self.tempPath = tempPath
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let screen = NSScreen.main!
        let screenFrame = screen.visibleFrame
        let padding: CGFloat = 40

        // Scale image to fit screen with padding
        let imageSize = image.size
        let maxWidth = screenFrame.width - padding * 2
        let maxHeight = screenFrame.height - padding * 2
        let scale = min(maxWidth / imageSize.width, maxHeight / imageSize.height, 1.0)
        let windowWidth = imageSize.width * scale
        let windowHeight = imageSize.height * scale

        let windowRect = NSRect(
            x: screenFrame.midX - windowWidth / 2,
            y: screenFrame.midY - windowHeight / 2,
            width: windowWidth,
            height: windowHeight
        )

        let window = KeyableWindow(
            contentRect: windowRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = NSColor.black.withAlphaComponent(0.85)
        window.hasShadow = true
        window.isMovableByWindowBackground = false

        let view = BlurShotView(
            frame: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight),
            image: image,
            scale: scale,
            tempPath: tempPath
        )
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)

        self.window = window

        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Key-Accepting Borderless Window

class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - Canvas View

class BlurShotView: NSView {
    var image: NSImage
    let scale: CGFloat
    let tempPath: String

    var selectionStart: NSPoint?
    var selectionRect: NSRect?
    var isDragging = false

    init(frame: NSRect, image: NSImage, scale: CGFloat, tempPath: String) {
        self.image = image
        self.scale = scale
        self.tempPath = tempPath
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        image.draw(in: bounds)

        if let rect = selectionRect {
            NSColor.white.withAlphaComponent(0.3).setFill()
            NSBezierPath(rect: rect).fill()

            let dashPath = NSBezierPath(rect: rect)
            dashPath.lineWidth = 2.0
            dashPath.setLineDash([6, 4], count: 2, phase: 0)
            NSColor.white.setStroke()
            dashPath.stroke()
        }
    }

    // MARK: Mouse Handling

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        selectionStart = point
        selectionRect = nil
        isDragging = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, let start = selectionStart else { return }
        let current = convert(event.locationInWindow, from: nil)
        selectionRect = NSRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        isDragging = false
    }

    // MARK: Keyboard Handling

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        switch event.keyCode {
        case 36: // Enter
            applyBlurToSelection()

        case 53: // Escape
            let saveMode = ProcessInfo.processInfo.environment["BLURSHOT_SAVE"] ?? "clipboard"
            if saveMode == "file" {
                saveToFile()
            } else {
                copyToClipboard()
            }
            cleanup()
            NSApp.terminate(nil)

        case 1 where flags.contains(.command) && flags.contains(.shift):
            // Cmd+Shift+S -> save to file
            saveToFile()

        case 1 where flags.contains(.command):
            // Cmd+S -> default action (clipboard unless BLURSHOT_SAVE=file)
            let saveMode = ProcessInfo.processInfo.environment["BLURSHOT_SAVE"] ?? "clipboard"
            if saveMode == "file" {
                saveToFile()
            } else {
                copyToClipboard()
            }

        case 8 where flags.contains(.command):
            // Cmd+C -> clipboard
            copyToClipboard()

        default:
            super.keyDown(with: event)
        }
    }

    // MARK: - Actions

    func applyBlurToSelection() {
        guard let viewRect = selectionRect else { return }

        // Convert view coordinates to image coordinates
        let imageSize = image.size
        let scaleX = imageSize.width / bounds.width
        let scaleY = imageSize.height / bounds.height
        let imageRect = NSRect(
            x: viewRect.origin.x * scaleX,
            y: viewRect.origin.y * scaleY,
            width: viewRect.width * scaleX,
            height: viewRect.height * scaleY
        )

        image = applyBlur(to: image, in: imageRect, radius: 30)
        selectionRect = nil
        needsDisplay = true
    }

    func copyToClipboard() {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let pngData = bitmap.representation(using: .png, properties: [:]) else { return }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(pngData, forType: .png)
        pasteboard.setData(tiff, forType: .tiff)

        showFeedback("Copied to clipboard")
    }

    func saveToFile() {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd_HH.mm.ss"
        let filename = "BlurShot_\(dateFormatter.string(from: Date())).png"
        let desktopURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop")
            .appendingPathComponent(filename)

        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let pngData = bitmap.representation(using: .png, properties: [:]) else { return }

        do {
            try pngData.write(to: desktopURL)
            showFeedback("Saved to ~/Desktop/\(filename)")
        } catch {
            showFeedback("Save failed: \(error.localizedDescription)")
        }
    }

    func showFeedback(_ message: String) {
        let label = NSTextField(labelWithString: message)
        label.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        label.textColor = .white
        label.backgroundColor = NSColor.black.withAlphaComponent(0.7)
        label.isBezeled = false
        label.drawsBackground = true
        label.alignment = .center
        label.sizeToFit()
        label.frame = NSRect(
            x: (bounds.width - label.frame.width - 20) / 2,
            y: 20,
            width: label.frame.width + 20,
            height: label.frame.height + 10
        )
        label.wantsLayer = true
        label.layer?.cornerRadius = 6
        addSubview(label)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            label.removeFromSuperview()
        }
    }

    func cleanup() {
        try? FileManager.default.removeItem(atPath: tempPath)
    }

    // MARK: - Pixelation Redaction

    /// Pixelate a rectangular region by downscaling to tiny size then upscaling
    /// with nearest-neighbor interpolation. This destroys all detail and is
    /// irreversible — the original pixel data is gone, not just obscured.
    func applyBlur(to image: NSImage, in rect: NSRect, radius: CGFloat) -> NSImage {
        let blockSize: CGFloat = 12
        let tinyW = max(1, Int(rect.width / blockSize))
        let tinyH = max(1, Int(rect.height / blockSize))

        // Downscale the selection region into a tiny image
        let tiny = NSImage(size: NSSize(width: tinyW, height: tinyH))
        tiny.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(
            in: NSRect(x: 0, y: 0, width: tinyW, height: tinyH),
            from: rect,
            operation: .copy,
            fraction: 1.0
        )
        tiny.unlockFocus()

        // Redraw the full image with the pixelated region composited on top
        let output = NSImage(size: image.size)
        output.lockFocus()
        image.draw(
            in: NSRect(origin: .zero, size: image.size),
            from: NSRect(origin: .zero, size: image.size),
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.current?.imageInterpolation = .none
        tiny.draw(
            in: rect,
            from: NSRect(origin: .zero, size: tiny.size),
            operation: .copy,
            fraction: 1.0
        )
        output.unlockFocus()

        return output
    }
}
