import Foundation

// The meeting archive: a plain folder, one subfolder per meeting, so Claude Code (and Finder,
// Spotlight, rg) can read it without the app. See docs/decisions/0008-*.md.

/// meeting.json in each meeting folder.
struct ArchiveMeta: Codable, Equatable {
    var name: String
    /// When the recording started.
    var start: Date
    /// From the last time stamp in the transcript. nil = unknown.
    var minutes: Int?
    /// What was recorded: the device or app name.
    var source: String
    /// The speaker labels in the transcript, in order of first line.
    var speakers: [String]
    var archived: Date
    /// The prompt that changed the transcript before archiving, if any.
    var editPrompt: String?

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

/// One meeting in the archive, with its text for the search.
struct ArchiveEntry: Identifiable, Equatable {
    var folder: URL
    var meta: ArchiveMeta
    var notes: String
    var transcript: String
    /// From followups.json. Empty if Claude found none, or did not look.
    var followUps: [FollowUp] = []
    var id: String { folder.path }
    var notesFile: URL { folder.appendingPathComponent("notes.md") }
    var transcriptFile: URL { folder.appendingPathComponent("transcript.txt") }
    var followUpsFile: URL { folder.appendingPathComponent(followUpsFileName) }
}

/// The default archive folder. The user can pick another in Settings ("archiveDir").
let defaultArchiveDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Meeting Archive")

func archiveDir() -> URL {
    let path = UserDefaults.standard.string(forKey: "archiveDir") ?? ""
    return path.isEmpty ? defaultArchiveDir : URL(fileURLWithPath: path)
}

/// The start time in a recording's file name: "<source>-2026-12-02T140200" (UTC).
func recordingStart(_ stem: String) -> Date? {
    guard let m = stem.firstMatch(of: #/(\d{4})-(\d{2})-(\d{2})T(\d{2})(\d{2})(\d{2})$/#) else { return nil }
    var c = DateComponents()
    c.timeZone = TimeZone(identifier: "UTC")
    (c.year, c.month, c.day, c.hour, c.minute, c.second) = (Int(m.1), Int(m.2), Int(m.3), Int(m.4), Int(m.5), Int(m.6))
    return Calendar(identifier: .gregorian).date(from: c)
}

/// The source name in a recording's file name (the part before the time stamp).
func recordingSource(_ stem: String) -> String {
    guard let m = stem.firstMatch(of: #/-\d{4}-\d{2}-\d{2}T\d{6}$/#) else { return stem }
    return String(stem[..<m.range.lowerBound])
}

/// Minutes from the last "[mm:ss]" or "[h:mm:ss]" stamp. nil if there is none.
func transcriptMinutes(_ text: String) -> Int? {
    guard let m = text.matches(of: #/(?m)^\[(?:(\d+):)?(\d+):(\d+)\]/#).last else { return nil }
    let secs = Int(m.1 ?? "0")! * 3600 + Int(m.2)! * 60 + Int(m.3)!
    return max(1, Int((Double(secs) / 60).rounded()))
}

/// Speaker labels ("Me", "Speaker 1", "Anna") in order of their first line.
func transcriptSpeakers(_ text: String) -> [String] {
    var seen = Set<String>()
    return text.matches(of: #/(?m)^\[[\d:]+\] ([^:\n]+):/#).map { String($0.1) }.filter { seen.insert($0).inserted }
}

/// The title of the meeting notes ("# <title>"), as a name to suggest.
func notesTitle(_ notes: String) -> String? {
    notes.split(separator: "\n").first { $0.hasPrefix("# ") }
        .map { $0.dropFirst(2).trimmingCharacters(in: .whitespaces) }
        .flatMap { $0.isEmpty ? nil : $0 }
}

/// "2026-12-02 1400 Weekly Sync": sorts by date, and is safe as a file name.
func archiveFolderName(name: String, start: Date, timeZone: TimeZone = .current) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = timeZone
    f.dateFormat = "yyyy-MM-dd HHmm"
    let safe = name.replacingOccurrences(of: #"[/:\\\n\r\t]"#, with: "-", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
    return "\(f.string(from: start)) \(safe.isEmpty ? "Meeting" : String(safe.prefix(120)))"
}

/// `dir/name`, or `dir/name 2`, `dir/name 3`, ... if that is taken.
func freeFolder(in dir: URL, _ name: String) -> URL {
    var url = dir.appendingPathComponent(name)
    var n = 2
    while FileManager.default.fileExists(atPath: url.path) {
        url = dir.appendingPathComponent("\(name) \(n)")
        n += 1
    }
    return url
}

/// Makes the meeting folder and copies the files in. Does not touch the source files.
/// Writes into a hidden folder first, so a half-done copy never shows up in the archive.
func writeArchiveFolder(in dir: URL, meta: ArchiveMeta, transcript: URL, original: URL?, notes: URL?,
                        followUps: [FollowUp]? = nil) throws -> URL {
    let fm = FileManager.default
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let tmp = dir.appendingPathComponent(".incoming-\(UUID().uuidString)")
    try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    do {
        try fm.copyItem(at: transcript, to: tmp.appendingPathComponent("transcript.txt"))
        if let original { try fm.copyItem(at: original, to: tmp.appendingPathComponent("transcript.original.txt")) }
        if let notes { try fm.copyItem(at: notes, to: tmp.appendingPathComponent("notes.md")) }
        if let followUps, !followUps.isEmpty { try writeFollowUps(followUps, to: tmp.appendingPathComponent(followUpsFileName)) }
        try ArchiveMeta.encoder.encode(meta).write(to: tmp.appendingPathComponent("meeting.json"))
        let dest = freeFolder(in: dir, archiveFolderName(name: meta.name, start: meta.start))
        try fm.moveItem(at: tmp, to: dest)
        writeArchiveGuideIfMissing(dir)
        return dest
    } catch {
        try? fm.removeItem(at: tmp)
        throw error
    }
}

/// Moves every meeting folder from `old` to `new` (for example into Wisp's vault), and writes the
/// CLAUDE.md guide for the new place. A name that is taken in `new` gets " 2". Other files in `old`
/// stay; `old` is deleted if nothing is left. Returns how many meetings moved. Stops at the first
/// failure: what moved so far is in `new`, the rest still in `old`.
@discardableResult
func moveArchive(from old: URL, to new: URL) throws -> Int {
    let fm = FileManager.default
    try fm.createDirectory(at: new, withIntermediateDirectories: true)
    guard old.standardizedFileURL != new.standardizedFileURL,
          let items = try? fm.contentsOfDirectory(at: old, includingPropertiesForKeys: [.isDirectoryKey],
                                                  options: [.skipsHiddenFiles]) else {
        writeArchiveGuideIfMissing(new)
        return 0
    }
    var moved = 0
    for item in items where (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
        try fm.moveItem(at: item, to: freeFolder(in: new, item.lastPathComponent))
        moved += 1
    }
    // The guide names the folder, so the old one is wrong now.
    try? fm.removeItem(at: old.appendingPathComponent("CLAUDE.md"))
    writeArchiveGuideIfMissing(new)
    if let left = try? fm.contentsOfDirectory(atPath: old.path), left.allSatisfy({ $0 == ".DS_Store" }) {
        try? fm.removeItem(at: old)
    }
    return moved
}

/// Reads all meetings, newest first. A folder without meeting.json still shows, named after the folder.
func loadArchive(_ dir: URL) -> [ArchiveEntry] {
    let fm = FileManager.default
    guard let folders = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey],
                                                     options: [.skipsHiddenFiles]) else { return [] }
    return folders.compactMap { folder -> ArchiveEntry? in
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return nil }
        let read = { (name: String) in (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        let transcript = read("transcript.txt"), notes = read("notes.md")
        guard !transcript.isEmpty || !notes.isEmpty else { return nil }
        let meta = (try? Data(contentsOf: folder.appendingPathComponent("meeting.json")))
            .flatMap { try? ArchiveMeta.decoder.decode(ArchiveMeta.self, from: $0) }
        let made = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
        return ArchiveEntry(folder: folder, meta: meta ?? ArchiveMeta(
            name: folder.lastPathComponent, start: made, minutes: transcriptMinutes(transcript), source: "",
            speakers: transcriptSpeakers(transcript), archived: made), notes: notes, transcript: transcript,
            followUps: readFollowUps(folder.appendingPathComponent(followUpsFileName)))
    }
    .sorted { $0.meta.start > $1.meta.start }
}

/// True if every word of the query is in the name, the notes or the transcript (case and accents do not matter).
func archiveMatches(_ e: ArchiveEntry, _ query: String) -> Bool {
    let words = query.split(whereSeparator: \.isWhitespace)
    guard !words.isEmpty else { return true }
    let fields = [e.meta.name, e.notes, e.transcript]
    return words.allSatisfy { w in fields.contains { $0.range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
}

/// The first line with the first query word, for the result list. Notes before transcript.
func archiveSnippet(_ e: ArchiveEntry, _ query: String) -> String? {
    guard let w = query.split(whereSeparator: \.isWhitespace).first else { return nil }
    for text in [e.notes, e.transcript] {
        if let line = text.split(separator: "\n").first(where: { $0.range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) != nil }) {
            return line.trimmingCharacters(in: .whitespaces)
        }
    }
    return nil
}

/// How Claude Code should read and search the archive. The app writes it to CLAUDE.md in the archive
/// folder, and "Copy Prompt for Claude Code" copies it.
func archiveGuide(_ dir: URL) -> String {
    """
    # Meeting archive

    This is my meeting archive, made by the Sound Recorder app. Folder: \(dir.path)

    ## Layout

    One folder per meeting, named "YYYY-MM-DD HHMM <meeting name>" (local start time), so the names sort by date.
    Each folder has:
    - `meeting.json`: name, start (ISO 8601, UTC), minutes, source (what was recorded), speakers
      (the labels in the transcript), archived, and editPrompt (if a prompt changed the transcript).
    - `notes.md`: meeting notes by Claude: summary, decisions, action items
      (`- [ ] **Owner**: task`), discussion by topic, open questions.
    - `transcript.txt`: the full transcript. Lines are `[mm:ss] Label: text` (`[h:mm:ss]` after one hour).
      "Me" is me, the person who recorded. "Speaker N" is another person whose name was not known.
      It comes from speech recognition, so some words are misheard. Meetings can be in German or English.
    - `transcript.original.txt` (only sometimes): the transcript before a prompt changed it.
    - `followups.json` (only sometimes): follow-ups for me that Claude proposed and I have not
      confirmed or dismissed yet (`text`, `kind`, `person`, `due`, `dueDate`, `at`, `quote`). Not
      real yet: the ones I confirm leave this file. An action becomes a reminder in my notes app
      (Wisp, list "todo"); a 1:1 point (`oneonone`) or `note` goes to the person's note in Wisp.

    ## How to work with it

    - Find meetings by date or name: list the folders.
    - Find a topic: search `notes.md` first, then `transcript.txt` for the exact words, for example
      `rg -i "<term>" --glob notes.md "\(dir.path)"`. Try other spellings and both languages.
    - Open action items: `rg "^- \\[ \\]" --glob notes.md "\(dir.path)"`.
    - Follow-ups still waiting for me to confirm: `followups.json`.
    - In answers, name the meeting folder and the [mm:ss] time, so I can check the source.
    - Use only what the files say. If the archive has no answer, say so.
    - Do not change, move or delete files here unless I ask. If you change a meeting, keep the
      fields of meeting.json; the app reads them.
    """
}

func writeArchiveGuideIfMissing(_ dir: URL) {
    let file = dir.appendingPathComponent("CLAUDE.md")
    if !FileManager.default.fileExists(atPath: file.path) {
        try? archiveGuide(dir).write(to: file, atomically: true, encoding: .utf8)
    }
}

// MARK: - Meeting name from the calendar. See docs/decisions/0009-*.md.

/// One event from the Google Calendar lookup.
struct CalendarEvent: Equatable {
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
}

/// What the lookup found: the events, or why it failed.
enum CalendarReply: Equatable {
    case events([CalendarEvent])
    case problem(String)
}

/// The only tool Claude may call for the lookup: a read of the calendar.
let calendarTool = "mcp__claude_ai_Google_Calendar__list_events"
let calendarModel = "haiku"  // A lookup and a copy, no judgment: the fast model is enough (test on 2026-12-02).

/// The built-in calendar prompt. {from} and {to} become the times of the lookup.
let calendarPromptDefault = """
    Load the Google Calendar list_events tool with ToolSearch. Call it once, on the primary calendar, \
    for the events between {from} and {to}. Reply with only this JSON and no other text: \
    {"events":[{"title":"","start":"","end":"","allDay":false}]}. Copy each title exactly as the calendar has it. \
    Give start and end in ISO 8601 with a UTC offset. If there are no events, reply {"events":[]}. \
    If the tool is missing or fails, reply {"error":"<what went wrong>"}.
    """

/// The `claude` arguments for one read of the calendar between `from` and `to`.
/// `template` is the prompt (the user's from Settings, or calendarPromptDefault). With `skill`, the user's
/// Claude skill does the lookup instead, asked for the same JSON; `tools` are the extra tools it may use.
/// Not like the other Claude calls (tested on 2026-12-02, each one gave "no tool"):
/// - no `--setting-sources ""` and no `--strict-mcp-config`: with either, the claude.ai connectors do not load.
/// - `--tools ToolSearch`, not `--tools ""`: the connectors load in the background, after the first
///   turn starts, so Claude must load the calendar tool with ToolSearch.
/// Claude may still call only list_events: in -p mode, a tool that is not allowed is refused.
func calendarLookupArgs(from: Date, to: Date, template: String = calendarPromptDefault, skill: String? = nil,
                        tools: [String] = []) -> [String] {
    let f = ISO8601DateFormatter()
    guard let skill else {
        let prompt = template.replacingOccurrences(of: "{from}", with: f.string(from: from))
            .replacingOccurrences(of: "{to}", with: f.string(from: to))
        return ["-p", "--model", calendarModel, "--tools", "ToolSearch", "--no-session-persistence",
                "--output-format", "json", "--allowedTools", calendarTool, "--", prompt]
    }
    let request = """
    /\(skill) Find the events in my Google Calendar between \(f.string(from: from)) and \(f.string(from: to)). \
    Reply with only this JSON and no other text: {"events":[{"title":"","start":"","end":"","allDay":false}]}, \
    with start and end in ISO 8601 with a UTC offset. If it fails, reply {"error":"<what went wrong>"}.
    """
    let builtIn = ["ToolSearch", "Skill"] + tools.filter { !$0.hasPrefix("mcp__") }.map { String($0.prefix { $0 != "(" }) }
    return ["-p", "--model", calendarModel, "--tools", builtIn.joined(separator: ","), "--no-session-persistence",
            "--output-format", "json", "--allowedTools", calendarTool, "Skill"] + tools + ["--", request]
}

/// Reads `claude -p --output-format json` stdout from the lookup.
func parseCalendarReply(_ stdout: String) -> CalendarReply {
    struct Outer: Decodable { var result: String?; var is_error: Bool? }
    struct Event: Decodable { var title: String?; var start: String?; var end: String?; var allDay: Bool? }
    struct Inner: Decodable { var events: [Event]?; var error: String? }
    guard let outer = try? JSONDecoder().decode(Outer.self, from: Data(stdout.utf8)) else {
        let text = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return .problem(text.isEmpty ? "Claude gave no answer." : String(text.prefix(200)))
    }
    let result = outer.result ?? ""
    if outer.is_error == true { return .problem(String(result.prefix(200))) }
    // The JSON object in the answer, also if Claude puts a fence or a sentence around it.
    guard let a = result.firstIndex(of: "{"), let b = result.lastIndex(of: "}"),
          let inner = try? JSONDecoder().decode(Inner.self, from: Data(result[a...b].utf8)) else {
        return .problem("Claude's answer is not the expected JSON: \(result.prefix(200))")
    }
    if let error = inner.error { return .problem(error) }
    guard let events = inner.events else { return .problem("Claude's answer has no event list.") }
    let iso = ISO8601DateFormatter()
    let isoFrac = ISO8601DateFormatter()
    isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let date = { (s: String?) in s.flatMap { iso.date(from: $0) ?? isoFrac.date(from: $0) } }
    // An event whose times do not parse (an all-day "2026-12-02") is left out: all-day events never name a meeting.
    return .events(events.compactMap { e in
        guard let title = e.title, let start = date(e.start), let end = date(e.end) else { return nil }
        return CalendarEvent(title: title, start: start, end: end, allDay: e.allDay ?? false)
    })
}

/// The event that is the recording: not all-day, with a title, and the most overlap with the
/// recording. It must cover at least 5 minutes of it (or half, for a recording under 10 minutes), so
/// a meeting that ends just after the recording starts does not win. On a tie, the event that starts
/// closest to the recording.
func pickCalendarEvent(_ events: [CalendarEvent], start: Date, end: Date) -> CalendarEvent? {
    let need: TimeInterval = min(300, end.timeIntervalSince(start) / 2)
    var best: (event: CalendarEvent, overlap: TimeInterval, gap: TimeInterval)?
    for e in events where !e.allDay && !e.title.trimmingCharacters(in: .whitespaces).isEmpty {
        let overlap = min(e.end, end).timeIntervalSince(max(e.start, start))
        guard overlap > 0, overlap >= need else { continue }
        let gap = abs(e.start.timeIntervalSince(start))
        if let b = best, b.overlap > overlap || (b.overlap == overlap && b.gap <= gap) { continue }
        best = (e, overlap, gap)
    }
    return best?.event
}

// MARK: - Markdown blocks for the Archive window

/// One block of a Markdown text. SwiftUI's Markdown only does inline styles (bold, links), so the
/// Archive window splits the notes into blocks itself. Inline text stays Markdown.
enum MarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    /// A list item. `marker` is "•" or the number with its dot ("1."). `indent` counts levels.
    case item(marker: String, indent: Int, text: String)
    case quote(String)
    case code(String)
    case paragraph(String)
    case rule
}

func markdownBlocks(_ text: String) -> [MarkdownBlock] {
    var blocks: [MarkdownBlock] = []
    var para: [String] = []
    var code: [String]?
    func flush() {
        if !para.isEmpty { blocks.append(.paragraph(para.joined(separator: "\n"))); para = [] }
    }
    for raw in text.components(separatedBy: "\n") {
        let line = raw.replacingOccurrences(of: "\t", with: "    ")
        let t = line.trimmingCharacters(in: .whitespaces)
        if code != nil {
            if t.hasPrefix("```") { blocks.append(.code(code!.joined(separator: "\n"))); code = nil }
            else { code!.append(line) }
            continue
        }
        if t.hasPrefix("```") { flush(); code = []; continue }
        if t.isEmpty { flush(); continue }
        if t.count >= 3, Set(t.filter { $0 != " " }).count == 1, "-*_".contains(t.first!) {
            flush(); blocks.append(.rule); continue
        }
        let hashes = t.prefix(while: { $0 == "#" }).count
        if (1...6).contains(hashes), t.dropFirst(hashes).first == " " {
            flush()
            blocks.append(.heading(level: hashes, text: String(t.dropFirst(hashes + 1)).trimmingCharacters(in: .whitespaces)))
            continue
        }
        let indent = (line.prefix(while: { $0 == " " }).count) / 2
        if let first = t.first, "-*+".contains(first), t.dropFirst().first == " " {
            flush()
            var body = String(t.dropFirst(2))
            for box in ["[ ] ", "[x] ", "[X] "] where body.hasPrefix(box) {
                body = (box == "[ ] " ? "☐ " : "☑ ") + body.dropFirst(4)
            }
            blocks.append(.item(marker: "•", indent: indent, text: body))
            continue
        }
        let digits = t.prefix(while: { $0.isNumber })
        if !digits.isEmpty, t.dropFirst(digits.count).hasPrefix(". ") || t.dropFirst(digits.count).hasPrefix(") ") {
            flush()
            blocks.append(.item(marker: digits + ".", indent: indent, text: String(t.dropFirst(digits.count + 2))))
            continue
        }
        if t.hasPrefix(">") {
            flush()
            let body = String(t.dropFirst()).trimmingCharacters(in: .whitespaces)
            if case .quote(let prev) = blocks.last { blocks[blocks.count - 1] = .quote(prev + "\n" + body) }
            else { blocks.append(.quote(body)) }
            continue
        }
        para.append(t)
    }
    if let code { blocks.append(.code(code.joined(separator: "\n"))) }
    flush()
    return blocks
}
