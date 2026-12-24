import Foundation

// Tests for RefinerProtocol, Keywords, TranscriptWait, CleanupMode, ImproveKey, SessionSettings, Release and the Note Taker's notes. Plain swiftc (no Xcode project or package): run with ./test.sh.

var failures = 0

func check(_ condition: Bool, _ name: String, file: StaticString = #file, line: UInt = #line) {
    if condition {
        print("ok    \(name)")
    } else {
        failures += 1
        print("FAIL  \(name) (\(file):\(line))")
    }
}

func decode(_ line: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
}

// userMessage

do {
    let line = RefinerProtocol.userMessage(transcript: "е-е, привіт \"світ\"\nдругий рядок", app: "Slack")
    check(line.hasSuffix("\n") && line.dropLast().contains("\n") == false, "userMessage is a single JSON line")
    let message = decode(line)
    check(message?["type"] as? String == "user", "userMessage has type user")
    let inner = message?["message"] as? [String: Any]
    check(inner?["role"] as? String == "user", "userMessage has role user")
    check(inner?["content"] as? String == "<app>Slack</app>\n<transcript>е-е, привіт \"світ\"\nдругий рядок</transcript>",
          "userMessage wraps app and transcript, keeping quotes and newlines")
}

do {
    let content = (decode(RefinerProtocol.userMessage(transcript: "hi", app: nil))?["message"] as? [String: Any])?["content"] as? String
    check(content == "<transcript>hi</transcript>", "userMessage leaves out a missing app")
    let empty = (decode(RefinerProtocol.userMessage(transcript: "hi", app: ""))?["message"] as? [String: Any])?["content"] as? String
    check(empty == "<transcript>hi</transcript>", "userMessage leaves out an empty app name")
}

// outcome

check(RefinerProtocol.outcome(fromLine: #"{"type":"system","subtype":"init"}"#) == nil, "outcome ignores non-result events")
check(RefinerProtocol.outcome(fromLine: "not json") == nil, "outcome ignores lines that are not JSON")
check(RefinerProtocol.outcome(fromLine: #"{"type":"result","subtype":"success","is_error":false,"result":"<text>  Привіт, світ.\n</text>"}"#)
      == .text("Привіт, світ."), "outcome takes the text from its tags, trimmed")
check(RefinerProtocol.outcome(fromLine: #"{"type":"result","is_error":false,"result":"Привіт, світ."}"#)
      == .failed("no <text> in the answer"), "an answer without the tags is not used")
check(RefinerProtocol.finalText(in: "<text>Фронтенд, е-е, впав.</text>\n\nWait, that is not right: the filler should go.\n\n<text>Фронтенд впав.</text>")
      == "Фронтенд впав.", "only the last tagged text is used; thinking aloud is dropped")
check(RefinerProtocol.finalText(in: "<text>Рядок 1\nРядок 2</text>") == "Рядок 1\nРядок 2", "tagged text keeps its line breaks")
check(RefinerProtocol.finalText(in: "<text>не закрито") == nil, "an unclosed tag is not used")
check(RefinerProtocol.outcome(fromLine: #"{"type":"result","is_error":true,"result":"Not logged in"}"#)
      == .failed("Not logged in"), "outcome reports an error result")
check(RefinerProtocol.outcome(fromLine: #"{"type":"result","is_error":false,"result":"<text>  </text>"}"#)
      == .failed("empty result"), "outcome treats a blank result as a failure")

// arguments

do {
    let args = RefinerProtocol.arguments(model: .sonnet, language: "german")
    func value(after flag: String) -> String? {
        args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
    }
    check(args.first == "-p", "arguments run in print mode")
    check(value(after: "--model") == "sonnet", "arguments pass the chosen model")
    check(value(after: "--tools") == "", "arguments disable all tools")
    check(value(after: "--input-format") == "stream-json" && value(after: "--output-format") == "stream-json",
          "arguments use stream-json both ways")
    check(value(after: "--system-prompt") == RefinerProtocol.systemPrompt(language: "german"),
          "arguments pass the system prompt for the dictation language")
    check(args.contains("--no-session-persistence") && args.contains("--strict-mcp-config"),
          "arguments skip saved sessions and MCP servers")
}

do {
    let neutral = RefinerProtocol.systemPrompt(language: "")
    let ukrainian = RefinerProtocol.systemPrompt(language: "ukrainian")
    let german = RefinerProtocol.systemPrompt(language: "german")
    check(neutral.contains("never answer it"), "system prompt forbids answering the transcript")
    check(neutral.contains("apply the speaker's corrections"), "system prompt applies self-corrections")
    check(neutral.contains("Never translate"), "system prompt forbids translating")
    check(!neutral.contains("Speech recognition ran in"), "without a dictation language the prompt names none")
    check(german.contains("Speech recognition ran in German.") && ukrainian.contains("Speech recognition ran in Ukrainian."),
          "the prompt names the dictation language")
    check(ukrainian.contains("ой ні"), "Ukrainian dictation gets the Ukrainian examples")
    // Another language's examples pull the model into translating.
    check(![neutral, german, RefinerProtocol.systemPrompt(language: "russian")].contains { $0.contains("ой ні") || $0.contains("Ukrainian") },
          "other languages get no Ukrainian examples")
    check(!neutral.contains("Russian"), "the prompt assumes nothing about Russian")
}

// TranscriptWait
do {
    func done(_ since: String, last: String? = nil, quiet: TimeInterval = 0.2, elapsed: TimeInterval = 0.5) -> Bool {
        TranscriptWait.isDone(since: since, lastChunk: last ?? since, quiet: quiet, elapsed: elapsed)
    }
    // The notice of the dictation before, drawn again with this one's text.
    let stale = "давай зробимо так, щоб лінія рухалась Transcribing… чи щось типу такого. No speech detected."
    check(!done(stale, quiet: 0.05), "an old no-speech notice doesn't end a dictation being transcribed")
    check(!done(stale, quiet: 0.3), "nor a moment later")
    check(done(stale + " чи щось типу такого.", last: " чи щось типу такого."), "it is done once the text has settled")
    check(!done("No speech detected.", quiet: 0.2, elapsed: 0.2), "the old notice may come before the transcribing status")
    check(done("Transcribing… Try \"edit\" No speech detected.", last: "No speech detected."), "a real no-speech notice ends quickly")
    check(done("Transcribing… No speech detected.", quiet: 0.7, elapsed: 1), "also when it came together with the status")
    check(done("Transcribing… текст", last: "текст") && done("processing текст", last: "текст"), "a settled transcript is done")
    check(!done("Transcribing…", quiet: 1, elapsed: 2) && !done("текст", quiet: 1, elapsed: 2), "one still transcribed, or with no status yet, is not")
    check(done("текст", quiet: 1, elapsed: 2.6) && done("Transcribing…", quiet: 0, elapsed: 21), "the wait ends in any case")
}

// Names that only sound like a keyword
do {
    let names = ["Kubernetes", "Terraform", "SignalR", "Develop", "Vitest", "envelope", "DocuSign", "Pull Request"].map { Keyword(word: $0) }
    func fixed(_ text: String) -> String { Keywords.fix(text, names).text }
    for heard in ["кубернейтіс", "Cubernetis", "губернетіс", "кубернетесом", "Кубернетес", "kubernets"] {
        check(fixed("разом із \(heard), так?") == "разом із Kubernetes, так?", "\(heard) sounds like Kubernetes")
    }
    check(fixed("тераформ і докусайн, тера-форму") == "Terraform і DocuSign, Terraform", "so do other names, also split by a hyphen")
    for kept in ["гості винести сказати JSON Azure HTTPS", "signal, developer, develop, envelopes", "terraform-ui, з Terraform", "decision design signature",
                 "kubernets.com /kubernets @kubernets kubernets_1", "губернатор платформа трансформувати"] {
        check(fixed(kept) == kept, "left alone: \(kept)")
    }
    check(fixed("👍 кубернейтіс 👍") == "👍 Kubernetes 👍" && fixed("") == "", "the text around stays")
}

// MixedUpWords
do {
    let fix = MixedUpWords.fix
    check(fix("Чи можемо обмежити цей pull request?") == "Чи можемо вмержити цей pull request?", "a pull request is merged, not limited")
    check(fix("Глянь pull-request. Він обмежений? Обмеж його, обмежимо, обмежився") == "Глянь pull-request. Він вмержений? Обмеж його, вмержимо, вмержився",
          "in every form, anywhere in the dictation")
    check(fix("Обмежити цю гілку в develop") == "Вмержити цю гілку в develop", "the capital stays")
    for kept in ["Треба обмежити доступ до файлів", "У цьому pull request є обмеження", "В pull request треба обмежити цей доступ", ""] {
        check(fix(kept) == kept, "left alone: \(kept)")
    }
}

// Keywords

do {
    let list = [Keyword(word: "Grafana", heardAs: "Garfana, графан*, graph-ана, grafanna"), Keyword(word: "DocuSign", heardAs: "докусайн*"),
                Keyword(word: "PowerForm", heardAs: "power form"), Keyword(word: "Link", heardAs: "лінк"), Keyword(word: "RFC02", heardAs: "RFCO2"),
                Keyword(word: "Broken", heardAs: " , *, ")]
    func fixed(_ text: String) -> String { Keywords.fix(text, list).text }
    check(fixed("Чи графани це, чи RFCO2?") == "Чи Grafana це, чи RFC02?", "variants become the keyword")
    check(fixed("з докусайном, (Докусайн)") == "з DocuSign, (DocuSign)", "* takes any ending, whatever the capitals")
    check(fixed("для graph ана і Graph-ана") == "для Grafana і Grafana", "a space and a hyphen match each other")
    check(fixed("лінк, лінкор") == "Link, лінкор", "without * only whole words match")
    check(fixed("docusign і rfc02") == "DocuSign і RFC02", "capitals and digits inside a word are put right")
    check(fixed("this link") == "this link", "an ordinary word keeps its capitals")
    check(fixed("mail@docusign.com docusign.net/docusign") == "mail@docusign.com docusign.net/docusign", "addresses are left alone")
    check(fixed("Готово docusign.") == "Готово DocuSign.", "a full stop ends a word")
    check(Keywords.fix("DocuSign, Garfana", list).count == 1, "only changes are counted")
    check(Keywords.fix("текст 👍 Garfana 👍", list).text == "текст 👍 Grafana 👍", "emoji around a match survive")
    check(fixed("a * b, c") == "a * b, c" && Keywords.fix("x", []).text == "x", "empty variants match nothing")
    check(Keywords.fix("a.b c++", [Keyword(word: "Z", heardAs: "a.b"), Keyword(word: "Y", heardAs: "axb")]).text == "Z c++", "variants are not patterns")

    check(Keywords.hintBranch(list) == "Grafana-Docusign-Powerform-Link/RFC02-Broken", "the hint branch has the words without inner capitals")
    check(Keywords.hintBranch([Keyword(word: "General Task"), Keyword(word: "7b ~^: ..general")]) == "General-Task", "phrases are split, short and repeated words left out")
    check(Keywords.hintBranch([]) == nil && Keywords.hintBranch([Keyword(word: "..")]) == nil, "no keywords, no hints")
    check(Keywords.hintBranch((0..<90).map { Keyword(word: "word\($0)") })?.split { "-/".contains($0) }.count == Keywords.hintLimit, "hints stop at the limit")
    let long = Keywords.hintBranch((0..<90).map { Keyword(word: String(repeating: "ї", count: 28) + "\($0)") }) ?? ""
    check(!long.isEmpty && long.utf8.count < 900 && long.split(separator: "/").allSatisfy { $0.utf8.count <= 255 }, "the hint branch fits git's limits")

    let prompt = RefinerProtocol.systemPrompt(language: "", keywords: ["Grafana", "RFC02"])
    check(prompt.contains("Grafana, RFC02"), "the cleanup prompt lists the keywords")
    check(!RefinerProtocol.systemPrompt(language: "").contains("Keywords:"), "and says nothing about them when there are none")
}

// CleanupMode

check(!CleanupMode.off.improves(toggled: false) && !CleanupMode.off.improves(toggled: true),
      "cleanup Never ignores the improve key")
check(!CleanupMode.onShift.improves(toggled: false) && CleanupMode.onShift.improves(toggled: true),
      "cleanup on request runs only after the improve key")
check(CleanupMode.always.improves(toggled: false) && !CleanupMode.always.improves(toggled: true),
      "cleanup Always is skipped by the improve key")

// ImproveKey

do {
    // Raw CGEventFlags: generic Shift 0x20000, Control 0x40000, Option 0x80000, Command 0x100000;
    // device bits Left Shift 0x2, Right Shift 0x4, Left Control 0x1, Right Command 0x10.
    let none: [Int64: String] = [:]
    let shift = ImproveKey.eitherShift
    check(shift.isDown(keyCode: 56, flags: 0x20002) == true && shift.isDown(keyCode: 60, flags: 0x20004) == true,
          "either Shift counts, left or right")
    check(shift.isDown(keyCode: 56, flags: 0) == false, "Shift going up is seen as up")
    check(shift.isDown(keyCode: 59, flags: 0x40001) == nil, "another modifier is not the improve key")

    check(ImproveKey.record(keyCode: 59, flags: 0x40001, isKeyDown: false, taken: none)
          == .recorded(ImproveKey(keyCodes: [59])), "recording a modifier key keeps that key")
    check(ImproveKey.record(keyCode: 59, flags: 0, isKeyDown: false, taken: none) == .ignore,
          "a key going up while recording is ignored")
    check(ImproveKey.record(keyCode: 0, flags: 0, isKeyDown: true, taken: none) == .rejected(.notAModifier),
          "a letter is refused")
    check(ImproveKey.record(keyCode: 53, flags: 0, isKeyDown: true, taken: none) == .cancel, "Esc cancels recording")
    check(ImproveKey.record(keyCode: 57, flags: 0x10000, isKeyDown: false, taken: none) == .rejected(.capsLock),
          "Caps Lock is refused")
    check(ImproveKey.record(keyCode: 59, flags: 0x60003, isKeyDown: false, taken: none) == .rejected(.combination),
          "a key pressed together with another modifier is refused")
    // What Raycast's Hyper key makes of Right Command: Command+Control+Option, no device bit.
    check(ImproveKey.record(keyCode: 54, flags: 0x201c0000, isKeyDown: false, taken: none)
          == .rejected(.remapped("Right Command")), "a key rewritten by a Hyper key is refused")
    check(ImproveKey.record(keyCode: 61, flags: 0x80040, isKeyDown: false, taken: [61: "starts dictation"])
          == .rejected(.taken("Right Option", role: "starts dictation")), "the dictation key is refused")
    let leftControl = ImproveKey(keyCodes: [59])
    check(leftControl.display == "⌃ Left Control" && ImproveKey(keyCodes: [56]).display == "⇧ Left Shift",
          "a recorded key shows its symbol and side")
    check(shift.display == "⇧ Either Shift", "the default reads in the same style as a recorded Shift")
    let decoded = try? JSONDecoder().decode(ImproveKey.self, from: JSONEncoder().encode(leftControl))
    check(decoded == leftControl, "the improve key survives saving")
    let saved = Data(#"{"keyCodes":[56,60],"name":"Shift"}"#.utf8)
    check((try? JSONDecoder().decode(ImproveKey.self, from: saved)) == .eitherShift,
          "a key saved with the earlier stored name still loads as the default")
}

// SoloTap

do {
    var tap = SoloTap()
    check(!tap.key(down: true) && tap.key(down: false), "pressing and letting go of the key on its own is a tap")
    tap = SoloTap()
    _ = tap.key(down: true)
    tap.otherKey()
    check(!tap.key(down: false), "Shift held for a capital letter is not a tap")
    _ = tap.key(down: true)
    check(tap.key(down: false), "the next clean press is a tap again")
    tap = SoloTap()
    tap.otherKey()
    _ = tap.key(down: true)
    check(tap.key(down: false), "keys typed before the press don't spoil it")
    tap = SoloTap()
    check(!tap.key(down: false), "a release without a press is not a tap")
    _ = tap.key(down: true)
    tap.reset()
    check(!tap.key(down: false), "after a reset a pending press no longer counts")
}

// SessionSettings

do {
    let settings = decode(SessionSettings.json(language: "ukrainian"))
    let voice = settings?["voice"] as? [String: Any]
    // In tap mode the stopping press would send the dictation to Claude as a message.
    check(voice?["mode"] as? String == "hold", "hidden session uses hold mode")
    check(voice?["enabled"] as? Bool == true && voice?["autoSubmit"] as? Bool == false, "hidden session has voice on and never submits")
    check(settings?["language"] as? String == "ukrainian", "hidden session gets the dictation language")
    check(decode(SessionSettings.json(language: ""))?["language"] == nil, "hidden session keeps Claude's own language when none is chosen")
}

// AppVersion and Release

do {
    let v = { (s: String) in AppVersion(s)! }
    check(v("v0.1.10") > v("0.1.9"), "0.1.10 is newer than 0.1.9")
    check(v("0.2") == v("0.2.0"), "a missing last number counts as 0")
    check(!(v("0.1.9") < v("0.1.9")), "a version isn't newer than itself")
    check(v("1.0.0-beta") == v("1.0.0"), "a suffix after - is ignored")
    check(AppVersion("latest") == nil && AppVersion("") == nil && AppVersion("1..2") == nil, "non-versions are rejected")
    check(v("v0.1.9").description == "0.1.9", "description drops the v")
}

do {
    let json = """
        {"tag_name":"v0.1.10","html_url":"https://github.com/viachm/claude-whisper/releases/tag/v0.1.10","assets":[
          {"name":"Claude-Whisper-Windows.zip","browser_download_url":"https://example.com/w.zip","digest":null},
          {"name":"Claude-Whisper-macOS.zip","browser_download_url":"https://example.com/m.zip",
           "digest":"sha256:ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef0123456789"}]}
        """
    let release = try? JSONDecoder().decode(Release.self, from: Data(json.utf8))
    check(release?.version == AppVersion("0.1.10"), "release version comes from the tag")
    let mac = release?.asset(named: Release.macAsset)
    check(mac?.url.absoluteString == "https://example.com/m.zip", "the macOS zip is found by name")
    check(Release.sha256(fromDigest: mac?.digest) == "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789", "digest gives lowercase hex")
    check(Release.sha256(fromDigest: nil) == nil && Release.sha256(fromDigest: "sha512:00") == nil, "other digests are ignored")
}

// Note Taker: turns and plain text

do {
    let segments = [
        NoteSegment(speaker: .them, start: 4, text: "Sounds good."),
        NoteSegment(speaker: .me, start: 0, text: "Hi all."),
        NoteSegment(speaker: .me, start: 1.5, text: "Shall we start?"),
        NoteSegment(speaker: .them, start: 6, text: "Yes."),
    ]
    let turns = Note.turns(segments)
    check(turns.map(\.speaker) == [.me, .them], "records follow time order and a speaker's lines run together")
    let quick = [NoteSegment(speaker: .me, start: 0, end: 1, text: "Hi all."), NoteSegment(speaker: .me, start: 1.8, end: 3, text: "Shall we start?")]
    check(Note.turns(quick).map(\.text) == ["Hi all. Shall we start?"], "a line after a short breath joins the record with a space")
    let later = [NoteSegment(speaker: .me, start: 0, end: 1, text: "Hi all."), NoteSegment(speaker: .me, start: 7, end: 8, text: "Anyone?")]
    check(Note.turns(later).count == 2, "a line after a longer silence starts a new record")
    let long = String(repeating: "word ", count: 60)
    let chain = (0..<6).map { NoteSegment(speaker: .them, start: Double($0) * 12, end: Double($0) * 12 + 10, text: long) }
    check(Note.turns(chain).count == 1, "a long monologue stays one record")
    let live = Note.turns(segments, pending: [NoteSegment(speaker: .me, start: 8, text: "Great")])
    check(live.last?.pending == "Great" && live.last?.text == "", "text still being recognised gets its own record after the others")
    let joined = Note.turns(quick, pending: [NoteSegment(speaker: .me, start: 3.5, text: "And")])
    check(joined.count == 1 && joined.last?.pending == "And", "pending text right after joins the speaker's record")
    check(Note.turns([NoteSegment(speaker: .me, start: 0, text: "")]).isEmpty, "empty lines are left out")

    var note = Note(started: Date(timeIntervalSince1970: 0), locale: "en-US", segments: segments)
    note.ended = Date(timeIntervalSince1970: 600)
    let text = note.plainText()
    check(text.hasPrefix("Note Taker, ") && text.hasSuffix("Me: Hi all. Shall we start?\n\nThem: Sounds good. Yes."), "plain text is a heading and one paragraph per record")
    check(note.duration == 600, "duration runs from start to end")
    check(note.snippet == "Hi all. Shall we start?", "snippet is the first record")
    let decoded = try? JSONDecoder().decode(Note.self, from: JSONEncoder().encode(note))
    check(decoded == note, "a note survives saving and loading")
}

// Note Taker: improved transcript

do {
    let segments = [
        NoteSegment(speaker: .me, start: 0, end: 2, text: "hi rikwan"),
        NoteSegment(speaker: .them, start: 3, end: 6, text: "hi, can you hear me? yes I can"),
    ]
    var note = Note(started: Date(), locale: "en-US", segments: segments)
    let records = note.records
    check(NoteImproveProtocol.input(records) == "<transcript>\n[1] Me: hi rikwan\n[2] Them: hi, can you hear me? yes I can\n</transcript>", "records go to Claude numbered")
    let answer = #"{"is_error":false,"result":"[1] Anna: Hi Rick.\n[2] Speaker 1: Hi, can you hear me?\n[2] Speaker 2: Yes, I can.\nnoise line\n[9 Broken"}"#
    guard case .success(let parsed) = NoteImproveProtocol.parse(answer) else { check(false, "improved lines parse"); fatalError() }
    check(parsed[2]?.map(\.speaker) == ["Speaker 1", "Speaker 2"], "a record can be split between people")
    note.improved = NoteImproveProtocol.improved(parsed, records: records)
    check(note.lines.map(\.speaker) == ["Me", "Speaker 1", "Speaker 2"], "Me stays Me whatever Claude wrote")
    check(note.transcript == "Me: Hi Rick.\nSpeaker 1: Hi, can you hear me?\nSpeaker 2: Yes, I can.", "summaries and copies use the improved text")
    let partial = NoteImproveProtocol.improved([2: [NoteUtterance(speaker: "Anna", text: "Yes.")]], records: records)
    note.improved = partial
    check(note.lines.first?.text == "hi rikwan", "a record Claude left out keeps its text")
    check((try? NoteImproveProtocol.parse(#"{"result":"Sure, here it is"}"#).get()) == nil, "an answer without lines is not used")
    var split = Note(started: Date(), locale: "en-US", segments: [
        NoteSegment(speaker: .them, start: 10, end: 13, text: "can you hear me"),
        NoteSegment(speaker: .them, start: 14, end: 16, text: "yes I can hear you"),
    ])
    let turn = split.records[0]
    let starts = split.starts(of: turn, [NoteUtterance(speaker: "Speaker 1", text: "Can you hear me?"),
                                         NoteUtterance(speaker: "Speaker 2", text: "Yes, I can hear you.")])
    check(starts.count == 2 && starts[0] == 10 && abs(starts[1] - 13.6) < 0.01, "each person in a split record plays from where their words start")
    let oneLine = Note(started: Date(), locale: "en-US", segments: [
        NoteSegment(speaker: .them, start: 20, end: 30, text: "yep so chris this isn't something that needs a release"),
    ])
    let shared = oneLine.starts(of: oneLine.records[0], [NoteUtterance(speaker: "Chris", text: "Yep."),
                                                          NoteUtterance(speaker: "Holly", text: "So Chris, this isn't something that needs a release.")])
    check(shared[0] == 20 && shared[1] > 20.5 && shared[1] < 21.5, "two people in one recognised line start at their own words")
    split.segments = []
    check(split.starts(of: turn, [NoteUtterance(speaker: "A", text: "x"), NoteUtterance(speaker: "B", text: "y")]) == [10, 10],
          "without lines everyone plays from the record's start")

    // Continue adds records after a pause: only those (and any that grew) go to Claude again.
    note.improved = NoteImproveProtocol.improved(parsed, records: records)
    note.improvedLengths = Dictionary(uniqueKeysWithValues: records.map { ($0.id.uuidString, $0.text.count) })
    check(note.unimproved.isEmpty, "an improved transcript has nothing left to improve")
    note.pauses = [NotePause(start: 10, duration: 60)]
    note.segments.append(NoteSegment(speaker: .them, start: 75, end: 78, text: "so what about the release"))
    check(note.unimproved.map(\.text) == ["so what about the release"], "only the continued part is new")
    check(NoteImproveProtocol.input(note.unimproved, earlier: note.lines(before: note.unimproved[0].id)) ==
          "<earlier>\nMe: Hi Rick.\nSpeaker 1: Hi, can you hear me?\nSpeaker 2: Yes, I can.\n</earlier>\n<transcript>\n[1] Them: so what about the release\n</transcript>",
          "the improved start goes along as context")
    note.segments.append(NoteSegment(speaker: .them, start: 7, end: 8, text: "and more"))
    check(note.unimproved.count == 2, "a record that grew is improved again")
    note.improvedLengths = nil
    check(note.unimproved.count == 1, "notes improved before lengths were kept count as improved")

    // After the call: whether Claude's clean-up and summary still have to run.
    var raw = Note(started: Date(), locale: "en-US", segments: [NoteSegment(speaker: .me, start: 0, end: 2, text: "hi")])
    check(raw.needsProcessing(improves: true), "a note never cleaned up nor summarized needs it")
    check(!Note(started: Date(), locale: "en-US", segments: []).needsProcessing(improves: true), "an empty note doesn't")
    raw.summary = "Said hi."
    check(raw.needsProcessing(improves: true), "summarized but not cleaned up: still needs it")
    check(!raw.needsProcessing(improves: false), "unless cleaning up is off in Settings")
    raw.improved = Dictionary(uniqueKeysWithValues: raw.records.map { ($0.id.uuidString, [NoteUtterance(speaker: "Me", text: "Hi.")]) })
    check(!raw.needsProcessing(improves: true), "cleaned up and summarized: done")
    raw.summary = nil
    check(raw.needsProcessing(improves: false), "no summary: needs it")
}

// Note Taker: cleanup

do {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("notes-test-\(UUID().uuidString)")
    let store = NoteStore(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var old = Note(started: now.addingTimeInterval(-100 * 86400), locale: "en-US")
    old.ended = old.started.addingTimeInterval(600)
    var recent = Note(started: now.addingTimeInterval(-10 * 86400), locale: "en-US")
    recent.ended = recent.started.addingTimeInterval(600)
    try? store.save(old)
    try? store.save(recent)
    try? FileManager.default.createDirectory(at: store.audioDirectory(old.id), withIntermediateDirectories: true)
    check(store.prune(.never, now: now) == 0 && store.notes.count == 2, "Never keeps every note")
    check(store.prune(.year, now: now) == 0, "a year keeps notes from 100 days ago")
    check(store.prune(.threeMonths, now: now) == 1 && store.notes.map(\.id) == [recent.id], "3 months deletes older notes")
    check(!FileManager.default.fileExists(atPath: store.audioDirectory(old.id).path), "a deleted note's audio goes too")
    check(store.prune(.week, now: now, keeping: recent.id) == 0, "the note being recorded is kept")
    check(NoteRetention.current == .never || UserDefaults.standard.string(forKey: NoteRetention.key) != nil, "never is the default")
    try? FileManager.default.removeItem(at: directory)
}

// Note Taker: pauses

do {
    let segments = [
        NoteSegment(speaker: .me, start: 1, text: "Before."),
        NoteSegment(speaker: .me, start: 20, text: "After."),
        NoteSegment(speaker: .them, start: 25, text: "Hi."),
    ]
    let items = Note.items(segments, pauses: [NotePause(start: 10, duration: 5)])
    check(items.count == 4, "a pause splits the conversation")
    if case .pause = items[1], case .turn(let after) = items[2] {
        check(after.text == "After.", "a pause ends the turn it falls in")
    } else {
        check(false, "the pause sits between the turns around it")
    }
    var note = Note(started: Date(timeIntervalSince1970: 0), locale: "en-US")
    note.ended = Date(timeIntervalSince1970: 100)
    note.pauses = [NotePause(start: 10, duration: 30)]
    check(note.duration == 70, "the length leaves pauses out")
    check(note.audioTime(5) == 5 && note.audioTime(25) == 10 && note.audioTime(60) == 30, "audio time leaves out the pauses before it")
    check(NoteSummaryProtocol.arguments(model: .opus).contains("opus"), "the chosen model is used")
    for arguments in [NoteSummaryProtocol.arguments(model: .sonnet), NoteAskProtocol.arguments(model: .sonnet), NoteImproveProtocol.arguments(model: .sonnet)] {
        check(arguments[arguments.firstIndex(of: "--tools")! + 1] == "" && !arguments.contains("--add-dir"), "Claude gets no tools and no folders")
    }
}

// Note Taker: Claude's title, summary and answers

do {
    let ok = #"{"type":"result","is_error":false,"result":"<title>\"Release plan.\"</title>\n<summary>\nWe split the release.\n\n### Decisions\n- Ship Tuesday\n</summary>"}"#
    if case .success(let r) = NoteSummaryProtocol.parse(ok) {
        check(r.title == "Release plan", "summary title loses quotes and the trailing period")
        check(r.summary.hasPrefix("We split the release.") && r.summary.hasSuffix("- Ship Tuesday"), "summary is the text inside its tags")
    } else {
        check(false, "a tagged answer parses")
    }
    if case .failure(let error) = NoteSummaryProtocol.parse(#"{"type":"result","is_error":true,"result":"Not logged in"}"#) {
        check(error.reason == "Not logged in", "a Claude error is reported")
    } else {
        check(false, "a Claude error is reported")
    }
    check((try? NoteSummaryProtocol.parse(#"{"result":"no tags"}"#).get()) == nil, "an answer without tags is not used")
    check(NoteSummaryProtocol.input(transcript: "Me: Привіт", language: "uk").hasPrefix("The call was in Ukrainian: write the title and the summary in Ukrainian.\n<transcript>"),
          "the summary is asked for in the call's language")
    check(NoteSummaryProtocol.input(transcript: "Me: Hi", language: "en-US").hasPrefix("The call was in English"), "an Apple locale names its language")
    check(NoteSummaryProtocol.input(transcript: "Me: Hi", language: "auto").hasPrefix("<transcript>"), "an undetected language is left to Claude")
    check(NoteAskProtocol.parse(#"{"is_error":false,"result":"  You missed nothing. "}"#) == .success("You missed nothing."), "an answer is the trimmed result")
    check(NoteAskProtocol.input(transcript: "Me: hi", question: "Q") == "<transcript>\nMe: hi\n</transcript>\n<question>Q</question>", "a question carries the transcript")
    var note = Note(started: Date(), locale: "en-US")
    note.title = "Claude's"
    check(note.displayTitle == "Claude's", "Claude's title is shown")
    note.name = "Mine"
    check(note.displayTitle == "Mine" && note.summaryText == nil, "the user's title wins")
    note.summary = "Text"
    check(note.summaryText == "# Mine\n\nText", "the copied summary has the title as its heading")
    let old = #"{"id":"6F1B1E2A-0000-4000-8000-000000000000","started":"2026-11-12T10:00:00Z","locale":"en-US","segments":[]}"#
    let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
    check((try? d.decode(Note.self, from: Data(old.utf8)))?.summary == nil, "notes saved before titles and summaries still load")
}

// Note Taker's languages and how its audio is cut into utterances for Parakeet

do {
    check(NoteLanguage.usesParakeet("uk") && NoteLanguage.usesParakeet("auto") && NoteLanguage.usesParakeet("en"),
          "Ukrainian, English and automatic use Parakeet")
    check(!NoteLanguage.usesParakeet("en-US") && !NoteLanguage.usesParakeet("ja-JP"),
          "Apple locales (and notes saved before Parakeet) use Apple's recogniser")
    check(NoteLanguage.hint("auto") == nil && NoteLanguage.hint("uk") == "uk", "automatic gives Parakeet no hint")
    check(NoteLanguage.appleOnly(["en-US", "ja-JP", "uk-UA", "de-DE"]) == ["ja-JP"],
          "only languages Parakeet lacks are offered with Apple's recogniser")
    check(NoteLanguage.title("auto") == "Automatic", "automatic has a name")

    let rate = UtteranceSegmenter.rate
    func quiet(_ seconds: Double, level: Float = 0) -> [Float] { [Float](repeating: level, count: Int(seconds * Double(rate))) }
    /// Speech-like: 200 ms syllables with short quiet gaps between them.
    func speech(_ seconds: Double) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { i in
            i % 4000 < 3200 ? Float(sin(Double(i) * 0.3)) * 0.15 : 0.004
        }
    }

    var s = UtteranceSegmenter()
    check(s.append(quiet(5)).isEmpty && s.current == nil && s.flush() == nil, "silence makes no utterance")

    s = UtteranceSegmenter()
    var done = s.append(quiet(2) + speech(2) + quiet(2))
    check(done.count == 1, "speech between pauses is one utterance")
    if let u = done.first {
        check(abs(Double(u.start) / Double(rate) - 1.75) < 0.1, "the utterance starts a moment before the speech")
        check(abs(Double(u.end) / Double(rate) - 4.2) < 0.15, "and ends a moment after it")
    }
    check(s.current == nil, "nothing is in progress after the pause")

    s = UtteranceSegmenter()
    done = s.append(speech(2) + quiet(0.8) + speech(2) + quiet(2))
    check(done.count == 1, "a short phrase runs on across a short pause, for context")
    s = UtteranceSegmenter()
    done = s.append(speech(7) + quiet(0.8) + speech(2) + quiet(2))
    check(done.count == 2, "a long enough utterance ends at a short pause")

    s = UtteranceSegmenter()
    done = s.append(quiet(1) + quiet(0.1).map { _ in 0.3 } + quiet(2))
    check(done.isEmpty, "a click is not an utterance")

    s = UtteranceSegmenter()
    done = s.append(speech(20))
    check(done.count == 1 && done[0].samples.count <= Int(14.6 * Double(rate)) && done[0].samples.count >= 11 * rate,
          "a long utterance is cut before 15 seconds")
    let rest = s.flush()
    check(rest != nil && rest!.start == done[0].end, "the rest follows on from the cut")
    check(s.current == nil, "flushing ends the utterance in progress")

    s = UtteranceSegmenter()
    _ = s.append(quiet(1, level: 0.01) + speech(1.5))
    check(s.current != nil && s.current!.samples.count >= rate, "speech over a hiss is heard and shown while it lasts")
    done = s.append(quiet(2, level: 0.01))
    check(done.count == 1, "the hiss counts as a pause")
}

// The language of a call in Automatic, from its first lines

do {
    let ukrainian = [
        "А ти там вказав, як під'єднати МСП, що кудись стукатися?",
        "Я логаю в Харвест, а потім з Харвесту заходжу на апку, я собі просто синхронізую все",
        "Ти клікаєш одну кнопочку справа зверху, і все синхронізується повторно, дублікатів немає.",
        "Добре, тоді давай завтра зранку ще раз пройдемося по задачах і подивимось, що лишилось на цей спринт.",
        "Я думаю, що бекенд уже готовий, але логін на стейджингу ще треба перевірити руками.",
    ]
    var d = LanguageDetector()
    check(d.add("Привіт, як справи?") == nil, "one short line is not enough to tell the language")
    check(d.add(ukrainian[0]) == nil && d.add(ukrainian[1]) == nil, "nor are two or three: a few lines of one side")
    _ = d.add("So do you die? No, okay.")
    var found: String?
    for line in ukrainian.dropFirst(2) where found == nil { found = d.add(line) }
    check(found == "uk", "a Ukrainian call with an English phrase is Ukrainian")
    var e = LanguageDetector()
    let english = ["Okay, so let's go through the release plan for this week and see what's left.",
                   "I think the backend part is done, but we still need to test the login on staging.",
                   "Mary said the designs are ready, so the frontend can start on Monday if nothing else comes up.",
                   "Let's also check the numbers from last month before we send the report to the client.",
                   "And can someone ping the infrastructure team about the database migration window?"]
    var heard: String?
    for line in english where heard == nil { heard = e.add(line) }
    check(heard == "en", "an English call is English")
}

// Dictating to Claude during a call

do {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    var gate = DictationGate()
    check(!gate.isActive(now: t0), "not dictating")
    gate.began()
    check(gate.isActive(now: t0.addingTimeInterval(30)), "dictating while the key is held or locked")
    gate.ended(now: t0.addingTimeInterval(30))
    check(gate.isActive(now: t0.addingTimeInterval(30.3)), "the last words trail off just after the key is let go")
    check(!gate.isActive(now: t0.addingTimeInterval(31)), "then the microphone counts again")
}

// The microphone and the call play equally loud

do {
    let quiet = Array(repeating: Float(0.0005), count: 60) + Array(repeating: Float(0.008), count: 20)
    let loud = Array(repeating: Float(0.0002), count: 30) + Array(repeating: Float(0.09), count: 50)
    let me = SpeechLevel.of(quiet), them = SpeechLevel.of(loud)
    check(me == 0.008 && them == 0.09, "speech is told from background noise")
    check(SpeechLevel.of(Array(repeating: 0.0004, count: 50)) == nil, "silence has no speech level")
    let gains = SpeechLevel.gains([me, them, nil], mine: [true, false, false])
    check(abs(gains[0] - 11.25 * SpeechLevel.ownShare) < 0.01 && gains[1] == 1 && gains[2] == 1,
          "the quiet microphone is raised to a little below the call")
    check(SpeechLevel.gains([0.001, 0.5]) == [12, 1], "the boost has a limit")
    let loudMic = SpeechLevel.gains([0.1, 0.05], mine: [true, false])
    check(abs(loudMic[0] - SpeechLevel.ownShare) < 0.001 && abs(loudMic[1] - 2) < 0.001,
          "a loud microphone is turned down a little and the call raised to it")
}

// A call has started

do {
    let start = Date(timeIntervalSince1970: 2_000_000)
    let teams = "com.microsoft.teams2.modulehost"
    var detector = CallStartDetector()
    check(CallStartDetector.name(of: teams) == "Teams" && CallStartDetector.name(of: "com.example.Recorder") == nil,
          "call apps are known by their bundle id")
    check(detector.check(apps: [teams], recording: false, now: start) == nil, "a call app that just took the microphone is not a call yet")
    check(detector.check(apps: [teams], recording: false, now: start + 11) == teams, "10 s on the microphone is a call")
    check(detector.check(apps: [teams], recording: false, now: start + 20) == nil && detector.askedAppHolds, "it asks once a call")
    check(detector.check(apps: [], recording: false, now: start + 30) == nil && !detector.askedAppHolds, "the call app let go")
    _ = detector.check(apps: [teams], recording: false, now: start + 40)
    check(detector.check(apps: [teams], recording: false, now: start + 51) == teams, "the next call asks again")

    var other = CallStartDetector()
    _ = other.check(apps: ["com.example.Recorder"], recording: false, now: start)
    check(other.check(apps: ["com.example.Recorder"], recording: false, now: start + 30) == nil, "an app that isn't for calls is not a call")

    var recorded = CallStartDetector()
    _ = recorded.check(apps: [teams], recording: true, now: start)
    check(recorded.check(apps: [teams], recording: false, now: start + 60) == nil, "stopping a recording mid-call does not ask")
}

// The call seems over

do {
    let start = Date(timeIntervalSince1970: 1_000_000)
    var detector = CallEndDetector(now: start)
    check(detector.check(callAppRecording: false, now: start + 300) == nil, "a call nobody has spoken in yet is not over")
    detector.heard(at: start + 310)
    check(detector.check(callAppRecording: nil, now: start + 480) == nil, "170 s of silence is not the end")
    check(detector.check(callAppRecording: nil, now: start + 491) != nil, "3 minutes of silence after speech is")
    check(detector.check(callAppRecording: nil, now: start + 600) == nil, "it asks only once")
    detector.keep(now: start + 600)
    check(detector.check(callAppRecording: nil, now: start + 900) == nil, "after Keep Recording, silence alone does not ask again")

    var call = CallEndDetector(now: start)
    call.heard(at: start + 1)
    check(call.check(callAppRecording: true, now: start + 5) == nil, "the call app on the microphone")
    call.heard(at: start + 20)
    check(call.check(callAppRecording: false, now: start + 25) == nil, "the call app just let go")
    check(call.check(callAppRecording: true, now: start + 30) == nil, "and took it back (a device switch)")
    check(call.check(callAppRecording: false, now: start + 35) == nil, "let go again")
    check(call.check(callAppRecording: false, now: start + 46) == "the call app let go of the microphone",
          "10 s after the call app let go of the microphone, the call is over")
}

// Calendar meetings

do {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
    let standup = MeetingCandidate(start: at(0), end: at(30), isCall: true, value: "standup")
    let next = MeetingCandidate(start: at(30), end: at(60), isCall: true, value: "next")
    let focus = MeetingCandidate(start: at(0), end: at(120), isCall: false, value: "focus")
    check(MeetingCandidate.best([standup, next], from: at(10), to: at(10)) == "standup", "a note started during a meeting belongs to it")
    check(MeetingCandidate.best([standup, next], from: at(29), to: at(29)) == "next", "a minute before the next meeting, the next one")
    check(MeetingCandidate.best([standup, next], from: at(-4), to: at(-4)) == "standup", "a few minutes early counts")
    check(MeetingCandidate.best([standup], from: at(-20), to: at(-20)) == nil, "too early is no meeting yet")
    check(MeetingCandidate.best([focus], from: at(10), to: at(10)) == nil, "an event nobody else is in and with no call link is not a meeting")
    check(MeetingCandidate.best([standup, next], from: at(25), to: at(58)) == "next", "after the call, the meeting it overlapped most")

    let meeting = NoteMeeting(title: "Weekly sync", start: at(0), end: at(30), calendar: "work@example.com",
                              attendees: [NoteAttendee(name: "Olena Petrenko", email: "olena@example.com"), NoteAttendee(name: nil, email: "tim@example.com")],
                              me: "Viacheslav")
    check(meeting.context == "<meeting>\nCalendar event: Weekly sync\nMe: Viacheslav\nInvited: Olena Petrenko <olena@example.com>, tim@example.com\n</meeting>\n",
          "Claude is told the meeting and who was invited")
    check(NoteSummaryProtocol.input(transcript: "Me: Hi", meeting: meeting).hasPrefix("<meeting>\nCalendar event: Weekly sync"), "the summary gets the meeting")
    check(NoteImproveProtocol.input([], meeting: meeting).hasPrefix("<meeting>"), "the clean-up gets the meeting")
    check(NoteSummaryProtocol.input(transcript: "Me: Hi") == "<transcript>\nMe: Hi\n</transcript>", "no meeting, no meeting block")

    var note = Note(started: at(0), locale: "en-US")
    note.title = "Claude's"
    note.meeting = meeting
    check(note.displayTitle == "Weekly sync", "a note is named after its meeting before Claude's title")
    note.name = "Mine"
    check(note.displayTitle == "Mine", "the name typed wins over the meeting")
    let saved = try! JSONDecoder().decode(Note.self, from: JSONEncoder().encode(note))
    check(saved.meeting == meeting, "the meeting is saved with the note")
}

// Screenshots: when the window changed

/// A 64×36 grid: a light page with dark "text" cells placed by `seed`, so another seed is another slide.
func slide(_ seed: Int) -> [UInt8] {
    (0..<ShotDetector.height).flatMap { y in
        (0..<ShotDetector.width).map { x in (x + seed * 7) % 5 == 0 && y % 3 == 0 ? UInt8(40) : UInt8(230) }
    }
}

/// Cells in the rectangle get new random values every frame, like a live video tile.
var shotRandom: UInt32 = 12345
func withVideo(_ grid: [UInt8], width: Int, height: Int) -> [UInt8] {
    var grid = grid
    for y in 0..<height {
        for x in 0..<width {
            shotRandom = shotRandom &* 1103515245 &+ 12345
            grid[y * ShotDetector.width + x] = UInt8(truncatingIfNeeded: shotRandom >> 16)
        }
    }
    return grid
}

func saves(_ detector: inout ShotDetector, _ frames: [[UInt8]]) -> [Bool] { frames.map { detector.add($0) } }

do {
    var d = ShotDetector()
    let first = saves(&d, Array(repeating: slide(1), count: 6))
    check(first.filter { $0 }.count == 1, "a slide shown for a while is saved once")
    check(first.firstIndex(of: true) == 3, "after a few frames, once it is known what moves")
    check(!saves(&d, Array(repeating: slide(1), count: 10)).contains(true), "the same slide is not saved again")

    let mix = slide(1).indices.map { $0 % 2 == 0 ? slide(2)[$0] : slide(1)[$0] }
    let next = saves(&d, [mix] + Array(repeating: slide(2), count: 4))
    check(next[0] == false && next[1] == false, "not while the slide is changing")
    check(next.filter { $0 }.count == 1 && next[2], "the new slide is saved once it has settled")

    // A page of small text, like a pull request: about 6 % of the cells show an edge at 64×36.
    var sparse = ShotDetector()
    let page = (0..<ShotDetector.height).flatMap { y in
        (0..<ShotDetector.width).map { x in x % 11 == 0 && y % 4 == 0 ? UInt8(120) : UInt8(240) }
    }
    check(saves(&sparse, Array(repeating: page, count: 6)).filter { $0 }.count == 1, "a page of small text counts as content")

    var faces = ShotDetector()
    let dark = [UInt8](repeating: 40, count: ShotDetector.width * ShotDetector.height)
    check(!saves(&faces, (0..<20).map { _ in withVideo(dark, width: 40, height: 30) }).contains(true),
          "a gallery of video tiles on a plain background is never saved")

    var shared = ShotDetector()
    let withTile = saves(&shared, (0..<20).map { _ in withVideo(slide(3), width: 16, height: 12) })
    check(withTile.filter { $0 }.count == 1, "a slide next to a live video tile is saved once, the tile doesn't add more")

    var chosen = ShotDetector()
    _ = saves(&chosen, Array(repeating: slide(4), count: 6))
    chosen.restart()
    check(saves(&chosen, Array(repeating: slide(4), count: 6)).filter { $0 }.count == 1,
          "another window chosen: its first settled frame is saved")
    chosen.resume()
    check(!saves(&chosen, Array(repeating: slide(4), count: 6)).contains(true),
          "after capture was paused, the slide saved before is not saved again")
    check(saves(&chosen, Array(repeating: slide(5), count: 3)).filter { $0 }.count == 1,
          "but a new one is")

    // Switching between two apps (the call, the page being shown) and back to the page.
    var back = ShotDetector()
    _ = saves(&back, Array(repeating: slide(8), count: 6))
    check(saves(&back, Array(repeating: slide(9), count: 4)).filter { $0 }.count == 1, "another page: kept")
    check(!saves(&back, Array(repeating: slide(8), count: 4)).contains(true),
          "back to a page kept earlier, not the last one: not kept again")
    check(saves(&back, Array(repeating: slide(10), count: 4)).filter { $0 }.count == 1, "a page not seen before still is")
}

// Screenshots: the call itself is not kept

/// A Meet-like gallery with cameras off: grey tiles with borders and an avatar circle each, static.
func gallery() -> [UInt8] {
    (0..<ShotDetector.height).flatMap { y in
        (0..<ShotDetector.width).map { x -> UInt8 in
            if x % 16 == 0 || y % 12 == 0 { return 20 }
            let cx = x % 16 - 8, cy = y % 12 - 6
            return cx * cx + cy * cy < 9 ? 180 : 70
        }
    }
}

do {
    var call = ShotDetector()
    call.restart(skipsFirst: true)
    check(!saves(&call, Array(repeating: gallery(), count: 8)).contains(true), "a call window's gallery is not kept")
    check(saves(&call, Array(repeating: slide(6), count: 4)).filter { $0 }.count == 1, "someone shares a slide: kept")
    check(!saves(&call, Array(repeating: gallery(), count: 6)).contains(true), "the share ends, back to the gallery: not kept")

    var blank = ShotDetector()
    _ = saves(&blank, Array(repeating: slide(7), count: 6))
    let empty = [UInt8](repeating: 0, count: ShotDetector.cells)
    check(!saves(&blank, Array(repeating: empty, count: 6)).contains(true), "a change to an empty screen is not kept")
}

// Screenshots in the note

do {
    func shot(_ time: Double) -> NoteShot { NoteShot(time: time, file: "shots/\(time).heic", window: nil) }
    let placed = ShotPlacement.place([shot(25), shot(1), shot(12), shot(14), shot(40)], after: [5, 10, 30])
    check(placed.before.map(\.time) == [1], "a screenshot before the first line goes on top")
    check(placed.after[0]?.map(\.time) == nil, "none while the first line was said")
    check(placed.after[1]?.map(\.time) == [12, 14, 25], "several during one long line go under it, in time order")
    check(placed.after[2]?.map(\.time) == [40], "after the last line, under it")
    let improved = ShotPlacement.place([shot(9)], after: [4, 8.5, 8, 12])
    check(improved.after[2]?.map(\.time) == [9], "lines are taken in the order shown, the last one started before it")
    check(ShotPlacement.place([shot(3)], after: []).before.count == 1, "no lines yet: on top")

    var note = Note(started: Date(timeIntervalSince1970: 1_000), locale: "en-US")
    note.shots = [shot(12)]
    let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
    let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
    let saved = try? decoder.decode(Note.self, from: encoder.encode(note))
    check(saved?.shots == note.shots, "screenshots are saved with the note")
    let old = #"{"id":"6F1D3A52-0000-4000-8000-000000000001","started":"2026-01-01T10:00:00Z","locale":"en-US","segments":[]}"#
    check((try? decoder.decode(Note.self, from: Data(old.utf8)))?.shots == nil, "an older note without screenshots still opens")
    let store = NoteStore(directory: URL(fileURLWithPath: "/tmp/notes"))
    check(store.url(of: shot(12), in: note.id).path == "/tmp/notes/\(note.id.uuidString)/shots/12.0.heic",
          "a screenshot's file is in the note's folder")
}

// Screenshots: which window

do {
    func window(_ id: UInt32, _ bundle: String, _ title: String, _ width: Double = 1200, _ height: Double = 800) -> ShotWindow {
        ShotWindow(id: id, app: bundle, bundleID: bundle, title: title, width: width, height: height)
    }
    let windows = [window(1, "com.google.Chrome", "Inbox - Gmail", 1600, 1000),
                   window(2, "com.google.Chrome", "Meet - abc-defg-hij"),
                   window(3, "com.microsoft.teams2", "Weekly sync | Microsoft Teams"),
                   window(4, "com.apple.Notes", "Meeting notes")]
    check(ShotWindows.callWindow(in: windows, micApps: ["com.google.Chrome.helper"])?.id == 2,
          "the call app's window that looks like a call, not its bigger one")
    check(ShotWindows.callWindow(in: windows, micApps: ["com.microsoft.teams2"])?.id == 3, "a native call app's window")
    check(ShotWindows.callWindow(in: [window(1, "com.google.Chrome", "Inbox", 800, 600), window(5, "com.google.Chrome", "Docs", 1600, 900)],
                                 micApps: ["com.google.Chrome.helper"])?.id == 5, "no call-looking title: the call app's largest window")
    check(ShotWindows.callWindow(in: windows, micApps: ["com.apple.WebKit.GPU"])?.id == nil, "Safari without a Safari window: none")
    check(ShotWindows.callWindow(in: windows + [window(6, "com.apple.Safari", "Zoom Meeting")], micApps: ["com.apple.WebKit.GPU"])?.id == 6,
          "Safari's calls come from WebKit")
    check(ShotWindows.callWindow(in: windows, micApps: []) == nil, "no call app: no window")
    check(ShotWindows.callWindow(in: windows, micApps: ["com.apple.Notes"])?.id == 4, "any app that holds the microphone")

    check(ShotWindows.showsCall(title: "Inbox - Gmail", chosen: "Meet - abc-defg-hij", bundleID: "com.google.Chrome") == false,
          "a browser switched to another tab is not the call")
    check(ShotWindows.showsCall(title: "Meet - abc-defg-hij", chosen: "Meet - abc-defg-hij", bundleID: "com.google.Chrome"),
          "and is again when it switches back")
    check(ShotWindows.showsCall(title: "Quarterly plan - Google Slides", chosen: "Quarterly plan - Google Slides", bundleID: "com.google.Chrome"),
          "a browser window chosen by hand counts with its own title")
    check(ShotWindows.showsCall(title: "Chat | Microsoft Teams", chosen: "Weekly sync | Microsoft Teams", bundleID: "com.microsoft.teams2"),
          "a native app is always the call")
    let teams = [window(7, "com.microsoft.teams2", "Chat | Anna | Microsoft Teams", 1600, 1000),
                 window(8, "com.microsoft.teams2", "Meeting with Anna | Microsoft Teams", 900, 600)]
    check(ShotWindows.callWindow(in: teams, micApps: ["com.microsoft.teams2"])?.id == 8, "Teams: the meeting window, not the chat")
    let zoom = [window(9, "us.zoom.xos", "Zoom Workplace", 1400, 900), window(10, "us.zoom.xos", "Zoom Meeting", 1000, 700)]
    check(ShotWindows.callWindow(in: zoom, micApps: ["us.zoom.xos"])?.id == 10, "Zoom: the meeting, not the main window")
    let docs = [window(11, "com.google.Chrome", "Meeting notes - Google Docs", 1600, 1000),
                window(12, "com.google.Chrome", "Meet - abc-defg-hij", 1000, 700)]
    check(ShotWindows.callWindow(in: docs, micApps: ["com.google.Chrome.helper"])?.id == 12, "\"Meeting notes\" is not a Meet call")
    check(!ShotWindows.showsCall(title: "Meeting notes - Google Docs", chosen: "Meet - abc-defg-hij", bundleID: "com.google.Chrome"),
          "and switching to that tab pauses the screenshots")
    let meetApp = [window(13, "com.google.Chrome", "Example Ltd - Calendar - Week of November 30, 2026", 1312, 822),
                   window(14, "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan", "Meet - abc-defg-hij", 1000, 700)]
    check(ShotWindows.callWindow(in: meetApp, micApps: ["com.google.Chrome.helper"])?.id == 14,
          "Meet installed as a Chrome app: its own window, not the browser's")
    check(ShotWindows.callWindow(in: [window(15, "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan", "Meet - abc-defg-hij")],
                                 micApps: ["com.apple.WebKit.GPU"]) == nil, "but not when another browser holds the microphone")
    check(ShotWindows.autoWindow(in: meetApp, micApps: ["com.anthropic.claude-code"])?.id == 14,
          "no call app on the microphone: a window that surely is a call, wherever it is")
    check(ShotWindows.autoWindow(in: [window(16, "com.google.Chrome", "Zoom pricing - Google Search")], micApps: []) == nil,
          "but not one that only mentions a call app")
    check(ShotWindows.autoWindow(in: windows, micApps: ["com.microsoft.teams2"])?.id == 3, "the call app's window first")
    check(window(2, "com.google.Chrome", "Meet - abc").label == "com.google.Chrome — Meet - abc"
          && window(2, "com.google.Chrome", "").label == "com.google.Chrome", "the label names the app and the window")
}

print(failures == 0 ? "\nAll tests passed" : "\n\(failures) test(s) failed")
exit(failures == 0 ? 0 : 1)
