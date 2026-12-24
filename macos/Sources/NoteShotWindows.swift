/// A window, or a whole screen, Note Taker can take screenshots of. No AppKit, so the choice runs
/// in the tests.
struct ShotWindow: Equatable, Identifiable {
    /// The window server's id (CGWindowID), or a screen's CGDirectDisplayID.
    let id: UInt32
    /// The app's name, as the menu shows it ("Screen" for a screen).
    let app: String
    let bundleID: String
    /// The window's title, or the screen's name.
    let title: String
    let width: Double
    let height: Double
    /// Top-left corner, in the window server's coordinates (top-left of the main screen).
    var x: Double = 0
    var y: Double = 0
    /// A whole screen (display), not one window.
    var isScreen = false

    var label: String { title.isEmpty ? app : "\(app) — \(title)" }
}

/// Which window shows the call, and whether it still does.
enum ShotWindows {
    /// Words in a window title that say it is a call (whole words: "Meeting notes" is not Meet).
    static let callWords: Set<String> = ["meet", "zoom", "teams", "webex", "huddle", "facetime", "whereby", "jitsi"]

    static let browsers: Set<String> = ["com.google.Chrome", "com.apple.Safari", "company.thebrowser.Browser",
                                        "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.Browser",
                                        "com.vivaldi.Vivaldi", "com.operasoftware.Opera"]

    static func looksLikeCall(_ title: String) -> Bool { score(title) > 0 }

    /// How surely a title is a call's window: 2 for a meeting itself ("Meet - …", "Zoom Meeting",
    /// a Teams meeting, a huddle), 1 for a call app's other windows, 0 for its chat and home windows
    /// and for anything else.
    static func score(_ title: String) -> Int {
        let lower = title.lowercased()
        let words = Set(lower.split { !$0.isLetter }.map(String.init))
        if lower.hasPrefix("chat |") || lower.hasPrefix("activity |") || lower.contains("zoom workplace") { return 0 }
        if lower.hasPrefix("meet - ") || lower.hasPrefix("meet – ") || lower.contains("zoom meeting")
            || (words.contains("teams") && (words.contains("meeting") || words.contains("call")))
            || words.contains("huddle") || words.contains("facetime") { return 2 }
        return words.isDisjoint(with: callWords) ? 0 : 1
    }

    /// The app behind a process that holds the microphone: browsers record from a helper
    /// ("com.google.Chrome.helper"), Safari from WebKit.
    static func app(ofRecorder bundleID: String) -> String {
        if bundleID.hasPrefix("com.apple.WebKit") { return "com.apple.Safari" }
        if let range = bundleID.range(of: ".helper", options: .caseInsensitive) { return String(bundleID[..<range.lowerBound]) }
        return bundleID
    }

    /// Whether a window belongs to `app`: its own, or a site installed from it as an app, whose
    /// window has a bundle id of its own ("com.google.Chrome.app.<id>" for Meet installed from
    /// Chrome) while the browser's helper holds the microphone.
    static func belongs(_ window: ShotWindow, to app: String) -> Bool {
        window.bundleID == app || window.bundleID.hasPrefix(app + ".app.")
    }

    /// The window of the app on the call (`micApps`, the bundle ids holding the microphone): the
    /// one whose title most surely is the call (see `score`), the largest of equals. None when no
    /// app is on a call.
    static func callWindow(in windows: [ShotWindow], micApps: Set<String>) -> ShotWindow? {
        let apps = Set(micApps.map(app(ofRecorder:)))
        let candidates = windows.filter { window in apps.contains { belongs(window, to: $0) } }
        return candidates.max { a, b in
            (score(a.title), a.width * a.height) < (score(b.title), b.width * b.height)
        }
    }

    /// The call's window to start from: the call app's (see `callWindow`), else any window that
    /// surely is a call (a meeting itself, `score` 2) when the app on the microphone isn't the
    /// call's (only Claude Whisper's own dictation, say). The largest of those.
    static func autoWindow(in windows: [ShotWindow], micApps: Set<String>) -> ShotWindow? {
        callWindow(in: windows, micApps: micApps)
            ?? windows.filter { score($0.title) >= 2 }.max { $0.width * $0.height < $1.width * $1.height }
    }

    /// Whether the chosen window still shows the call: a browser switched to another tab (mail,
    /// a bank) doesn't, until it is back on the tab it was chosen on or another call.
    static func showsCall(title: String, chosen: String, bundleID: String) -> Bool {
        !browsers.contains(bundleID) || title == chosen || looksLikeCall(title)
    }
}
