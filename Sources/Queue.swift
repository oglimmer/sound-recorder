import Foundation

/// One recording after Stop: what is left to do with it, and the results.
/// The app keeps the list in UserDefaults, so a job that did not finish starts again after a restart.
/// See docs/decisions/0007-*.md.
struct Job: Codable, Identifiable, Equatable {
    enum State: String, Codable { case waiting, working, done, failed }

    var id = UUID()
    /// What was recorded: the device or app name.
    var name: String
    /// <base>.wav in the output folder.
    var file: URL
    var created = Date()
    // The settings at Stop. Changes in the window later do not change this job.
    var trim: Bool
    var transcribe: Bool
    var fix: Bool
    var trashAudio: Bool
    /// Claude writes meeting notes after the transcript. Optional, so jobs saved by an older version still load.
    var summarize: Bool?
    /// Claude names the recording after the Google Calendar event at its time. Optional, like summarize.
    var nameFromCalendar: Bool?
    /// Claude finds my follow-ups. Optional, like summarize.
    var findFollowUps: Bool?
    /// The job moves to the archive by itself at the end. Optional, like summarize.
    var autoArchive: Bool?
    /// The microphone was on: catap wrote <base>.tracks/others.wav and the mic wrote mic.wav.
    var hasMic: Bool
    /// Seconds the mic track starts after the others track. nil = the mic sent no audio.
    var micOffset: Double?

    var state = State.waiting
    /// Mix and trim are done.
    var prepared = false
    var transcript: URL?
    var summary: URL?
    var audioTrashed = false
    /// The meeting name from the calendar. nil = not looked up, or no event.
    var title: String?
    /// The follow-ups Claude found, and what I did with them. nil = not looked for yet.
    var followUps: [FollowUp]?
    /// What went wrong. With state done, a problem that did not stop the job.
    var problem: String?

    var tracks: URL { file.deletingPathExtension().appendingPathExtension("tracks") }
    var transcriptFile: URL { file.deletingPathExtension().appendingPathExtension("txt") }
    var summaryFile: URL { file.deletingPathExtension().appendingPathExtension("summary.md") }
    /// Written by sr-transcribe --followups; the app reads it into `followUps` and deletes it.
    var followUpsFile: URL { file.deletingPathExtension().appendingPathExtension("followups.json") }
    /// The calendar name if there is one, else what was recorded.
    var displayName: String { title ?? name }
    var finished: Bool { state == .done || state == .failed }
}

/// The settings for what happens after Stop. The New Recording page has only the main switch
/// ("Run the transcript pipeline"); the steps are in Settings > Pipeline. Defaults are here only.
enum Pref {
    static let pipeline = ("pipeline", true)
    static let trim = ("trimSilence", true)
    static let transcribe = ("transcribe", true)
    static let fix = ("fixWithClaude", true)
    static let calendar = ("nameFromCalendar", true)
    static let notes = ("autoSummary", false)
    static let followUps = ("findFollowUps", false)
    /// The tools the skills may use (Settings > Claude Steps), one per line.
    static let skillTools = "skillTools"
    static let trashAudio = ("trashAudio", false)
    static let archive = ("autoArchive", false)

    static func get(_ p: (String, Bool), _ d: UserDefaults = .standard) -> Bool {
        d.object(forKey: p.0) as? Bool ?? p.1
    }
}

/// The steps a new job gets at Stop. `claude`: Claude Code is ready; without it, Claude steps are off.
/// Trim is audio work and runs also when the pipeline is off.
struct PipelineSteps: Equatable {
    var trim, transcribe, fix, calendar, notes, followUps, trashAudio, archive: Bool

    static func current(claude: Bool, transcriber: Bool, _ d: UserDefaults = .standard) -> PipelineSteps {
        let on = Pref.get(Pref.pipeline, d)
        let txt = on && transcriber && Pref.get(Pref.transcribe, d)
        let ai = txt && claude
        return PipelineSteps(trim: Pref.get(Pref.trim, d), transcribe: txt,
                             fix: ai && Pref.get(Pref.fix, d), calendar: ai && Pref.get(Pref.calendar, d),
                             notes: ai && Pref.get(Pref.notes, d), followUps: ai && Pref.get(Pref.followUps, d),
                             trashAudio: txt && Pref.get(Pref.trashAudio, d), archive: txt && Pref.get(Pref.archive, d))
    }

    /// The steps that are on, in order, for the New Recording page.
    var names: [String] {
        guard transcribe else { return [] }
        return [("Transcript", true), ("names and terms", fix), ("name from calendar", calendar),
                ("meeting notes", notes), ("follow-ups", followUps), ("audio to Trash", trashAudio),
                ("archive", archive)].filter(\.1).map(\.0)
    }
}

/// The non-empty lines of `text`, trimmed.
func settingLines(_ text: String) -> [String] {
    text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}

/// The skill a Claude step uses instead of its prompt (Settings > Claude Steps), or nil for the prompt.
/// Keys: "<name>UseSkill" (the switch) and "<name>Skill" (the name, a leading "/" is fine).
func stepSkill(_ name: String, _ d: UserDefaults = .standard) -> String? {
    guard d.bool(forKey: name + "UseSkill") else { return nil }
    let s = (d.string(forKey: name + "Skill") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let n = s.hasPrefix("/") ? String(s.dropFirst()) : s
    return n.isEmpty ? nil : n
}

/// The job list after a restart: a job that was running waits again, and only the
/// newest `keep` finished jobs stay. Order stays the same (oldest first).
func resumedJobs(_ jobs: [Job], keep: Int = 20) -> [Job] {
    let finished = jobs.filter(\.finished)
    let drop = Set(finished.dropLast(keep).map(\.id))
    return jobs.filter { !drop.contains($0.id) }.map { j in
        var j = j
        if j.state == .working { j.state = .waiting }
        return j
    }
}

/// Puts `prefix` before each line. A missing last newline is added.
func tagLines(_ text: String, _ prefix: String) -> String {
    if text.isEmpty { return "" }
    return text.split(separator: "\n", omittingEmptySubsequences: false)
        .dropLast(text.hasSuffix("\n") ? 1 : 0)
        .map { "\(prefix)\($0)\n" }
        .joined()
}

/// Collects tool output that comes in pieces, and gives back only full lines, with `prefix`.
/// So lines from two tools that run at the same time do not mix in the log.
final class LineTagger: @unchecked Sendable {
    private let prefix: String
    private let lock = NSLock()
    private var rest = ""
    private var all = ""

    init(_ prefix: String) { self.prefix = prefix }

    /// Returns the full lines in `piece` (and before it), with the prefix.
    func feed(_ piece: String) -> String {
        lock.withLock {
            all += piece
            rest += piece
            guard let end = rest.lastIndex(of: "\n") else { return "" }
            let lines = String(rest[...end])
            rest = String(rest[rest.index(after: end)...])
            return tagLines(lines, prefix)
        }
    }

    /// The last line, if it has no newline yet.
    func flush() -> String {
        lock.withLock {
            defer { rest = "" }
            return rest.isEmpty ? "" : tagLines(rest, prefix)
        }
    }

    /// All output, without the prefix.
    var text: String { lock.withLock { all } }
}

/// The last "Problem: ..." line from sr-transcribe, without "Problem: ".
func lastProblem(_ output: String) -> String? {
    output.split(separator: "\n").last { $0.hasPrefix("Problem: ") }.map { String($0.dropFirst("Problem: ".count)) }
}

/// Child processes to stop when the app quits, so a transcript does not run on without the app.
final class ProcessSet: @unchecked Sendable {
    private let lock = NSLock()
    private var set: [ObjectIdentifier: Process] = [:]
    func add(_ p: Process) { lock.withLock { set[ObjectIdentifier(p)] = p } }
    func remove(_ p: Process) { _ = lock.withLock { set.removeValue(forKey: ObjectIdentifier(p)) } }
    func terminateAll() { lock.withLock { set.values.forEach { $0.terminate() } } }
}
