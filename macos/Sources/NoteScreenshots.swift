import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// The Screen Recording permission screenshots need. Nothing asks for it on its own: the note
/// window's "Allow screenshots" does.
enum ScreenshotAccess {
    private static let askedKey = "noteTakerScreenshotsAsked"

    static var granted: Bool { CGPreflightScreenCaptureAccess() }

    /// The macOS prompt the first time; after that macOS no longer asks, so Privacy & Security.
    static func request() {
        if UserDefaults.standard.bool(forKey: askedKey) {
            openSettings()
        } else {
            UserDefaults.standard.set(true, forKey: askedKey)
            if !CGRequestScreenCaptureAccess() { Log.write("note taker: screen recording not allowed (yet)") }
        }
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
}

/// Takes a screenshot of one screen (or one window) every 3 s while a note records and keeps the
/// ones that show something new (ShotDetector decides, on this Mac, from a 64×36 grayscale copy).
/// A screen is marked with a badge at its bottom that can be dragged to another screen; a window
/// with a badge in its corner. Claude Whisper's own windows are never in the screenshots.
/// Captures run on their own queue; the callbacks come on the main queue.
/// Unchecked: what the capture queue touches is only touched there (see "On `queue`").
final class NoteScreenshots: @unchecked Sendable {
    enum State: Equatable { case capturing, hidden, closed }

    static let interval: TimeInterval = 3
    /// The saved image's long side at most, enough to read a slide.
    static let maxSide: CGFloat = 1920

    var onShot: ((NoteShot) -> Void)?
    var onState: ((State) -> Void)?
    /// The screen badge was dragged to another screen (its display id).
    var onMoveToScreen: ((UInt32) -> Void)?

    private let started: Date
    private let directory: URL
    private let badge = WindowBadge()
    private let screenBadge = ScreenBadge()
    private let queue = DispatchQueue(label: "Claude Whisper screenshots", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var stopped = false
    private var paused = false
    private var choosing = 0
    /// What is captured, as the main thread knows it.
    private var current: ShotWindow?

    // On `queue`:
    private var detector = ShotDetector()
    private var window: ShotWindow?
    private var filter: SCContentFilter?
    private var busy = false
    private var skipped = false
    private var state: State?
    private var lastError: String?
    private var captured = 0
    private var saved = 0
    private var lastReport = Date()

    /// `directory` is the note's folder; images go to its `shots/`.
    init(started: Date, directory: URL) {
        self.started = started
        self.directory = directory
        screenBadge.onMove = { [weak self] id in self?.onMoveToScreen?(id) }
    }

    /// The screens, as the menu offers them.
    @MainActor static func screens() -> [ShotWindow] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.displayID else { return nil }
            let bounds = CGDisplayBounds(id)
            return ShotWindow(id: id, app: "Screen", bundleID: "", title: screen.localizedName,
                              width: bounds.width, height: bounds.height, x: bounds.minX, y: bounds.minY, isScreen: true)
        }
    }

    /// The screen with the pointer: where the user works, when no call shows where the call is.
    @MainActor static func pointerScreen() -> ShotWindow? {
        let point = NSEvent.mouseLocation
        let id = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }?.displayID
        let screens = screens()
        return screens.first { $0.id == id } ?? screens.first
    }

    /// The screen showing most of `window`, or the main one.
    @MainActor static func screen(of window: ShotWindow) -> ShotWindow? {
        let screens = screens()
        let frame = CGRect(x: window.x, y: window.y, width: window.width, height: window.height)
        func overlap(_ screen: ShotWindow) -> Double {
            let shared = frame.intersection(CGRect(x: screen.x, y: screen.y, width: screen.width, height: screen.height))
            return shared.isNull ? 0 : shared.width * shared.height
        }
        return screens.max { overlap($0) < overlap($1) }.flatMap { overlap($0) > 0 ? $0 : nil } ?? screens.first
    }

    /// The windows on screen that can be captured, Claude Whisper's own left out. Empty without
    /// the permission.
    static func windows() async -> [ShotWindow] {
        guard ScreenshotAccess.granted,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return [] }
        let me = Bundle.main.bundleIdentifier
        return content.windows.compactMap { window in
            guard window.windowLayer == 0, window.frame.width >= 200, window.frame.height >= 150,
                  let app = window.owningApplication, app.bundleIdentifier != me else { return nil }
            return ShotWindow(id: window.windowID, app: app.applicationName, bundleID: app.bundleIdentifier,
                              title: window.title ?? "", width: window.frame.width, height: window.frame.height,
                              x: window.frame.minX, y: window.frame.minY)
        }
    }

    /// Starts (or moves) capturing to `window` (or screen); its first settled frame with content is saved.
    func capture(_ window: ShotWindow) {
        choosing += 1
        let attempt = choosing
        Task { @MainActor in
            let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard !self.stopped, attempt == self.choosing else { return }
            let filter: SCContentFilter
            if window.isScreen {
                guard let content, let display = content.displays.first(where: { $0.displayID == window.id }) else {
                    Log.write("note taker: screenshots: screen \(window.label) is gone")
                    self.onState?(.closed)
                    return
                }
                let me = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
                filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
            } else {
                guard let found = content?.windows.first(where: { $0.windowID == window.id }) else {
                    Log.write("note taker: screenshots: window \(window.label) is gone")
                    self.onState?(.closed)
                    return
                }
                filter = SCContentFilter(desktopIndependentWindow: found)
            }
            // A call window's own picture (the faces) is not kept, nor a screen's as it was when
            // capturing started; a window chosen for what it shows (slides, a document) is, from
            // its first frame.
            let skipsFirst = window.isScreen || ShotWindows.looksLikeCall(window.title)
            self.queue.async {
                self.window = window
                self.filter = filter
                self.detector.restart(skipsFirst: skipsFirst)
                self.skipped = false
                self.state = nil
            }
            self.current = window
            guard !self.paused else { return }
            self.showBadge()
            self.startTimer()
            Log.write("note taker: screenshots of \(window.label), \(Int(window.width))×\(Int(window.height))")
        }
    }

    func pause() {
        paused = true
        stopTimer()
        hideBadges()
    }

    func resume() {
        paused = false
        guard !stopped else { return }
        queue.async {
            self.skipped = true
            self.state = nil
        }
        if current != nil {
            showBadge()
            startTimer()
        }
    }

    func stop() {
        stopped = true
        stopTimer()
        hideBadges()
        queue.async { self.window = nil; self.filter = nil }
    }

    private func showBadge() {
        guard let current else { return }
        if current.isScreen {
            badge.hide()
            screenBadge.show(on: current.id)
        } else {
            screenBadge.hide()
            badge.show(on: current.id)
        }
    }

    private func hideBadges() {
        badge.hide()
        screenBadge.hide()
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: Self.interval, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    // MARK: On `queue`

    private func tick() {
        guard !busy, let window, let filter else { return }
        guard let bounds = window.isScreen ? screenBounds(window) : windowBounds(window) else { return }
        let configuration = SCStreamConfiguration()
        // Points to pixels (Retina), the long side at most maxSide.
        let scale = min(2, Self.maxSide / max(bounds.width, bounds.height, 1))
        configuration.width = max(64, Int(bounds.width * scale))
        configuration.height = max(36, Int(bounds.height * scale))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        // Without it the window is drawn at its size in points in the corner of a bigger, empty image.
        configuration.scalesToFit = true
        let taken = Date()
        busy = true
        Task {
            do {
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                self.queue.async {
                    self.busy = false
                    self.handle(image, taken: taken, window: window)
                }
            } catch {
                self.queue.async {
                    self.busy = false
                    let message = error.localizedDescription
                    if message != self.lastError { Log.write("note taker: screenshots: capture failed: \(message)") }
                    self.lastError = message
                }
            }
        }
    }

    /// A screen's size in points, or nil (and closed) once it is disconnected.
    private func screenBounds(_ screen: ShotWindow) -> CGRect? {
        var count: UInt32 = 0
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &displays, &count)
        guard displays.prefix(Int(count)).contains(screen.id) else {
            closed("the screen was disconnected")
            return nil
        }
        if skipped {
            detector.resume()
            skipped = false
        }
        set(.capturing)
        return CGDisplayBounds(screen.id)
    }

    private func closed(_ why: String) {
        set(.closed)
        window = nil
        filter = nil
        DispatchQueue.main.async { self.hideBadges() }
        Log.write("note taker: screenshots: \(why)")
    }

    /// The window's size in points while it shows the call, else nil (closed, hidden or another tab).
    private func windowBounds(_ window: ShotWindow) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(window.id)) as? [[String: Any]])?.first else {
            closed("the window closed")
            return nil
        }
        let title = info[kCGWindowName as String] as? String ?? window.title
        guard info[kCGWindowIsOnscreen as String] as? Bool == true else {
            skipped = true
            return nil
        }
        guard ShotWindows.showsCall(title: title, chosen: window.title, bundleID: window.bundleID) else {
            skipped = true
            set(.hidden)
            return nil
        }
        if skipped {
            detector.resume()
            skipped = false
        }
        set(.capturing)
        return (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
            ?? CGRect(x: 0, y: 0, width: window.width, height: window.height)
    }

    private func handle(_ image: CGImage, taken: Date, window: ShotWindow) {
        guard window.id == self.window?.id else { return }
        captured += 1
        lastError = nil
        if detector.add(Self.grid(image)) {
            let time = taken.timeIntervalSince(started)
            let file = "shots/" + String(format: "%.3f", time) + ".heic"
            let url = directory.appendingPathComponent(file)
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.write(image, to: url)
                saved += 1
                let shot = NoteShot(time: time, file: file, window: window.label)
                DispatchQueue.main.async { self.onShot?(shot) }
            } catch {
                Log.write("note taker: screenshots: can't save: \(error)")
            }
        }
        if Date().timeIntervalSince(lastReport) >= 30 {
            Log.write("note taker: screenshots \(captured) taken, \(saved) kept")
            captured = 0
            saved = 0
            lastReport = Date()
        }
    }

    private func set(_ state: State) {
        guard state != self.state else { return }
        self.state = state
        DispatchQueue.main.async { self.onState?(state) }
    }

    /// The 64×36 grayscale copy ShotDetector compares.
    static func grid(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: ShotDetector.cells)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: ShotDetector.width, height: ShotDetector.height,
                                          bitsPerComponent: 8, bytesPerRow: ShotDetector.width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: ShotDetector.width, height: ShotDetector.height))
        }
        return pixels
    }

    struct WriteError: Error {}

    static func write(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil)
        else { throw WriteError() }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw WriteError() }
    }
}

/// Claude Whisper's icon with a red dot in the top-right corner of the window screenshots are taken of. It sits
/// just above that window, so other windows covering it cover the badge too, and it is never in
/// the screenshots (they show only the window's own pixels).
final class WindowBadge {
    static let size: CGFloat = 22
    static let inset: CGFloat = 6

    private var panel: NSPanel?
    private var timer: Timer?
    private var id = CGWindowID(0)

    func show(on id: UInt32) {
        self.id = CGWindowID(id)
        if panel == nil { panel = makePanel() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.update() }
        update()
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
    }

    private func update() {
        guard let panel else { return }
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              info[kCGWindowIsOnscreen as String] as? Bool == true,
              let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) })
        else { return panel.orderOut(nil) }
        // Window server bounds have their origin top-left of the main screen; AppKit's bottom-left.
        let top = NSScreen.screens.first?.frame.height ?? 0
        let frame = NSRect(x: bounds.maxX - Self.size - Self.inset, y: top - bounds.minY - Self.size - Self.inset,
                           width: Self.size, height: Self.size)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.order(.above, relativeTo: Int(id))
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.size, height: Self.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let icon = RecordingBadgeView(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        icon.toolTip = "Claude Whisper is taking screenshots of this window"
        panel.contentView = icon
        return panel
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

/// Claude Whisper's icon at the bottom of the screen screenshots are taken of, half transparent
/// until the pointer is on it. Dragged, it settles at the bottom left, middle or right, whichever
/// is nearest (kept for next time); dragged to another screen, the screenshots follow (`onMove`). It
/// floats over every window and space, and is never in the screenshots (Claude Whisper's own
/// windows are left out of them).
final class ScreenBadge {
    static let size: CGFloat = 26
    /// Above the Dock.
    static let inset: CGFloat = 10
    static let restingAlpha: CGFloat = 0.45

    /// Where along the bottom it sits.
    enum Place: String { case left, middle, right }
    static let placeKey = "noteTakerBadgePlace"

    var onMove: ((UInt32) -> Void)?
    private var panel: NSPanel?
    private var display: UInt32 = 0
    private var place = Place(rawValue: UserDefaults.standard.string(forKey: placeKey) ?? "") ?? .middle

    func show(on display: UInt32) {
        self.display = display
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(home(), display: true)
        panel.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }

    /// At the bottom of the screen, above the Dock: left, middle or right.
    private func home() -> NSRect {
        let screen = NSScreen.screens.first { $0.displayID == display } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let x = switch place {
        case .left: visible.minX + Self.inset * 2
        case .middle: visible.midX - Self.size / 2
        case .right: visible.maxX - Self.size - Self.inset * 2
        }
        return NSRect(x: x, y: visible.minY + Self.inset, width: Self.size, height: Self.size)
    }

    /// Let go: the screen under the pointer is the one captured now; the badge settles at its
    /// bottom, in the third of it the pointer is in.
    fileprivate func dropped() {
        let point = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) {
            let third = (point.x - screen.frame.minX) / screen.frame.width
            place = third < 1.0 / 3 ? .left : third > 2.0 / 3 ? .right : .middle
            UserDefaults.standard.set(place.rawValue, forKey: Self.placeKey)
            if let id = screen.displayID, id != display {
                display = id
                Log.write("note taker: screenshots: badge moved to another screen")
                onMove?(id)
            }
        }
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().setFrame(home(), display: true)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.size, height: Self.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.alphaValue = Self.restingAlpha
        let view = ScreenBadgeView(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        view.badge = self
        panel.contentView = view
        return panel
    }
}

private final class ScreenBadgeView: RecordingBadgeView {
    weak var badge: ScreenBadge?
    private var grab: (mouse: NSPoint, origin: NSPoint)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Claude Whisper is taking screenshots of this screen while it records. Drag it left or right along the bottom, or to another screen to take them there."
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { window?.animator().alphaValue = 1 }
    override func mouseExited(with event: NSEvent) {
        if grab == nil { window?.animator().alphaValue = ScreenBadge.restingAlpha }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        grab = (NSEvent.mouseLocation, window.frame.origin)
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grab, let window else { return }
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(x: grab.origin.x + mouse.x - grab.mouse.x, y: grab.origin.y + mouse.y - grab.mouse.y))
    }

    override func mouseUp(with event: NSEvent) {
        guard grab != nil else { return }
        grab = nil
        NSCursor.pop()
        badge?.dropped()
        window?.animator().alphaValue = ScreenBadge.restingAlpha
    }
}

/// Claude Whisper's icon as a rounded square, like an app icon, with a red dot on its top-right
/// corner, the way the menu bar icon shows a recording: what is under it is being recorded.
class RecordingBadgeView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        let icon = NSImageView(frame: bounds)
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.autoresizingMask = [.width, .height]
        icon.wantsLayer = true
        icon.layer?.cornerRadius = (frame.width * 0.23).rounded()
        icon.layer?.cornerCurve = .continuous
        icon.layer?.masksToBounds = true
        addSubview(icon)
        // On the rounded corner itself.
        let dot: CGFloat = (frame.width * 0.32).rounded()
        let corner = NSView(frame: NSRect(x: frame.width - dot, y: frame.height - dot, width: dot, height: dot))
        corner.wantsLayer = true
        corner.layer?.cornerRadius = dot / 2
        corner.layer?.backgroundColor = NSColor.systemRed.cgColor
        corner.layer?.borderColor = NSColor.white.cgColor
        corner.layer?.borderWidth = 1.5
        addSubview(corner)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The whole badge takes the mouse (dragging), not its parts.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
}
