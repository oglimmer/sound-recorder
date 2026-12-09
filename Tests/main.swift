// Self-check for the catap text parsers. Run by ./oglimmer.sh build.
let devices = parseDevices("""
FiiO USB DAC-E10 (default output)
  UID: fiio-out
  [output 0] 2ch 44100 Hz int16
FiiO USB DAC-E10
  UID: fiio-in
  [input 0] 2ch 48000 Hz int16
MacBook Pro Speakers (system output)
  UID: BuiltInSpeakerDevice
  [output 0] 2ch 44100 Hz float32
ZoomAudioDevice
  UID: zoom
  [output 0] 2ch 48000 Hz float32
  [input 0] 2ch 48000 Hz float32
""")
assert(devices == [
    Device(name: "FiiO USB DAC-E10", uid: "fiio-out"),
    Device(name: "MacBook Pro Speakers", uid: "BuiltInSpeakerDevice"),
    Device(name: "ZoomAudioDevice", uid: "zoom"),
], "\(devices)")
let inputs = parseDevices("""
FiiO USB DAC-E10 (default output)
  UID: fiio-out
  [output 0] 2ch 44100 Hz int16
Jabra Speak 710 (default input)
  UID: jabra-in
  [input 0] 1ch 16000 Hz int16
ZoomAudioDevice
  UID: zoom
  [output 0] 2ch 48000 Hz float32
  [input 0] 2ch 48000 Hz float32
""", kind: "input")
assert(inputs == [Device(name: "Jabra Speak 710", uid: "jabra-in"), Device(name: "ZoomAudioDevice", uid: "zoom")], "\(inputs)")

let apps = parseApps("""
Status Name                           Bundle ID                                Audio ID   PID
--------------------------------------------------------------------------------------------
♪  Firefox                        org.mozilla.firefox                      146        677
   Discord Helper (Renderer)      com.hnc.Discord.helper.Renderer          147        1420
   Discord                        com.hnc.Discord                          149        1398
   Discord                        com.hnc.Discord                          151        1399
""")
assert(apps == ["Discord", "Discord Helper (Renderer)", "Firefox"], "\(apps)")
let models = parseModelInfo("""
Warning: something
{"models": [{"id": "mlx-community/Qwen3-ASR-1.7B-8bit", "name": "Qwen3-ASR 1.7B (8-bit)", "path": "/x/models--q", "downloaded": true, "bytes": 2467856503}]}
""")
assert(models == [ModelInfo(id: "mlx-community/Qwen3-ASR-1.7B-8bit", name: "Qwen3-ASR 1.7B (8-bit)",
                            path: "/x/models--q", downloaded: true, bytes: 2467856503)], "\(models)")
assert(parseModelInfo("not json").isEmpty)
print("parser checks ok")

// trimBounds
assert(trimBounds(frames: 10, pad: 1) { $0 == 4 || $0 == 6 } == 3..<8)
assert(trimBounds(frames: 10, pad: 5) { $0 == 4 } == 0..<10)
assert(trimBounds(frames: 10, pad: 1) { _ in false } == nil)

// trimSilence on a real 16-bit WAV: 1 s silence, 0.5 s tone, 1 s silence.
import AVFoundation
let rate = 44100.0
let url = FileManager.default.temporaryDirectory.appendingPathComponent("trim-check.wav")
let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
let tone = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 110250)!
tone.frameLength = 110250
for c in 0..<2 {
    for i in 0..<110250 {
        tone.floatChannelData![c][i] = (44100..<66150).contains(i) ? 0.5 * sin(Float(i) * 0.06) : 0
    }
}
do {
    let f = try! AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
    ])
    try! f.write(from: tone)
}
let result = try! trimSilence(url)!
assert(abs(result.before - 2.5) < 0.01, "\(result)")
assert(abs(result.after - 0.9) < 0.01, "\(result)") // 0.5 s tone + 2 x 0.2 s pad
assert(try! AVAudioFile(forReading: url).fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 16)
assert(try! trimSilence(url) == nil, "second trim must change nothing")
try? FileManager.default.removeItem(at: url)
print("trim checks ok")

// mixTracks: others = 2 s silence (44.1 kHz stereo), mic = 1 s with a tone from 0.5 s to 1.0 s (48 kHz mono).
func writeWAV(_ url: URL, rate: Double, channels: AVAudioChannelCount, seconds: Double, tone: Range<Double>?) {
    let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
    let n = AVAudioFrameCount(seconds * rate)
    let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: n)!
    b.frameLength = n
    for c in 0..<Int(channels) {
        for i in 0..<Int(n) {
            b.floatChannelData![c][i] = tone.map { $0.contains(Double(i) / rate) ? 0.5 * sin(Float(i) * 0.06) : 0 } ?? 0
        }
    }
    let w = try! AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
    ])
    try! w.write(from: b)
}
func loudRange(_ url: URL) -> (Double, Double, Double) {
    let f = try! AVAudioFile(forReading: url)
    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
    try! f.read(into: b)
    let r = f.processingFormat.sampleRate
    let d = b.floatChannelData!
    let loud = trimBounds(frames: Int(b.frameLength), pad: 0) { abs(d[0][$0]) > 0.01 && abs(d[1][$0]) > 0.01 }!
    return (Double(loud.lowerBound) / r, Double(loud.upperBound) / r, Double(f.length) / r)
}
let tmpDir = FileManager.default.temporaryDirectory
let others = tmpDir.appendingPathComponent("mix-others.wav")
let micWav = tmpDir.appendingPathComponent("mix-mic.wav")
let mixed = tmpDir.appendingPathComponent("mix-out.wav")
writeWAV(others, rate: 44100, channels: 2, seconds: 2, tone: nil)
writeWAV(micWav, rate: 48000, channels: 1, seconds: 1, tone: 0.5..<1.0)
for (offset, start) in [(0.25, 0.75), (-0.25, 0.25), (0.0, 0.5)] {
    try! mixTracks(others: others, mic: micWav, micOffset: offset, to: mixed)
    let (s, e, len) = loudRange(mixed)
    assert(abs(s - start) < 0.01 && abs(e - (start + 0.5)) < 0.01, "offset \(offset): tone at \(s)..\(e)")
    assert(abs(len - 2) < 0.001, "length \(len)")
}
for u in [others, micWav, mixed] { try? FileManager.default.removeItem(at: u) }
print("mix checks ok")

let raw = """
Recording... (Ctrl+C to stop)
Recorded 9.69 seconds
Warning: the capture contained only silence.
If audio was playing, macOS may have zeroed the capture because this
terminal lacks permission. Check System Settings > Privacy & Security >
Screen & System Audio Recording, then restart the terminal app.
Saved to: x.wav

"""
let cleaned = cleanCatapLog(raw, withMic: true)
assert(!cleaned.contains("terminal") && !cleaned.contains("Ctrl+C"), cleaned)
assert(cleaned.contains("The output track is silent.") && cleaned.contains("Recording...\n") && cleaned.contains("Saved to: x.wav"), cleaned)
assert(cleanCatapLog(raw, withMic: false).contains("The recording is silent."))
print("log checks ok")

assert(parseWordList("# header\nClaude\n\n  Widget Team  \nAcme # comment\nClaude\n") == ["Claude", "Widget Team", "Acme"])
print("word list checks ok")

assert(parseClaudeStatus("""
{
  "loggedIn": true,
  "authMethod": "claude.ai",
  "email": "a@b.c",
  "subscriptionType": "max"
}
""") == ClaudeStatus(loggedIn: true, email: "a@b.c", subscriptionType: "max"))
assert(parseClaudeStatus("{\"loggedIn\": false}") == ClaudeStatus(loggedIn: false))
assert(parseClaudeStatus("error: unknown command") == nil)

// The job queue (Queue.swift).
assert(tagLines("a\nb\n", "[x] ") == "[x] a\n[x] b\n")
assert(tagLines("a\nb", "[x] ") == "[x] a\n[x] b\n")
assert(tagLines("", "[x] ") == "")
let tagger = LineTagger("[t] ")
assert(tagger.feed("one\ntw") == "[t] one\n")
assert(tagger.feed("o\nthr") == "[t] two\n")
assert(tagger.flush() == "[t] thr\n")
assert(tagger.text == "one\ntwo\nthr")
assert(lastProblem("x\nProblem: a\ny\nProblem: b\n") == "b")
assert(lastProblem("all fine\n") == nil)

func job(_ name: String, _ state: Job.State) -> Job {
    var j = Job(name: name, file: URL(fileURLWithPath: "/tmp/\(name).wav"), trim: true, transcribe: true,
                fix: false, trashAudio: false, hasMic: true, micOffset: 0.25)
    j.state = state
    return j
}
let before = [job("old", .done), job("bad", .failed), job("mid", .working), job("next", .waiting)]
let after = resumedJobs(before, keep: 1)
assert(after.map(\.name) == ["bad", "mid", "next"], "\(after.map(\.name))")
assert(after.map(\.state) == [.failed, .waiting, .waiting])
let decoded = try! JSONDecoder().decode([Job].self, from: JSONEncoder().encode(before))
assert(decoded == before)
// Jobs saved before the "summarize" switch have no such key, and must still load.
assert(!String(decoding: try! JSONEncoder().encode(before[0]), as: UTF8.self).contains("summarize"))
assert(decoded[0].summarize == nil)
assert(before[0].transcriptFile.path == "/tmp/old.txt" && before[0].tracks.path == "/tmp/old.tracks")
assert(before[0].summaryFile.lastPathComponent == "old.summary.md")
// Jobs saved before the new steps load without them.
assert(decoded[0].findFollowUps == nil && decoded[0].autoArchive == nil && decoded[0].followUps == nil && decoded[0].title == nil)
assert(before[0].displayName == "old")
assert(before[0].followUpsFile.lastPathComponent == "old.followups.json")

// The pipeline settings: one main switch, steps in Settings.
let prefs = UserDefaults(suiteName: "sr-check-\(UUID().uuidString)")!
let def = PipelineSteps.current(claude: true, transcriber: true, prefs)
prefs.set("/my-notes ", forKey: "summarySkill")
assert(stepSkill("summary", prefs) == nil, "the switch is off")
prefs.set(true, forKey: "summaryUseSkill")
assert(stepSkill("summary", prefs) == "my-notes")
prefs.set("", forKey: "summarySkill")
assert(stepSkill("summary", prefs) == nil, "no name: the prompt")
assert(def == PipelineSteps(trim: true, transcribe: true, fix: true, calendar: true, notes: false, followUps: false,
                            trashAudio: false, archive: false), "\(def)")
assert(def.names == ["Transcript", "names and terms", "name from calendar"], "\(def.names)")
prefs.set(true, forKey: Pref.followUps.0)
prefs.set(true, forKey: Pref.archive.0)
assert(PipelineSteps.current(claude: true, transcriber: true, prefs).names.suffix(2) == ["follow-ups", "archive"])
let noClaude = PipelineSteps.current(claude: false, transcriber: true, prefs)
assert(noClaude.transcribe && !noClaude.fix && !noClaude.calendar && !noClaude.followUps && noClaude.archive, "\(noClaude)")
prefs.set(false, forKey: Pref.pipeline.0)
let off = PipelineSteps.current(claude: true, transcriber: true, prefs)
assert(off.trim && !off.transcribe && !off.followUps && !off.archive && off.names.isEmpty, "trim is audio work, the rest is off: \(off)")
assert(!PipelineSteps.current(claude: true, transcriber: false).transcribe)

// Follow-ups from sr-transcribe --followups.
let fu = parseFollowUps(#"{"followups":[{"text":" Send Anna the Q3 numbers ","due":"Friday","due_date":"2026-12-11","at":"12:34","quote":"I'll send them"},{"text":"","due":"","at":"","quote":""},{"text":"Get the contract from Marco","due":"","due_date":"2026-02-30","at":"","quote":""}]}"#)!
assert(fu.count == 2 && fu[0].text == "Send Anna the Q3 numbers" && fu[0].due == "Friday" && fu[0].dueDate == "2026-12-11", "\(fu)")
assert(fu[1].due == nil && fu[1].dueDate == nil && fu[1].at == nil && fu[1].quote == nil, "not a real day: \(fu[1])")
assert(parseFollowUps("not json") == nil)
// Older helper output, without due_date, still reads.
assert(parseFollowUps(#"{"followups":[{"text":"x","due":"","at":"","quote":""}]}"#)?.first?.dueDate == nil)
var withState = fu
withState[1].text = "Get the signed contract from Marco"

// Days, the way Wisp stores them.
assert(dayDate("2026-12-11").map(dayString) == "2026-12-11")
assert(dayDate("2026-02-30") == nil && dayDate("Friday") == nil)
let friday = dayDate("2026-12-11")!
assert(dayString(nextWorkday(after: friday)) == "2026-12-14", "Friday -> Monday")
assert(dayString(nextWorkday(after: dayDate("2026-12-08")!)) == "2026-12-09")

// Hand-over to Wisp.
let wispTmp = FileManager.default.temporaryDirectory.appendingPathComponent("sr-wisp-check-\(UUID().uuidString)")
let vault = wispTmp.appendingPathComponent("vault")
try! FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
let cfg = wispTmp.appendingPathComponent("config.json")
try! #"{"baseFolder":"\#(vault.path)","window":{"width":800,"height":600}}"#.write(to: cfg, atomically: true, encoding: .utf8)
assert(wispVault(cfg)?.path == vault.path)
assert(wispVault(wispTmp.appendingPathComponent("missing.json")) == nil)
let notesInVault = wispArchiveDir(vault).appendingPathComponent("2026-12-08 1000 Weekly/notes.md")
try! FileManager.default.createDirectory(at: notesInVault.deletingLastPathComponent(), withIntermediateDirectories: true)
try! "# Weekly".write(to: notesInVault, atomically: true, encoding: .utf8)
let rem = wispReminder(fu[0], due: "2026-12-11", meeting: "Weekly", start: friday, notes: notesInVault, vault: vault)
assert(rem.title == "Send Anna the Q3 numbers" && rem.due == "2026-12-11" && rem.list == "todo", "\(rem)")
assert(rem.file == "Meetings/2026-12-08 1000 Weekly/notes.md", rem.file)
assert(rem.id == "sr-" + fu[0].id.uuidString.lowercased())
assert(rem.note.contains("Weekly") && rem.note.contains("12:34") && rem.note.contains("I'll send them"), rem.note)
assert(wispReminder(fu[0], due: "2026-12-11", meeting: "W", start: friday, notes: URL(fileURLWithPath: "/elsewhere/notes.md"), vault: vault).file == "")
try! dropInWispInbox([rem], vault: vault)
let inbox = try! FileManager.default.contentsOfDirectory(atPath: wispInbox(vault).path)
assert(inbox.count == 1 && inbox[0].hasSuffix(".json") && !inbox[0].hasPrefix("."), "\(inbox)")
struct DropCheck: Decodable { var reminders: [WispReminder] }
let dropped = try! JSONDecoder().decode(DropCheck.self, from: Data(contentsOf: wispInbox(vault).appendingPathComponent(inbox[0])))
assert(dropped.reminders == [rem])
// Kinds and people: older output (no kind) is an action; an unknown kind too.
assert(fu.allSatisfy { $0.type == .action && $0.person == nil }, "\(fu)")
let kinds = parseFollowUps(#"{"followups":[{"kind":"oneonone","person":" Anna ","text":"Praise the launch","due":"","due_date":"","at":"3:10","quote":"great job"},{"kind":"takeaway","person":"","text":"Marco prefers written specs","due":"","due_date":"","at":"","quote":""},{"kind":"weird","person":"","text":"x","due":"","due_date":"","at":"","quote":""}]}"#)!
assert(kinds.map(\.type) == [.oneonone, .note, .action] && kinds[0].person == "Anna" && kinds[1].person == nil, "\(kinds)")
// A follow-up saved before kinds existed still decodes.
let oldSaved = try! JSONDecoder().decode([FollowUp].self, from: Data(#"[{"id":"\#(UUID().uuidString)","text":"old"}]"#.utf8))
assert(oldSaved[0].type == .action && oldSaved[0].person == nil)
// The people in Wisp: People/*.md, sorted, no hidden files.
assert(wispPeople(vault).isEmpty)
try! FileManager.default.createDirectory(at: wispPeopleDir(vault), withIntermediateDirectories: true)
for n in ["marco.md", "Anna.md", ".hidden.md", "notes.txt"] { try! "".write(to: wispPeopleDir(vault).appendingPathComponent(n), atomically: true, encoding: .utf8) }
assert(wispPeople(vault) == ["Anna", "marco"], "\(wispPeople(vault))")
let one = wispOneOnOne(kinds[0], person: "Anna", meeting: "Weekly", start: friday, notes: notesInVault, vault: vault)
assert(one == WispOneOnOne(id: "sr-" + kinds[0].id.uuidString.lowercased(), person: "Anna", kind: "oneonone", text: "Praise the launch",
                           meeting: "Weekly", date: "2026-12-11", file: "Meetings/2026-12-08 1000 Weekly/notes.md"), "\(one)")
assert(wispOneOnOne(kinds[1], person: "Marco", meeting: "W", start: friday, notes: nil, vault: vault).kind == "note", "old takeaway is a note")
// A follow-up saved with the old kind "takeaway" still decodes, as a note.
assert(try! JSONDecoder().decode([FollowUp].self, from: Data(#"[{"id":"\#(UUID().uuidString)","text":"t","kind":"takeaway"}]"#.utf8))[0].type == .note)
let noteKind = parseFollowUps(#"{"followups":[{"kind":"note","person":"Anna","text":"Vacation in January","due":"","due_date":"","at":"","quote":""}]}"#)!
assert(noteKind[0].type == .note && wispOneOnOne(noteKind[0], person: "Anna", meeting: "W", start: friday, notes: nil, vault: vault).kind == "note")
try! dropInWispPeopleInbox([one], vault: vault)
let peopleDrops = try! FileManager.default.contentsOfDirectory(atPath: wispPeopleInbox(vault).path)
assert(peopleDrops.count == 1 && peopleDrops[0].hasSuffix(".json") && !peopleDrops[0].hasPrefix("."), "\(peopleDrops)")
struct PeopleDropCheck: Decodable { var items: [WispOneOnOne] }
assert(try! JSONDecoder().decode(PeopleDropCheck.self, from: Data(contentsOf: wispPeopleInbox(vault).appendingPathComponent(peopleDrops[0]))).items == [one])
// The reminder drop is still the only *.json at the top of the inbox (an old Wisp merges those as reminders).
assert(try! FileManager.default.contentsOfDirectory(atPath: wispInbox(vault).path).filter { $0.hasSuffix(".json") } == inbox)
var jobWithFollowUps = before[0]
jobWithFollowUps.followUps = withState
assert(try! JSONDecoder().decode([Job].self, from: JSONEncoder().encode([jobWithFollowUps]))[0].followUps == withState)
print("Queue checks OK")

// The archive (Archive.swift).
let stamp = recordingStart("Jabra Speak 710-2026-12-02T140200")!
assert(stamp == ISO8601DateFormatter().date(from: "2026-12-02T14:02:00Z")!, "\(stamp)")
assert(recordingStart("no stamp") == nil)
assert(recordingSource("Jabra Speak 710-2026-12-02T140200") == "Jabra Speak 710")
let sample = "[00:05] Me: hi\n[00:40] Speaker 1: hello\n[1:02:31] Me: bye\n"
assert(transcriptMinutes(sample) == 63, "\(String(describing: transcriptMinutes(sample)))")
assert(transcriptMinutes("no stamps") == nil)
assert(transcriptSpeakers(sample) == ["Me", "Speaker 1"])
assert(notesTitle("# Weekly Sync\n2026-12-02\n## Summary") == "Weekly Sync")
assert(notesTitle("no title") == nil)
assert(archiveFolderName(name: "Q4 plan: a/b", start: stamp, timeZone: TimeZone(identifier: "UTC")!) == "2026-12-02 1402 Q4 plan- a-b")
assert(archiveFolderName(name: " ", start: stamp, timeZone: TimeZone(identifier: "UTC")!) == "2026-12-02 1402 Meeting")

let arch = FileManager.default.temporaryDirectory.appendingPathComponent("sr-archive-check-\(UUID().uuidString)")
let src = FileManager.default.temporaryDirectory.appendingPathComponent("sr-src-\(UUID().uuidString).txt")
try! sample.write(to: src, atomically: true, encoding: .utf8)
let meta = ArchiveMeta(name: "Weekly Sync", start: stamp, minutes: 63, source: "Jabra", speakers: ["Me", "Speaker 1"],
                       archived: stamp, editPrompt: nil)
let f1 = try! writeArchiveFolder(in: arch, meta: meta, transcript: src, original: nil, notes: nil)
let f2 = try! writeArchiveFolder(in: arch, meta: meta, transcript: src, original: nil, notes: nil)
assert(f2.lastPathComponent == f1.lastPathComponent + " 2", f2.lastPathComponent)
assert(FileManager.default.fileExists(atPath: arch.appendingPathComponent("CLAUDE.md").path))
assert(FileManager.default.fileExists(atPath: src.path), "the source must stay")
let loaded = loadArchive(arch)
assert(loaded.count == 2 && loaded[0].meta == meta && loaded[0].transcript == sample, "\(loaded)")
assert(loaded.allSatisfy(\.followUps.isEmpty))
// Follow-ups go into the meeting folder, and my changes there load again.
let f3 = try! writeArchiveFolder(in: arch, meta: meta, transcript: src, original: nil, notes: nil, followUps: withState)
assert(readFollowUps(f3.appendingPathComponent(followUpsFileName)) == withState)
var later = withState
later.removeFirst()
later[0].text = "Get the contract from Marco by Monday"
try! writeFollowUps(later, to: f3.appendingPathComponent(followUpsFileName))
assert(loadArchive(arch).first { $0.folder.lastPathComponent == f3.lastPathComponent }?.followUps == later)
// The last one confirmed or dismissed: the file goes.
try! writeFollowUps([], to: f3.appendingPathComponent(followUpsFileName))
assert(!FileManager.default.fileExists(atPath: f3.appendingPathComponent(followUpsFileName).path))
assert(readFollowUps(arch.appendingPathComponent("missing.json")).isEmpty)

// Moving the archive (into Wisp's vault).
let newArch = wispTmp.appendingPathComponent("vault/Meetings")
try! FileManager.default.createDirectory(at: newArch.appendingPathComponent(f1.lastPathComponent), withIntermediateDirectories: true)
assert(try! moveArchive(from: arch, to: newArch) == 3)
assert(!FileManager.default.fileExists(atPath: arch.path), "the old folder is empty, so it goes")
let movedNames = Set(loadArchive(newArch).map(\.folder.lastPathComponent))
assert(movedNames.isSuperset(of: [f1.lastPathComponent + " 2", f2.lastPathComponent, f3.lastPathComponent]), "\(movedNames)")
assert(try! String(contentsOf: newArch.appendingPathComponent("CLAUDE.md"), encoding: .utf8).contains(newArch.path))
assert(try! moveArchive(from: newArch, to: newArch) == 0)
assert(archiveMatches(loaded[0], "weekly HELLO"))
assert(!archiveMatches(loaded[0], "weekly nothere"))
assert(archiveSnippet(loaded[0], "hello") == "[00:40] Speaker 1: hello")
try? FileManager.default.removeItem(at: arch)
try? FileManager.default.removeItem(at: src)

// Meeting name from the calendar. Real answer shape from `claude -p --output-format json` (2026-12-02).
let at = { (s: String) in ISO8601DateFormatter().date(from: s)! }
let calArgs = calendarLookupArgs(from: at("2026-12-02T16:59:00Z"), to: at("2026-12-02T17:37:00Z"))
assert(!calArgs.contains("--setting-sources") && !calArgs.contains("--strict-mcp-config"), "they hide the claude.ai connectors")
assert(calArgs.contains(calendarTool) && calArgs.contains("ToolSearch") && !calArgs.contains(""), "\(calArgs)")
assert(calArgs.last!.contains("between 2026-12-02T16:59:00Z and 2026-12-02T17:37:00Z"))
let calSkill = calendarLookupArgs(from: at("2026-12-02T16:59:00Z"), to: at("2026-12-02T17:37:00Z"), skill: "cal", tools: ["Bash(date)"])
assert(calSkill.last!.hasPrefix("/cal Find the events") && calSkill.contains("ToolSearch,Skill,Bash") && calSkill.contains(calendarTool), "\(calSkill)")
assert(calendarLookupArgs(from: at("2026-12-02T16:59:00Z"), to: at("2026-12-02T17:37:00Z"), template: "a {from} b {to}").last == "a 2026-12-02T16:59:00Z b 2026-12-02T17:37:00Z")
let calOut = #"{"type":"result","is_error":false,"result":"```json\n{\"events\":[{\"title\":\"1 : 1 Joel/Oli\",\"start\":\"2026-12-02T17:30:00+01:00\",\"end\":\"2026-12-02T18:00:00+01:00\",\"allDay\":false},{\"title\":\"iOS27 taskforce - weekly \",\"start\":\"2026-12-02T18:00:00+01:00\",\"end\":\"2026-12-02T18:30:00+01:00\",\"allDay\":false},{\"title\":\"Holiday\",\"start\":\"2026-12-02\",\"end\":\"2026-12-03\",\"allDay\":true}]}\n```"}"#
guard case .events(let evs) = parseCalendarReply(calOut) else { fatalError("\(parseCalendarReply(calOut))") }
assert(evs.count == 2 && evs[1].title == "iOS27 taskforce - weekly " && evs[1].start == at("2026-12-02T17:00:00Z"), "\(evs)")
// Recorded 16:59:49 to about 17:36: the taskforce, not the 1:1 that ends 11 seconds in.
assert(pickCalendarEvent(evs, start: at("2026-12-02T16:59:49Z"), end: at("2026-12-02T17:36:49Z"))?.title == "iOS27 taskforce - weekly ")
// Recorded 16:29 to 16:52: the 1:1.
assert(pickCalendarEvent(evs, start: at("2026-12-02T16:29:00Z"), end: at("2026-12-02T16:52:00Z"))?.title == "1 : 1 Joel/Oli")
// Only 2 minutes of a 30-minute recording inside an event: no match.
assert(pickCalendarEvent(evs, start: at("2026-12-02T17:28:00Z"), end: at("2026-12-02T17:58:00Z")) == nil)
let allDay = [CalendarEvent(title: "Office", start: at("2026-12-02T00:00:00Z"), end: at("2026-12-03T00:00:00Z"), allDay: true)]
assert(pickCalendarEvent(allDay, start: at("2026-12-02T10:00:00Z"), end: at("2026-12-02T10:30:00Z")) == nil)
assert(parseCalendarReply(#"{"is_error":false,"result":"{\"events\":[]}"}"#) == .events([]))
assert(parseCalendarReply(#"{"is_error":false,"result":"{\"error\":\"no tool\"}"}"#) == .problem("no tool"))
assert(parseCalendarReply(#"{"is_error":true,"result":"Not logged in"}"#) == .problem("Not logged in"))
assert(parseCalendarReply("") == .problem("Claude gave no answer."))
if case .problem = parseCalendarReply(#"{"is_error":false,"result":"I could not do that."}"#) {} else { fatalError("prose must fail") }

// Markdown blocks for the Archive window.
let md = markdownBlocks("# Title\n\nSome **bold**\ntext.\n\n## Action items\n- [ ] Oli: send it\n  - sub\n2. two\n> quote\n---\n```\ncode  here\n```")
assert(md == [.heading(level: 1, text: "Title"), .paragraph("Some **bold**\ntext."), .heading(level: 2, text: "Action items"),
              .item(marker: "•", indent: 0, text: "☐ Oli: send it"), .item(marker: "•", indent: 1, text: "sub"),
              .item(marker: "2.", indent: 0, text: "two"), .quote("quote"), .rule, .code("code  here")], "\(md)")
assert(markdownBlocks("#hashtag") == [.paragraph("#hashtag")])
print("archive checks ok")
