import Foundation

// Follow-ups: what I (the person who recorded, "Me") take out of a meeting. Claude proposes them
// (sr-transcribe --followups), of three kinds: an action (a to-do), a point for my next 1:1 with
// someone, and a note about someone. On the Follow-ups page I confirm each one, as Claude wrote
// it or in my own words. A confirmed action becomes a reminder in Wisp, my notes app; the others
// go to that person's note in Wisp's People/ folder. A dismissed one is deleted.
// See docs/decisions/0011-*.md, 0012-*.md and 0013-*.md.

/// What a follow-up is, and so where it goes when I confirm it.
enum FollowUpKind: String, Codable, CaseIterable {
    /// A to-do for me: a Wisp reminder.
    case action
    /// A point for my next 1:1 with `person`: their note, "Next 1:1".
    case oneonone
    /// A note about `person`: their note, "Notes", under the meeting's date.
    case note

    /// "takeaway" (a kind before 2026-12-10) is a note; anything else unknown is an action, so a
    /// saved list always decodes.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = FollowUpKind(rawValue: raw) ?? (raw == "takeaway" ? .note : .action)
    }

    var label: String {
        switch self {
        case .action: "To-do"
        case .oneonone: "Next 1:1"
        case .note: "1:1 Note"
        }
    }
}

/// One proposed follow-up, in a job (UserDefaults) or in followups.json in a meeting folder.
struct FollowUp: Codable, Identifiable, Equatable {
    var id = UUID()
    /// What to do, one line. I can change the wording.
    var text: String
    /// nil = an action (follow-ups from before there were kinds).
    var kind: FollowUpKind?
    /// Who a 1:1 point or note is about (for an action: for or from whom). nil = not known.
    var person: String?
    /// The due date as it was said ("Friday"). nil = none said.
    var due: String?
    /// The due day, "YYYY-MM-DD": Claude's reading of `due`, or the day I picked. nil = not set.
    var dueDate: String?
    /// Where in the transcript it was said ("12:34"). nil = unknown.
    var at: String?
    /// The words in the transcript that show it.
    var quote: String?

    var type: FollowUpKind { kind ?? .action }
}

/// The file name in a meeting folder.
let followUpsFileName = "followups.json"

/// Reads `<name>.followups.json` from sr-transcribe:
/// {"followups":[{"kind","person","text","due","due_date","at","quote"}]}. Empty strings become nil.
/// nil = not the expected JSON.
func parseFollowUps(_ json: String) -> [FollowUp]? {
    struct Item: Decodable {
        var kind: String?; var person: String?
        var text: String?; var due: String?; var due_date: String?; var at: String?; var quote: String?
    }
    struct File: Decodable { var followups: [Item] }
    guard let file = try? JSONDecoder().decode(File.self, from: Data(json.utf8)) else { return nil }
    let clean = { (s: String?) -> String? in
        let t = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
    return file.followups.compactMap { i in
        clean(i.text).map {
            FollowUp(text: $0, kind: clean(i.kind).map { $0 == "takeaway" ? .note : FollowUpKind(rawValue: $0) ?? .action } ?? .action, person: clean(i.person),
                     due: clean(i.due), dueDate: clean(i.due_date).flatMap { dayDate($0) == nil ? nil : $0 },
                     at: clean(i.at), quote: clean(i.quote))
        }
    }
}

/// followups.json in a meeting folder. Missing or broken = none.
func readFollowUps(_ url: URL) -> [FollowUp] {
    (try? Data(contentsOf: url)).flatMap { try? ArchiveMeta.decoder.decode([FollowUp].self, from: $0) } ?? []
}

/// Writes followups.json, or deletes it when nothing is left to confirm.
func writeFollowUps(_ list: [FollowUp], to url: URL) throws {
    if list.isEmpty {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    } else {
        try ArchiveMeta.encoder.encode(list).write(to: url, options: .atomic)
    }
}

// MARK: - Days

private func dayFormatter() -> DateFormatter {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = Calendar(identifier: .gregorian)
    f.timeZone = .current
    f.dateFormat = "yyyy-MM-dd"
    return f
}

/// A local day as "YYYY-MM-DD", the way Wisp stores a due day.
func dayString(_ d: Date) -> String { dayFormatter().string(from: d) }

/// "YYYY-MM-DD" as local midnight. nil if it is not a real day.
func dayDate(_ s: String) -> Date? {
    guard s.wholeMatch(of: #/\d{4}-\d{2}-\d{2}/#) != nil, let d = dayFormatter().date(from: s) else { return nil }
    return dayString(d) == s ? d : nil
}

/// The next Monday to Friday after `d`. A follow-up with no due date said is due then.
func nextWorkday(after d: Date, calendar: Calendar = .current) -> Date {
    var day = calendar.startOfDay(for: d)
    repeat { day = calendar.date(byAdding: .day, value: 1, to: day)! } while calendar.isDateInWeekend(day)
    return day
}

// MARK: - Wisp. See docs/decisions/0012-*.md.

/// Wisp's settings: {"baseFolder": "<the vault>", ...}.
let wispConfigFile = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/wisp/config.json")

/// The folder Wisp has open (its vault). nil = Wisp is not set up on this Mac.
func wispVault(_ config: URL = wispConfigFile) -> URL? {
    struct Config: Decodable { var baseFolder: String? }
    guard let data = try? Data(contentsOf: config),
          let path = try? JSONDecoder().decode(Config.self, from: data).baseFolder, !path.isEmpty else { return nil }
    var dir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &dir), dir.boolValue else { return nil }
    return URL(fileURLWithPath: path)
}

/// Where the archive goes inside Wisp's vault, so Wisp shows the meetings as notes.
func wispArchiveDir(_ vault: URL) -> URL { vault.appendingPathComponent("Meetings") }

/// One reminder as Wisp stores it. `file` is the vault-relative path of a note, or "".
struct WispReminder: Codable, Equatable {
    var id: String
    var title: String
    /// "YYYY-MM-DD"
    var due: String
    var list: String
    var note: String
    var file: String
}

/// The Wisp list that confirmed follow-ups go to: Wisp's default list.
let wispList = "todo"

/// A confirmed follow-up as a Wisp reminder. The note says which meeting it is from; `notes` (the
/// meeting notes) becomes the link if it is inside the vault.
func wispReminder(_ f: FollowUp, due: String, meeting: String, start: Date, notes: URL?, vault: URL) -> WispReminder {
    var lines = ["From the meeting \"\(meeting)\" on \(dayString(start))" + (f.at.map { " at \($0)" } ?? "") + "."]
    if let said = f.due { lines.append("Due as said: \(said)") }
    if let quote = f.quote { lines.append("“\(quote)”") }
    return WispReminder(id: "sr-" + f.id.uuidString.lowercased(), title: f.text, due: due, list: wispList,
                        note: lines.joined(separator: "\n"), file: vaultPath(notes, vault: vault))
}

/// The vault-relative path of the meeting notes, for a link from Wisp. "" if they are not in the vault.
func vaultPath(_ notes: URL?, vault: URL) -> String {
    guard let notes, FileManager.default.fileExists(atPath: notes.path) else { return "" }
    let base = vault.standardizedFileURL.path + "/"
    let path = notes.standardizedFileURL.path
    return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : ""
}

// MARK: - People in Wisp: one note per person I have 1:1s with. See docs/decisions/0013-*.md.

/// Wisp's folder with one note per person: People/<Name>.md.
func wispPeopleDir(_ vault: URL) -> URL { vault.appendingPathComponent("People") }

/// The people I have 1:1s with: the note names in People/, sorted. Claude gets them, so it spells
/// them the same way, and the Follow-ups page offers them.
func wispPeople(_ vault: URL) -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: wispPeopleDir(vault).path)) ?? []
    return names.filter { $0.lowercased().hasSuffix(".md") && !$0.hasPrefix(".") }
        .map { String($0.dropLast(3)) }
        .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
}

/// A confirmed 1:1 point or note, as Wisp merges it into People/<person>.md.
struct WispOneOnOne: Codable, Equatable {
    var id: String
    var person: String
    /// "oneonone" or "note"
    var kind: String
    var text: String
    var meeting: String
    /// The day of the meeting, "YYYY-MM-DD".
    var date: String
    /// The vault-relative path of the meeting notes, or "".
    var file: String
}

func wispOneOnOne(_ f: FollowUp, person: String, meeting: String, start: Date, notes: URL?, vault: URL) -> WispOneOnOne {
    WispOneOnOne(id: "sr-" + f.id.uuidString.lowercased(), person: person, kind: f.type == .action ? "oneonone" : f.type.rawValue,
                 text: f.text, meeting: meeting, date: dayString(start), file: vaultPath(notes, vault: vault))
}

/// Wisp reads 1:1 points from this subfolder of its inbox. A subfolder, because a Wisp from before
/// people notes reads every *.json at the top as reminders and deletes it.
func wispPeopleInbox(_ vault: URL) -> URL { wispInbox(vault).appendingPathComponent("one-on-ones") }

/// Wisp reads new reminders from this folder in its vault and merges them into its own list.
func wispInbox(_ vault: URL) -> URL { vault.appendingPathComponent(".wisp-inbox") }

/// Hands reminders to Wisp: one new file in its inbox. Written under a dot name first and then
/// renamed, so Wisp never reads half a file. Wisp merges it when it runs, or at its next start.
func dropInWispInbox(_ reminders: [WispReminder], vault: URL) throws {
    struct Drop: Encodable { var reminders: [WispReminder] }
    try drop(Drop(reminders: reminders), in: wispInbox(vault))
}

/// Hands 1:1 points and notes to Wisp, the same way: Wisp adds them to the people's notes.
func dropInWispPeopleInbox(_ items: [WispOneOnOne], vault: URL) throws {
    struct Drop: Encodable { var items: [WispOneOnOne] }
    try drop(Drop(items: items), in: wispPeopleInbox(vault))
}

private func drop(_ value: some Encodable, in dir: URL) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let name = "sound-recorder-\(UUID().uuidString.lowercased())"
    let tmp = dir.appendingPathComponent(".\(name).part")
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try e.encode(value).write(to: tmp)
    try FileManager.default.moveItem(at: tmp, to: dir.appendingPathComponent("\(name).json"))
}
