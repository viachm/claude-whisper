import Foundation

/// Tells from what Claude shows after the voice key is let go whether the transcript has settled in
/// its prompt. Kept free of the session so it can be tested alone.
enum TranscriptWait {
    /// What Claude shows while it turns the recording into text: "processing" until Claude Code
    /// 2.1.325, "Transcribing…" from 2.1.326 on.
    static let busy = ["processing", "Transcribing"]
    /// Stays on Claude's screen for about ten seconds and is drawn again with everything else, so a
    /// dictation made meanwhile shows it too: it never means by itself that there is no text.
    static let noSpeech = "No speech detected"

    static func sawBusy(_ since: String) -> Bool { busy.contains(where: since.contains) }
    static func sawNoSpeech(_ since: String) -> Bool { since.contains(noSpeech) }

    /// `since` is everything shown after the release, `lastChunk` the latest piece of it, `quiet` how
    /// long ago that came and `elapsed` how long ago the key was let go.
    static func isDone(since: String, lastChunk: String, quiet: TimeInterval, elapsed: TimeInterval) -> Bool {
        if elapsed > 20 { return true }
        if sawBusy(since) && !busy.contains(where: lastChunk.contains) && quiet > 0.15 { return true }
        // The notice can come in one piece with the last "Transcribing…", which then looks unfinished.
        if sawNoSpeech(since) { return quiet > 0.6 }
        return !sawBusy(since) && elapsed > 2.5 && quiet > 0.6
    }
}
