import AppKit
import AVFoundation
import CoreAudio

enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Claude Whisper.log")
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func write(_ line: String) {
        let entry = "\(formatter.string(from: Date())) \(line)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(entry.utf8))
            try? handle.close()
        } else {
            try? Data(entry.utf8).write(to: url)
        }
    }
}

/// The start, stop and improve cues come from the chosen sound set (`<set>-start.wav`,
/// `<set>-stop.wav`, `<set>-improve.wav`, made by tools/make-sounds.py); any other name is a macOS
/// system sound such as "Basso".
enum Sound {
    static func play(_ name: String) {
        guard Preferences.shared.playSounds else { return }
        let set = Preferences.shared.soundSet.rawValue
        switch name {
        case "press": play(file: "\(set)-start")
        case "stop": play(file: "\(set)-stop")
        case "improve": play(file: "\(set)-improve")
        default: NSSound(named: name)?.play()
        }
    }

    /// Plays a set's start cue, for trying sets in Settings.
    static func preview(_ set: SoundSet) { play(file: "\(set.rawValue)-start") }

    /// Sounds still playing are kept here; an NSSound that nothing holds can be freed and go
    /// silent before it is heard.
    private static var playing: [NSSound] = []

    private static func play(file: String) {
        guard let url = Bundle.main.url(forResource: file, withExtension: "wav"),
              let sound = NSSound(contentsOf: url, byReference: true) else {
            return Log.write("missing sound \(file)")
        }
        playing.removeAll { !$0.isPlaying }
        playing.append(sound)
        // Loudness is heard logarithmically, so the slider is curved: its lower half gets very quiet.
        sound.volume = Float(pow(Preferences.shared.soundVolume, 2.5))
        if !sound.play() { Log.write("could not play \(file)") }
    }
}

/// Whether the default microphone is recording. Claude Code opens it once it is really
/// listening, so this tells a successful start from a press Claude ignored.
enum Microphone {
    static func isRunning() -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return false }
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        var running = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }

    /// The apps other than this one recording from a microphone (bundle ids): a call app during a
    /// call. Processes without a bundle (the Claude Code session, command line tools) and the
    /// system's own listeners (Siri) don't count. Nil when macOS doesn't say.
    static func otherAppsRecording() -> Set<String>? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        return Set(processes.compactMap { process -> String? in
            var input = UInt32(0), pid = pid_t(0)
            var bundle: Unmanaged<CFString>?
            guard read(process, kAudioProcessPropertyIsRunningInput, &input), input != 0,
                  read(process, kAudioProcessPropertyPID, &pid), pid != me,
                  read(process, kAudioProcessPropertyBundleID, &bundle),
                  let id = bundle?.takeRetainedValue() as String?, !id.isEmpty
            else { return nil }
            return ["com.apple.corespeech", "com.apple.siri", "com.apple.assistant"].contains { id.hasPrefix($0) } ? nil : id
        })
    }

    private static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) == noErr
        }
    }
}

/// Hands the text to whichever app has focus: pastes it (optionally pressing Return after, to
/// send a chat message) and puts the previous clipboard back, or only copies it.
enum Paster {
    static func deliver(_ text: String, as action: OutputAction, restoreClipboard: Bool) {
        let board = NSPasteboard.general
        let saved = restoreClipboard && action != .copy ? snapshot(board) : nil
        put(text, on: board, temporary: saved != nil)
        guard action != .copy else { return }

        Log.write("paste keystroke to \(target())")
        press(9, flags: .maskCommand) // V
        if action == .pasteAndReturn { DispatchQueue.main.asyncAfter(deadline: .now() + returnDelay, execute: pressReturn) }
        guard let saved else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            board.clearContents()
            if !saved.isEmpty { board.writeObjects(saved) }
        }
    }

    /// `temporary` text is there only for the paste, and is marked so that clipboard managers leave it
    /// out of their history (nspasteboard.org): they look more often than it is taken off again.
    static func put(_ text: String, on board: NSPasteboard, temporary: Bool) {
        board.clearContents()
        board.setString(text, forType: .string)
        guard temporary else { return }
        for marker in ["TransientType", "ConcealedType"] {
            board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.\(marker)"))
        }
    }

    /// Where the keystroke goes, for the log: the frontmost app and, when it differs, the app with
    /// keyboard focus (a menu still open, or the app switcher, can take the keystroke instead).
    private static func target() -> String {
        let front = NSWorkspace.shared.frontmostApplication
        let frontName = front.map { "\($0.localizedName ?? "?") (\($0.bundleIdentifier ?? "?"))" } ?? "none"
        var value: CFTypeRef?
        var pid: pid_t = 0
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID(),
              AXUIElementGetPid(value as! AXUIElement, &pid) == .success
        else { return "\(frontName), keyboard focus unknown" }
        guard pid != front?.processIdentifier else { return frontName }
        let focused = NSRunningApplication(processIdentifier: pid)
        return "\(frontName), but keyboard focus in \(focused?.localizedName ?? "pid \(pid)") (\(focused?.bundleIdentifier ?? "?"))"
    }

    /// How long after the paste Return goes out, so the app has taken the text first.
    static let returnDelay: TimeInterval = 0.08

    static func pressReturn() { press(36, flags: []) }

    private static func snapshot(_ board: NSPasteboard) -> [NSPasteboardItem] {
        board.pasteboardItems?.map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        } ?? []
    }

    private static func press(_ key: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }
}

/// The two permissions Claude Whisper needs, for the Settings window to show and link to.
/// Accessibility also covers seeing the keys: macOS lets an app it trusts there use an active event
/// tap, so Input Monitoring is never asked for.
enum Permission: String, CaseIterable, Identifiable {
    case accessibility, microphone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .microphone: return "Microphone"
        }
    }

    var purpose: String {
        switch self {
        case .accessibility: return "Sees the dictation key and pastes the text into the app you are in."
        case .microphone: return "Lets the hidden Claude session hear you."
        }
    }

    var isGranted: Bool {
        switch self {
        case .accessibility: return AXIsProcessTrusted()
        case .microphone: return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        }
    }

    /// Asks macOS once, which also adds Claude Whisper to the list in System Settings, then opens that
    /// pane, since a refused permission can only be turned on there. Accessibility doesn't always
    /// list the app (after an update changed its signature, say), so Finder opens beside it with the
    /// app selected, ready to be dragged in.
    func openSettings() {
        switch self {
        case .accessibility:
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                return AVCaptureDevice.requestAccess(for: .audio) { _ in }
            }
        }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(pane)")!)
        if self == .accessibility {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            }
        }
    }

    private var pane: String {
        switch self {
        case .accessibility: return "Privacy_Accessibility"
        case .microphone: return "Privacy_Microphone"
        }
    }
}

/// One-time move from the app's old name (Shepit): copies its settings and history, so a rename
/// does not lose them. Runs before anything reads the preferences.
enum Migration {
    static func fromShepit() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "migratedFromShepit") else { return }
        defer { defaults.set(true, forKey: "migratedFromShepit") }
        if let old = defaults.persistentDomain(forName: "local.viachm.shepit") {
            for (key, value) in old where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
            Log.write("migrated \(old.count) settings from Shepit")
        }
        let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let oldHistory = support.appendingPathComponent("Shepit/history.json")
        let newDir = support.appendingPathComponent("Claude Whisper")
        let newHistory = newDir.appendingPathComponent("history.json")
        if FileManager.default.fileExists(atPath: oldHistory.path), !FileManager.default.fileExists(atPath: newHistory.path) {
            try? FileManager.default.createDirectory(at: newDir, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: oldHistory, to: newHistory)
        }
    }
}
