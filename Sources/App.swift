import AppKit
import AVFoundation
import SwiftUI

// GUI apps do not get the shell PATH, so look in the usual install places.
func findTool(_ name: String) -> String? {
    ["~/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        .map { NSString(string: "\($0)/\(name)").expandingTildeInPath }
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

let catapPath = findTool("catap")
// Optional: transcribes the file after Stop. The Homebrew cask installs it (uv tool install <repo>/transcribe).
let transcribePath = findTool("sr-transcribe")
// Optional: fixes misheard names and terms in the transcript. See docs/decisions/0005-*.md.
let claudePath = findTool("claude")

func tildePath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}

let outputDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Music/Sound Recorder")
/// Hot words for the speech model. Claude adds new ones; the user can edit it.
let wordsFile = outputDir.appendingPathComponent("words.txt")

/// Opens the word list in the default text editor. Makes it first if it is missing.
func openWordList() {
    if !FileManager.default.fileExists(atPath: wordsFile.path) {
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        try? """
        # Words for Sound Recorder: names, product and team names, acronyms. One per line.
        # The speech model gets them as hints. "Fix names and terms with Claude" adds new ones.
        # Edit freely. Lines that start with # are skipped.

        """.write(to: wordsFile, atomically: true, encoding: .utf8)
    }
    NSWorkspace.shared.open(wordsFile)
}

func runCatap(_ args: [String]) -> String { runTool(catapPath, args) }

func runTool(_ path: String?, _ args: [String]) -> String {
    guard let path else { return "" }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// A host time set once, from any thread.
final class HostTime: @unchecked Sendable {
    private let lock = NSLock()
    private var t: UInt64 = 0
    var value: UInt64 { lock.withLock { t } }
    /// Sets the time if not set yet. Returns true the first time.
    func set(_ v: UInt64) -> Bool { lock.withLock { if t != 0 { return false }; t = v; return true } }
}

@MainActor
final class Recorder: ObservableObject {
    @Published var devices: [Device] = []
    @Published var mics: [Device] = []
    @Published var models: [ModelInfo] = []
    @Published var apps: [String] = []
    @Published var running: Process?
    @Published var started = Date()
    @Published private(set) var log = ""
    /// Recordings after Stop, oldest first. One job at a time is mixed, trimmed and transcribed,
    /// so the next recording can start at once. Saved, so the queue goes on after a restart.
    @Published var jobs: [Job] = Recorder.loadJobs() {
        didSet {
            if let data = try? JSONEncoder().encode(jobs) { UserDefaults.standard.set(data, forKey: "jobs") }
            loadJobText()
        }
    }
    /// Jobs that Claude writes meeting notes for now (the Summary button).
    @Published var summarizing: Set<UUID> = []
    /// Jobs that move to the archive now (Claude edit, notes, copy).
    @Published var archiving: Set<UUID> = []
    /// Jobs in another Claude step now (calendar, follow-ups), with what it does, for the status line.
    @Published var steps: [UUID: String] = [:]
    /// The job the "Move to Archive" sheet is open for, and the name typed there.
    @Published var archiveSheet: Job?
    @Published var archiveName = ""
    /// What the calendar lookup for the open sheet found, shown under the name. nil = no lookup.
    @Published var calendarNote: String?
    /// True while the calendar lookup runs. "Move to Archive" waits for it.
    @Published var calendarBusy = false
    /// The lookup that belongs to the open sheet. An older one that ends late is ignored.
    private var calendarLookup = UUID()
    /// The meetings in the archive folder, for the Archive list in the sidebar.
    let archive = ArchiveStore()
    /// A job runs now. Only one at a time: the speech models need most of the GPU memory.
    private var working = false
    /// Helper processes that run now. The app stops them when it quits.
    nonisolated let helpers = ProcessSet()
    /// The built-in system prompts by name (see promptSettings), from sr-transcribe and calendarPromptDefault.
    @Published var defaultPrompts = ["calendar": calendarPromptDefault]
    /// What went wrong last, shown in red in the record bar. nil = no problem.
    @Published var problem: String?
    /// Set to true to open the log window (MainView opens it and resets this).
    @Published var showLog = false
    /// What the sidebar of the main window has selected.
    @Published var selection: SidebarItem? = .recorder {
        didSet { loadJobText() }
    }
    /// The transcript and notes of the selected recording, read once, not on each redraw.
    @Published private(set) var jobText: JobText?
    /// What is being recorded, for the status line.
    @Published var recordingLabel = ""
    // UI selection lives here, not in @State: @State is a macro whose plugin ships only with full Xcode, not the Command Line Tools (brew builds).
    @Published var mode = UserDefaults.standard.integer(forKey: "mode") {
        didSet { UserDefaults.standard.set(mode, forKey: "mode") }
    }
    // The current pick. The user's last pick is saved apart (see ContentView.remembered), so a device
    // that is unplugged for a moment comes back after Refresh.
    @Published var deviceUID = ""
    @Published var app = ""
    @Published var micUID = ""
    /// Claude Code version and login, for Settings and the fix toggle. nil = not checked yet or unknown.
    @Published var claudeVersion = ""
    @Published var claudeStatus: ClaudeStatus?
    /// Installed, and not known to be logged out.
    var claudeReady: Bool { claudePath != nil && claudeStatus?.loggedIn != false }

    init() {
        let helpers = helpers
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            // A job that was stopped here starts again at the next app start (resumedJobs).
            helpers.terminateAll()
        }
        pump()
    }

    static func loadJobs() -> [Job] {
        guard let data = UserDefaults.standard.data(forKey: "jobs"),
              let jobs = try? JSONDecoder().decode([Job].self, from: data) else { return [] }
        return resumedJobs(jobs)
    }

    /// Adds to the log window. Keeps about the last 500 000 characters.
    func addLog(_ s: String) {
        log += s
        if log.count > 600_000 { log = String(log.suffix(500_000)) }
    }

    func refresh() {
        let list = runCatap(["list-devices"])
        devices = parseDevices(list)
        mics = parseDevices(list, kind: "input")
        apps = parseApps(runCatap(["list-apps", "--all"]))
        refreshModels()
        refreshClaude()
        refreshPrompts()
    }

    /// Reloads devices, apps and microphones, and picks the user's saved choices again.
    func reloadSources() {
        refresh()
        let saved = UserDefaults.standard
        let device = saved.string(forKey: "deviceUID") ?? ""
        deviceUID = devices.contains { $0.uid == device } ? device : devices.first?.uid ?? ""
        let app = saved.string(forKey: "app") ?? ""
        self.app = apps.contains(app) ? app : apps.first ?? ""
        let mic = saved.string(forKey: "micUID") ?? ""
        micUID = mics.contains { $0.uid == mic } ? mic : ""
    }

    func refreshPrompts() {
        guard transcribePath != nil, defaultPrompts["summary"] == nil else { return }
        Task.detached {
            let json = runTool(transcribePath, ["--default-prompts"])
            let prompts = (try? JSONDecoder().decode([String: String].self, from: Data(json.utf8))) ?? [:]
            await MainActor.run { self.defaultPrompts.merge(prompts) { _, new in new } }
        }
    }

    /// Asks claude for its version and login (a few 100 ms, so off the main thread).
    func refreshClaude() {
        guard claudePath != nil else { return }
        Task.detached {
            let version = runTool(claudePath, ["--version"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let status = parseClaudeStatus(runTool(claudePath, ["auth", "status"]))
            await MainActor.run { self.claudeVersion = version; self.claudeStatus = status }
        }
    }

    /// Asks sr-transcribe which model it uses and where it is stored (about 1 s, so off the main thread).
    func refreshModels() {
        guard transcribePath != nil else { return }
        Task.detached {
            let models = parseModelInfo(runTool(transcribePath, ["--info"]))
            await MainActor.run { self.models = models }
        }
    }

    /// micUID: also record this input device ("" = no mic). Then catap and the mic each write a
    /// track to <name>.tracks/, and after Stop the app mixes them into <name>.wav.
    func start(source: [String], label: String, micUID: String) {
        guard let catapPath else { return }
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "")
        let safe = label.replacingOccurrences(of: #"[/:]"#, with: "-", options: .regularExpression)
        let base = "\(safe)-\(stamp)"
        let file = outputDir.appendingPathComponent("\(base).wav")
        let tracks = outputDir.appendingPathComponent("\(base).tracks")
        let othersFile = micUID.isEmpty ? file : tracks.appendingPathComponent("others.wav")
        let micFile = tracks.appendingPathComponent("mic.wav")
        problem = nil
        recordingLabel = micUID.isEmpty ? label : "\(label) and your microphone"
        let tag = "[\(base)] "

        let mic: MicRecorder?
        do {
            if micUID.isEmpty {
                mic = nil
            } else {
                try FileManager.default.createDirectory(at: tracks, withIntermediateDirectories: true)
                mic = try MicRecorder(deviceUID: micUID, url: micFile)
            }
        } catch {
            problem = "Microphone: \(error.localizedDescription)"
            addLog(tag + problem! + "\n")
            return
        }
        let othersStart = HostTime()
        // catap output goes to the log after Stop, cleaned up in one piece (cleanCatapLog).
        let catapOut = LineTagger(tag)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: catapPath)
        p.arguments = ["record"] + source + ["-o", othersFile.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            _ = catapOut.feed(s)
            // catap prints this once capture runs. Start the mic now, so both tracks start together.
            if let mic, s.contains("Recording..."), othersStart.set(mach_absolute_time()) {
                // Warn during the recording, not only after Stop, if the mic sends nothing.
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                    if mic.firstHostTime == 0 {
                        Task { @MainActor in
                            if self.running === p {
                                self.problem = "The microphone sends no audio. Check the microphone, or stop and try again."
                            }
                        }
                    }
                }
                do { try mic.start() } catch {
                    Task { @MainActor in
                        self.addLog(tag + "Microphone: \(error.localizedDescription)\n")
                        self.problem = "Microphone: \(error.localizedDescription)"
                    }
                }
            }
        }
        p.terminationHandler = { _ in
            // Only the quick part here. Mix, trim and transcript go to the queue (pump),
            // so the next recording can start at once.
            var micOffset: Double?
            if let mic {
                mic.stop()
                if mic.firstHostTime != 0, othersStart.value != 0 {
                    micOffset = AVAudioTime.seconds(forHostTime: mic.firstHostTime)
                        - AVAudioTime.seconds(forHostTime: othersStart.value)
                }
            }
            let saved = FileManager.default.fileExists(atPath: othersFile.path)
            Task { @MainActor in
                pipe.fileHandleForReading.readabilityHandler = nil
                self.addLog(tagLines(cleanCatapLog(catapOut.text, withMic: mic != nil), tag))
                if self.running === p { self.running = nil }
                guard saved else {
                    self.problem = "Nothing was saved. Open the log for details."
                    self.showLog = true
                    return
                }
                // The steps as they are set at Stop. Changes after this do not change the job.
                let steps = PipelineSteps.current(claude: self.claudeReady, transcriber: transcribePath != nil)
                self.jobs.append(Job(name: label, file: file, trim: steps.trim, transcribe: steps.transcribe, fix: steps.fix,
                                     trashAudio: steps.trashAudio, summarize: steps.notes, nameFromCalendar: steps.calendar,
                                     findFollowUps: steps.followUps, autoArchive: steps.archive,
                                     hasMic: mic != nil, micOffset: micOffset))
                self.pump()
            }
        }
        do {
            try p.run()
            running = p
            started = Date()
        } catch {
            problem = "Could not start catap: \(error.localizedDescription)"
            addLog(tag + problem! + "\n")
        }
    }

    // catap saves the file on Ctrl+C, so send SIGINT.
    func stop() { running?.interrupt() }

    /// Starts the next waiting job, if no job runs now. The steps, in order: mix and trim, transcript
    /// (with the name fix), name from the calendar, meeting notes, follow-ups, and the archive.
    /// After a restart, each step that is done already is skipped.
    func pump() {
        guard !working, let i = jobs.firstIndex(where: { $0.state == .waiting }) else { return }
        working = true
        jobs[i].state = .working
        jobs[i].problem = nil
        let job = jobs[i]
        Task.detached {
            var j = job
            let tag = "[\(j.file.deletingPathExtension().lastPathComponent)] "
            if !j.prepared {
                j = self.prepare(j)
                await self.save(j)
            }
            if j.state == .working, j.transcript == nil {
                j = self.transcribe(j)
                await self.save(j)
            }
            if j.state == .working, j.nameFromCalendar == true, j.title == nil, let claudePath {
                await self.setStep(job.id, "Looking in your calendar…")
                if case .found(let title) = self.calendarName(j, claude: claudePath, tag: tag) { j.title = title }
                await self.setStep(job.id, nil)
                await self.save(j)
            }
            if j.state == .working, j.summarize == true, let txt = j.transcript, j.summary == nil,
               let claudePath, let transcribePath {
                await MainActor.run { _ = self.summarizing.insert(job.id) }
                if let problem = self.writeSummary(txt, claude: claudePath, transcribePath: transcribePath, tag: tag) {
                    j.problem = problem // the transcript is there, so the job is still done
                } else {
                    j.summary = j.summaryFile
                }
                await MainActor.run { _ = self.summarizing.remove(job.id) }
                await self.save(j)
            }
            if j.state == .working, j.findFollowUps == true, let txt = j.transcript, j.followUps == nil,
               let claudePath, let transcribePath {
                await self.setStep(job.id, "Finding your follow-ups…")
                let (list, problem) = self.findFollowUps(txt, claude: claudePath, transcribePath: transcribePath, tag: tag)
                if let list { j.followUps = list } else { j.problem = problem }
                await self.setStep(job.id, nil)
            }
            if j.state == .working { j.state = .done }
            let end = j
            await MainActor.run {
                self.update(end)
                self.working = false
                self.refreshModels() // the first run downloads the model
                if end.state == .done, end.autoArchive == true, end.transcript != nil {
                    if end.problem == nil {
                        self.autoArchive(end)
                    } else {
                        self.addLog(tag + "Not moved to the archive by itself, because of a problem: \(end.problem!)\n")
                    }
                }
                self.pump()
            }
        }
    }

    /// Saves a step's result to the job list.
    nonisolated private func save(_ job: Job) async {
        await MainActor.run { self.update(job) }
    }

    nonisolated private func setStep(_ id: UUID, _ text: String?) async {
        await MainActor.run { self.steps[id] = text }
    }

    /// True while Claude works on the job, or it moves to the archive.
    func isBusy(_ id: UUID) -> Bool {
        summarizing.contains(id) || archiving.contains(id) || steps[id] != nil
    }

    /// The last pipeline step: to the archive, named after the calendar event, else the notes title.
    private func autoArchive(_ job: Job) {
        let notes = job.summary.flatMap { try? String(contentsOf: $0, encoding: .utf8) }.flatMap(notesTitle)
        let name = job.title ?? notes ?? job.name
        addLog("[\(job.file.deletingPathExtension().lastPathComponent)] Moving to the archive by itself as: \(name)\n")
        moveToArchive(job.id, name: name, prompt: "", writeNotes: job.summarize == true)
    }

    /// Changes the job in the list, if it is still there.
    private func update(_ job: Job) {
        if let i = jobs.firstIndex(where: { $0.id == job.id }) { jobs[i] = job }
    }

    /// Runs a failed job again from the step where it stopped.
    func retry(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].state == .failed else { return }
        jobs[i].state = .waiting
        jobs[i].problem = nil
        pump()
    }

    /// Takes done and failed jobs off the list. The files stay.
    func clearFinished() {
        jobs.removeAll { $0.finished && !isBusy($0.id) }
    }

    /// Opens the "Move to Archive" sheet. Suggests the calendar name the pipeline found, else the title
    /// of the meeting notes, then the title of the Google Calendar event at the time of the recording,
    /// if Claude finds one. A name the user typed in the meantime stays. See docs/decisions/0009-*.md.
    func askArchive(_ job: Job) {
        let notesName = (try? String(contentsOf: job.summaryFile, encoding: .utf8)).flatMap(notesTitle) ?? ""
        archiveName = job.title ?? notesName
        archiveSheet = job
        calendarNote = job.title == nil ? nil : "Name from your calendar."
        calendarBusy = false
        let lookup = UUID()
        calendarLookup = lookup
        guard job.title == nil, Pref.get(Pref.calendar), claudeReady, let claudePath else { return }
        let tag = "[\(job.file.deletingPathExtension().lastPathComponent)] "
        calendarBusy = true
        calendarNote = "Looking in your calendar…"
        Task.detached {
            let found = self.calendarName(job, claude: claudePath, tag: tag)
            await MainActor.run {
                guard self.calendarLookup == lookup else { return }
                self.calendarBusy = false
                switch found {
                case .found(let title):
                    if let i = self.jobs.firstIndex(where: { $0.id == job.id }) { self.jobs[i].title = title }
                    if self.archiveName == notesName {
                        self.archiveName = title
                        self.calendarNote = "Name from your calendar."
                    } else {
                        self.calendarNote = "Your calendar says: \(title)"
                    }
                case .none:
                    self.calendarNote = "No calendar event at the time of this recording."
                case .failed:
                    self.calendarNote = "Could not read your calendar. Details are in the log."
                }
            }
        }
    }

    enum CalendarName { case found(String), none, failed }

    /// The title of the Google Calendar event at the time of the job, from Claude. Off the main thread.
    /// Writes what it found to the log.
    nonisolated func calendarName(_ job: Job, claude: String, tag: String) -> CalendarName {
        let start = recordingStart(job.file.deletingPathExtension().lastPathComponent) ?? job.created
        let text = job.transcript.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let end = start.addingTimeInterval(Double(transcriptMinutes(text) ?? 30) * 60)
        // The claude.ai connectors load in the background, so a first try can find no calendar
        // tool (seen on 2026-12-03; the same call worked again right after). Try up to 3 times.
        var tried = lookUpCalendar(claude: claude, from: start, to: end)
        for _ in 1..<3 {
            guard case .problem(let why) = tried, !why.contains("60 seconds") else { break }
            tried = lookUpCalendar(claude: claude, from: start, to: end)
        }
        let log: String, result: CalendarName
        switch tried {
        case .events(let events):
            if let event = pickCalendarEvent(events, start: start, end: end) {
                let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
                (log, result) = ("Calendar: \(title)", .found(title))
            } else {
                (log, result) = ("Calendar: no event at the time of the recording (\(events.count) nearby).", .none)
            }
        case .problem(let why):
            (log, result) = ("Calendar lookup failed: \(why)", .failed)
        }
        Task { @MainActor in self.addLog(tag + log + "\n") }
        return result
    }

    /// Asks Claude for the Google Calendar events between `from` and `to`, through the claude.ai
    /// connector. Off the main thread. Gives up after 60 seconds.
    nonisolated func lookUpCalendar(claude: String, from: Date, to: Date) -> CalendarReply {
        let fm = FileManager.default
        // An empty folder, so no CLAUDE.md or project settings of some folder come in.
        let dir = fm.temporaryDirectory.appendingPathComponent("sr-calendar-\(UUID().uuidString)")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        // A file, not a pipe: a full pipe would block claude while we wait for it to end.
        let out = dir.appendingPathComponent("reply.json")
        fm.createFile(atPath: out.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: out) else { return .problem("Could not make a temporary file.") }
        defer { try? handle.close() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = calendarLookupArgs(from: from, to: to, template: customPrompt("calendar") ?? calendarPromptDefault,
                                         skill: stepSkill("calendar"),
                                         tools: settingLines(UserDefaults.standard.string(forKey: Pref.skillTools) ?? ""))
        p.currentDirectoryURL = dir
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = handle
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return .problem("Could not start claude: \(error.localizedDescription)") }
        helpers.add(p)
        defer { helpers.remove(p) }
        if done.wait(timeout: .now() + 60) == .timedOut {
            p.terminate()
            return .problem("Claude did not answer in 60 seconds.")
        }
        return parseCalendarReply((try? String(contentsOf: out, encoding: .utf8)) ?? "")
    }

    /// Moves a transcribed job to the archive: Claude changes the transcript as `prompt` asks (if
    /// any), Claude writes meeting notes if there are none (or the text changed), the files are copied
    /// to a new meeting folder, and then the recording files go to the Trash. A failure changes nothing.
    /// writeNotes: false = no new notes, only for the pipeline when its notes step is off.
    func moveToArchive(_ id: UUID, name: String, prompt: String, writeNotes: Bool = true) {
        guard let job = jobs.first(where: { $0.id == id }), job.transcript != nil, !isBusy(id) else { return }
        archiving.insert(id)
        if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].problem = nil }
        let claude = claudeReady ? claudePath : nil
        let dir = archiveDir()
        let tag = "[\(job.file.deletingPathExtension().lastPathComponent)] "
        Task.detached {
            let (folder, problem) = self.archiveJob(job, name: name, prompt: prompt, writeNotes: writeNotes,
                                                    claude: claude, dir: dir, tag: tag)
            await MainActor.run {
                self.archiving.remove(id)
                if let folder {
                    self.addLog(tag + "Moved to the archive: \(folder.path)\n")
                    // The meeting takes the recording's place in the sidebar.
                    if self.selection == .job(id) { self.selection = .meeting(folder.path) }
                    self.jobs.removeAll { $0.id == id }
                    self.archive.reload()
                } else if let i = self.jobs.firstIndex(where: { $0.id == id }) {
                    self.addLog(tag + (problem ?? "") + "\n")
                    self.jobs[i].problem = problem
                }
            }
        }
    }

    /// Moves a finished job's files (audio, tracks, transcript, notes) to the Trash and takes it off
    /// the list. For recordings not worth keeping. The Trash, not a delete, so they can come back.
    func trashJob(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }), job.finished, !isBusy(id) else { return }
        let fm = FileManager.default
        var files = [job.file, job.tracks, job.transcriptFile, job.summaryFile, job.followUpsFile]
        if let txt = job.transcript {
            files += [txt, txt.deletingPathExtension().appendingPathExtension("original.txt")]
        }
        let tag = "[\(job.file.deletingPathExtension().lastPathComponent)] "
        for f in Set(files) where fm.fileExists(atPath: f.path) {
            do { try fm.trashItem(at: f, resultingItemURL: nil) } catch {
                addLog(tag + "Could not move \(f.lastPathComponent) to the Trash: \(error.localizedDescription)\n")
            }
        }
        addLog(tag + "Moved the recording to the Trash\n")
        if selection == .job(id) { selection = .recorder }
        jobs.removeAll { $0.id == id }
    }

    /// The work of moveToArchive, off the main thread. Returns the meeting folder, or a problem.
    nonisolated func archiveJob(_ job: Job, name: String, prompt: String, writeNotes: Bool, claude: String?,
                                dir: URL, tag: String) -> (URL?, String?) {
        let fm = FileManager.default
        guard let txt = job.transcript, fm.fileExists(atPath: txt.path) else { return (nil, "The transcript file is missing.") }
        let original = txt.deletingPathExtension().appendingPathExtension("original.txt")
        let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        var edited = false
        if !request.isEmpty {
            guard let claude, let transcribePath else {
                return (nil, "Claude Code is not ready, so the prompt cannot run. Empty the prompt, or log in to Claude Code.")
            }
            let before = try? Data(contentsOf: txt)
            let (out, failed) = runHelper(transcribePath, [txt.path, "--edit", request, "--claude", claude, "--words", wordsFile.path], tag: tag)
            if failed != nil { return (nil, lastProblem(out) ?? "Claude could not change the transcript. Open the log for details.") }
            edited = (try? Data(contentsOf: txt)) != before
        }
        var notes: URL? = fm.fileExists(atPath: job.summaryFile.path) ? job.summaryFile : nil
        if (notes == nil && writeNotes) || (notes != nil && edited), let claude, let transcribePath {
            if let problem = writeSummary(txt, claude: claude, transcribePath: transcribePath, tag: tag) { return (nil, problem) }
            notes = job.summaryFile
        }
        let text = (try? String(contentsOf: txt, encoding: .utf8)) ?? ""
        let stem = job.file.deletingPathExtension().lastPathComponent
        let meta = ArchiveMeta(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                               start: recordingStart(stem) ?? job.created, minutes: transcriptMinutes(text),
                               source: job.name, speakers: transcriptSpeakers(text), archived: Date(),
                               editPrompt: edited ? request : nil)
        let folder: URL
        do {
            folder = try writeArchiveFolder(in: dir, meta: meta, transcript: txt,
                                            original: fm.fileExists(atPath: original.path) ? original : nil, notes: notes,
                                            followUps: job.followUps)
        } catch {
            return (nil, "Could not write to the archive: \(error.localizedDescription)")
        }
        // The archive has a copy now. The Trash, not a delete, so the recording can still come back.
        for f in [txt, original, job.summaryFile, job.followUpsFile, job.file, job.tracks] where fm.fileExists(atPath: f.path) {
            try? fm.trashItem(at: f, resultingItemURL: nil)
        }
        return (folder, nil)
    }

    /// Mixes in the microphone and trims silence. Off the main thread. Can run again after
    /// a restart: the mix starts again from the tracks, and a second trim finds nothing to cut.
    nonisolated func prepare(_ job: Job) -> Job {
        var j = job
        let fm = FileManager.default
        let tag = "[\(j.file.deletingPathExtension().lastPathComponent)] "
        var note = ""
        var mixed = false
        if j.hasMic {
            let others = j.tracks.appendingPathComponent("others.wav")
            if fm.fileExists(atPath: others.path) {
                if let offset = j.micOffset {
                    do {
                        try mixTracks(others: others, mic: j.tracks.appendingPathComponent("mic.wav"), micOffset: offset, to: j.file)
                        mixed = true
                        note += "Mixed in the microphone\n"
                    } catch {
                        note += "Mix failed, saved without the microphone: \(error.localizedDescription)\n"
                        j.problem = "Could not mix in the microphone. Saved without it."
                    }
                } else {
                    note += "The microphone recorded nothing, saved without it\n"
                    j.problem = "The microphone recorded nothing. Saved without it."
                }
                if !mixed {
                    try? fm.removeItem(at: j.file)
                    try? fm.copyItem(at: others, to: j.file)
                }
            }
        }
        var trimStart = 0.0
        if j.trim, fm.fileExists(atPath: j.file.path) {
            do {
                if let t = try trimSilence(j.file) {
                    trimStart = t.start
                    note += String(format: "Trimmed silence: %.1f s -> %.1f s\n", t.before, t.after)
                }
            } catch {
                note += "Trim failed, kept the untrimmed file: \(error.localizedDescription)\n"
                j.problem = "Could not trim silence. Kept the full recording."
            }
        }
        if mixed, let offset = j.micOffset {
            // Tells sr-transcribe how to label speakers: "Me" from mic.wav, "Others" from others.wav.
            let meta: [String: Any] = ["me": "mic.wav", "others": "others.wav",
                                       "me_offset": offset, "trim_start": trimStart]
            if let data = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: j.tracks.appendingPathComponent("tracks.json"))
            }
        }
        if fm.fileExists(atPath: j.file.path) {
            j.prepared = true
        } else {
            note += "The audio file is missing: \(j.file.path)\n"
            j.state = .failed
            j.problem = "The audio file is missing. Open the log for details."
        }
        let out = tagLines(note, tag)
        Task { @MainActor in self.addLog(out) }
        return j
    }

    /// Runs sr-transcribe on the job's file and waits. Off the main thread: it takes about
    /// 1/25 of the recording length, plus the model download the first time.
    /// fix: Claude fixes names and terms after. trashAudio: moves the audio to the Trash if the transcript is there.
    nonisolated func transcribe(_ job: Job) -> Job {
        var j = job
        guard j.transcribe, let transcribePath else { return j }
        let tag = "[\(j.file.deletingPathExtension().lastPathComponent)] "
        let (output, failed) = runHelper(transcribePath,
                                         [j.file.path, "--words", wordsFile.path] + (j.fix && claudePath != nil ? ["--claude", claudePath!] : []),
                                         tag: tag)
        var note = failed ?? ""
        let txt = j.transcriptFile
        guard failed == nil, FileManager.default.fileExists(atPath: txt.path) else {
            let out = tagLines(note, tag)
            Task { @MainActor in self.addLog(out) }
            j.state = .failed
            j.problem = "The transcript failed. Open the log for details."
            return j
        }
        j.transcript = txt
        // sr-transcribe reports problems that did not stop it as "Problem: ..." lines.
        if let p = lastProblem(output) { j.problem = p }
        if j.trashAudio {
            // The Trash, not a delete: a wrong transcript can still be redone from the audio.
            do {
                try FileManager.default.trashItem(at: j.file, resultingItemURL: nil)
                if FileManager.default.fileExists(atPath: j.tracks.path) {
                    try FileManager.default.trashItem(at: j.tracks, resultingItemURL: nil)
                }
                j.audioTrashed = true
                note += "Moved the audio to the Trash\n"
            } catch {
                note += "Could not move the audio to the Trash: \(error.localizedDescription)\n"
            }
        }
        let out = tagLines(note, tag)
        Task { @MainActor in self.addLog(out) }
        return j
    }

    /// Reads the selected recording's files again when the selection or the files change.
    private func loadJobText() {
        guard case .job(let id) = selection, let job = jobs.first(where: { $0.id == id }) else {
            if jobText != nil { jobText = nil }
            if case .job = selection { selection = .recorder }
            return
        }
        let key = JobText.Key(id: id, notesFile: job.summary, transcriptFile: job.transcript, state: job.state)
        if jobText?.key == key { return }
        func read(_ url: URL?) -> String? { url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } }
        jobText = JobText(key: key, notes: read(job.summary), transcript: read(job.transcript))
    }

    /// Claude writes the job's meeting notes. If the job is still selected, its notes show.
    /// Can run while another job is transcribed: Claude runs off this Mac.
    func summary(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }), let txt = job.transcript,
              let transcribePath, let claudePath, !isBusy(id) else { return }
        let dest = job.summaryFile
        if FileManager.default.fileExists(atPath: dest.path) {
            if job.summary != dest { update({ var j = job; j.summary = dest; return j }()) }
            if selection == .job(id) { archive.showTranscript = false }
            return
        }
        summarizing.insert(id)
        let tag = "[\(job.file.deletingPathExtension().lastPathComponent)] "
        Task.detached {
            let problem = self.writeSummary(txt, claude: claudePath, transcribePath: transcribePath, tag: tag)
            await MainActor.run {
                self.summarizing.remove(id)
                guard let i = self.jobs.firstIndex(where: { $0.id == id }) else { return }
                if let problem {
                    self.jobs[i].problem = problem
                } else {
                    self.jobs[i].summary = dest
                    if self.selection == .job(id) { self.archive.showTranscript = false }
                }
            }
        }
    }

    /// Claude writes <name>.summary.md from the transcript. Off the main thread. Returns a problem, or nil if it worked.
    nonisolated func writeSummary(_ txt: URL, claude: String, transcribePath: String, tag: String) -> String? {
        let (output, failed) = runHelper(transcribePath, [txt.path, "--summary", "--claude", claude, "--words", wordsFile.path], tag: tag)
        let dest = txt.deletingPathExtension().appendingPathExtension("summary.md")
        if failed == nil, FileManager.default.fileExists(atPath: dest.path) { return nil }
        if let failed { Task { @MainActor in self.addLog(tagLines(failed, tag)) } }
        return lastProblem(output) ?? "The summary failed. Open the log for details."
    }

    /// Claude finds my follow-ups in a recording that has a transcript (the Find Follow-ups button).
    func followUps(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }), let txt = job.transcript,
              let transcribePath, let claudePath, !isBusy(id) else { return }
        steps[id] = "Finding your follow-ups…"
        if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].problem = nil }
        let tag = "[\(job.file.deletingPathExtension().lastPathComponent)] "
        Task.detached {
            let (list, problem) = self.findFollowUps(txt, claude: claudePath, transcribePath: transcribePath, tag: tag)
            await MainActor.run {
                self.steps[id] = nil
                guard let i = self.jobs.firstIndex(where: { $0.id == id }) else { return }
                if let list {
                    self.jobs[i].followUps = list
                    if !list.isEmpty { self.selection = .followUps }
                } else {
                    self.jobs[i].problem = problem
                }
            }
        }
    }

    /// Claude finds my follow-ups in the transcript. Off the main thread. Returns them, or a problem.
    nonisolated func findFollowUps(_ txt: URL, claude: String, transcribePath: String, tag: String) -> ([FollowUp]?, String?) {
        let dest = txt.deletingPathExtension().appendingPathExtension("followups.json")
        defer { try? FileManager.default.removeItem(at: dest) }
        let people = wispVault().map(wispPeople) ?? []
        let (output, failed) = runHelper(transcribePath, [txt.path, "--followups", "--claude", claude, "--words", wordsFile.path]
                                         + people.flatMap { ["--people", $0] }, tag: tag)
        if failed == nil, let list = (try? String(contentsOf: dest, encoding: .utf8)).flatMap(parseFollowUps) {
            return (list, nil)
        }
        if let failed { Task { @MainActor in self.addLog(tagLines(failed, tag)) } }
        return (nil, lastProblem(output) ?? "Finding the follow-ups failed. Open the log for details.")
    }

    /// Saves my changes to a recording's follow-ups (Follow-ups page).
    func setFollowUps(_ id: UUID, _ list: [FollowUp]) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].followUps = list }
    }

    /// Runs a tool, adds its output to the log line by line with `tag`, and waits.
    /// Returns all output, and a log note if it failed.
    nonisolated func runHelper(_ path: String, _ args: [String], tag: String) -> (output: String, failed: String?) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.standardInput = FileHandle.nullDevice
        // sr-transcribe gets, from Settings > Claude Steps, each step's own prompt or skill, and the
        // tools the skills may use. The calendar step runs here in the app.
        p.arguments = args + (path == transcribePath ? promptSettings.filter { $0.name != "calendar" }.flatMap { s in
            if let skill = stepSkill(s.name) { return ["--skill", "\(s.name)=\(skill)"] }
            return customPrompt(s.name).map { ["--prompt", "\(s.name)=\($0)"] } ?? []
        } + settingLines(UserDefaults.standard.string(forKey: Pref.skillTools) ?? "").flatMap { ["--allow", $0] } : [])
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let lines = LineTagger(tag)
        pipe.fileHandleForReading.readabilityHandler = { h in
            let s = lines.feed(String(decoding: h.availableData, as: UTF8.self))
            if !s.isEmpty { Task { @MainActor in self.addLog(s) } }
        }
        let name = URL(fileURLWithPath: path).lastPathComponent
        do {
            try p.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return ("", "Could not start \(name): \(error.localizedDescription)\n")
        }
        helpers.add(p)
        p.waitUntilExit()
        helpers.remove(p)
        pipe.fileHandleForReading.readabilityHandler = nil
        // Output that came after the last read.
        let last = lines.feed(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)) + lines.flush()
        if !last.isEmpty { Task { @MainActor in self.addLog(last) } }
        return (lines.text, p.terminationStatus == 0 ? nil : "\(name) failed (exit \(p.terminationStatus))\n")
    }
}

/// The "New Recording" page: where to record from and what happens after Stop.
/// The record button itself is at the bottom of the sidebar, so it is there on every page.
struct ContentView: View {
    @ObservedObject var r: Recorder
    @AppStorage(Pref.pipeline.0) private var pipeline = Pref.pipeline.1
    // Not used here, but a change in Settings redraws the list of steps.
    @AppStorage(Pref.trim.0) private var trim = Pref.trim.1
    @AppStorage(Pref.transcribe.0) private var transcribe = Pref.transcribe.1
    @AppStorage(Pref.fix.0) private var fix = Pref.fix.1
    @AppStorage(Pref.calendar.0) private var calendar = Pref.calendar.1
    @AppStorage(Pref.notes.0) private var notes = Pref.notes.1
    @AppStorage(Pref.followUps.0) private var followUps = Pref.followUps.1
    @AppStorage(Pref.trashAudio.0) private var trashAudio = Pref.trashAudio.1
    @AppStorage(Pref.archive.0) private var autoArchive = Pref.archive.1

    /// Only a running recording locks the source. Jobs in the queue keep the steps they had at Stop.
    private var busy: Bool { r.running != nil }

    var body: some View {
        Form {
            if catapPath == nil {
                Section {
                    Text("catap is not installed, so nothing can be recorded. Install it in Terminal with: uv tool install catap")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
            sourceSection
            afterSection
            Section {
                Text("Recordings save to \(tildePath(outputDir.path)). Click the red button at the bottom of the sidebar, or press ⌘R.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        // Runs again each time this page shows. Not while recording: the pickers are locked then.
        .onAppear { if r.running == nil { refresh() } }
    }

    private var sourceSection: some View {
        Section {
            Picker("Record from", selection: $r.mode) {
                Text("Output device").tag(0)
                Text("App").tag(1)
            }
            .pickerStyle(.segmented)

            if r.mode == 0 {
                Picker("Device", selection: remembered(\.deviceUID, "deviceUID")) {
                    ForEach(r.devices, id: \.uid) { Text($0.name).tag($0.uid) }
                }
            } else {
                Picker("App", selection: remembered(\.app, "app")) {
                    if r.apps.isEmpty { Text("No app is playing audio").tag("") }
                    ForEach(r.apps, id: \.self) { Text($0).tag($0) }
                }
            }

            Picker("Microphone", selection: remembered(\.micUID, "micUID")) {
                Text("Off").tag("")
                ForEach(r.mics, id: \.uid) { Text($0.name).tag($0.uid) }
            }
            .help("Records your own voice too. A call app can use the same microphone at the same time.")
            if !r.micUID.isEmpty {
                Text("Use headphones. With speakers, the microphone also records the others.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text("Source")
                Spacer()
                HelpButton()
                Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Reload devices, apps and microphones")
                    .accessibilityLabel("Reload devices, apps and microphones")
            }
        }
        .disabled(busy)
    }

    /// Only the main switch. The steps are in Settings > Pipeline.
    private var afterSection: some View {
        Section("After recording") {
            Toggle("Run the transcript pipeline", isOn: $pipeline)
                .disabled(transcribePath == nil)
                .help("After Stop: the transcript, and the steps you picked in Settings > Pipeline")
            Group {
                if transcribePath == nil {
                    Text("The transcription helper is not installed. In a clone of this repo, run: uv tool install ./transcribe")
                        .textSelection(.enabled)
                } else {
                    let steps = PipelineSteps.current(claude: r.claudeReady, transcriber: true)
                    if steps.transcribe {
                        Text("Steps: " + steps.names.joined(separator: ", ") + ".")
                    } else {
                        Text(pipeline ? "Write a transcript is off in Settings, so only the audio is saved."
                                      : "Only the audio is saved.")
                    }
                    if steps.transcribe, !r.claudeReady {
                        Text(claudePath == nil ? "Claude Code is not installed, so the Claude steps are off."
                                               : "Claude Code is not logged in, so the Claude steps are off. In Terminal, run: claude, then /login")
                            .textSelection(.enabled)
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            SettingsLink { Text("Change the Steps…") }
                .help("Open Settings > Pipeline")
        }
        // Not locked while recording: the job takes the steps at Stop.
    }

    private func refresh() { r.reloadSources() }

    /// A picker binding that also saves the user's pick for the next app start.
    private func remembered(_ key: ReferenceWritableKeyPath<Recorder, String>, _ name: String) -> Binding<String> {
        Binding(get: { r[keyPath: key] }, set: {
            r[keyPath: key] = $0
            UserDefaults.standard.set($0, forKey: name)
        })
    }
}

@main
struct SoundRecorderApp: App {
    @StateObject private var r = Recorder()

    var body: some Scene {
        // One window: the sidebar lists recordings and archived meetings, the detail shows the pick. See MainView.
        Window("Sound Recorder", id: "main") { MainView(r: r) }
            .defaultSize(width: 1040, height: 680)
            .commands {
                HelpCommands()
                AppCommands(r: r)
            }
        Window("Log", id: "log") { LogView(r: r) }
        Settings { SettingsView(r: r) }
        Window("How Sound Recorder Works", id: "help") { HelpView() }
            .windowResizability(.contentSize)
    }
}

struct LogView: View {
    @ObservedObject var r: Recorder

    var body: some View {
        ScrollView {
            Text(r.log.isEmpty ? "Nothing yet." : r.log)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .frame(minWidth: 400, minHeight: 300)
    }
}

/// Log window, sidebar shortcuts and word list, in the menu bar.
struct AppCommands: Commands {
    @ObservedObject var r: Recorder
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Edit Word List…", action: openWordList)
        }
        // Find in the notes or the transcript. See DocumentText.
        CommandGroup(after: .textEditing) {
            Section {
                Button("Find…") { documentFind(.showFindInterface) }
                    .keyboardShortcut("f")
                Button("Find Next") { documentFind(.nextMatch) }
                    .keyboardShortcut("g")
                Button("Find Previous") { documentFind(.previousMatch) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Use Selection for Find") { documentFind(.setSearchString) }
                    .keyboardShortcut("e")
            }
        }
        CommandGroup(before: .windowList) {
            Button("Log") { openWindow(id: "log") }
                .keyboardShortcut("l", modifiers: .command)
            Button("New Recording") { show(.recorder) }
                .keyboardShortcut("1", modifiers: .command)
            Button("Meeting Archive") { show(r.archive.results.first.map { .meeting($0.id) } ?? .recorder) }
                .keyboardShortcut("2", modifiers: .command)
            Button("Follow-ups") { show(.followUps) }
                .keyboardShortcut("3", modifiers: .command)
        }
    }

    /// Brings the main window back if it was closed, then selects the item in the sidebar.
    private func show(_ item: SidebarItem) {
        openWindow(id: "main")
        r.selection = item
    }
}

/// Opened with Sound Recorder > Settings (⌘,), or Change the Steps on the New Recording page.
struct SettingsView: View {
    @ObservedObject var r: Recorder

    var body: some View {
        TabView {
            PipelineSettings(r: r)
                .tabItem { Label("Pipeline", systemImage: "arrow.down.forward.and.arrow.up.backward") }
            TranscriptSettings(r: r)
                .tabItem { Label("Transcript", systemImage: "text.bubble") }
            PromptsSettings(r: r)
                .tabItem { Label("Claude Steps", systemImage: "text.quote") }
            ArchiveSettings(r: r)
                .tabItem { Label("Archive", systemImage: "archivebox") }
            ClaudeSettings(r: r)
                .tabItem { Label("Claude Code", systemImage: "sparkles") }
        }
        .frame(width: 500)
    }
}

/// What happens after Stop. Each recording keeps the steps it had at Stop (Job).
struct PipelineSettings: View {
    @ObservedObject var r: Recorder
    @AppStorage(Pref.pipeline.0) private var pipeline = Pref.pipeline.1
    @AppStorage(Pref.trim.0) private var trim = Pref.trim.1
    @AppStorage(Pref.transcribe.0) private var transcribe = Pref.transcribe.1
    @AppStorage(Pref.fix.0) private var fix = Pref.fix.1
    @AppStorage(Pref.calendar.0) private var calendar = Pref.calendar.1
    @AppStorage(Pref.notes.0) private var notes = Pref.notes.1
    @AppStorage(Pref.followUps.0) private var followUps = Pref.followUps.1
    @AppStorage(Pref.trashAudio.0) private var trashAudio = Pref.trashAudio.1
    @AppStorage(Pref.archive.0) private var autoArchive = Pref.archive.1

    private var transcriptOn: Bool { pipeline && transcribe && transcribePath != nil }
    private var claudeOn: Bool { transcriptOn && r.claudeReady }
    /// A Claude step shows off while Claude Code is not ready.
    private func claudeStep(_ b: Binding<Bool>) -> Binding<Bool> { r.claudeReady ? b : .constant(false) }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $pipeline) {
                    Text("Run the transcript pipeline")
                    Text("After Stop, turns the recording into text and runs the steps below. Off: you get only the audio.")
                }
                .disabled(transcribePath == nil)
            } footer: {
                Text("The switch is also on the New Recording page. Each recording keeps the steps it had when you clicked Stop.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Audio") {
                Toggle(isOn: $trim) {
                    Text("Trim silence at start and end")
                    Text("Cuts the quiet parts before and after the talk. Also works with the pipeline off.")
                }
            }
            Section {
                Toggle(isOn: $transcribe) {
                    Text("Write a transcript")
                    Text("The speech model makes the text on this Mac. No audio leaves the Mac. The steps below need it.")
                }
                .disabled(transcribePath == nil || !pipeline)
                if transcribePath == nil {
                    caption("The transcription helper is not installed. In a clone of this repo, run: uv tool install ./transcribe")
                }
                Group {
                    Toggle(isOn: claudeStep($fix)) {
                        Text("Fix names and terms with Claude")
                        Text("Fixes misheard names and terms, and adds new ones to the word list. Sends the transcript to Claude.")
                    }
                    Toggle(isOn: claudeStep($calendar)) {
                        Text("Name the recording from Google Calendar")
                        Text("Uses the title of the event at the time of the recording. Sends only the time to Claude.")
                    }
                    Toggle(isOn: claudeStep($notes)) {
                        Text("Write meeting notes with Claude")
                        Text("A summary, the decisions and the action items, so you do not have to read it all. Sends the transcript to Claude.")
                    }
                    Toggle(isOn: claudeStep($followUps)) {
                        Text("Find my follow-ups with Claude")
                        Text("Lists what you must do after the meeting, and notes and points for your next 1:1 with each person. You confirm each one on the Follow-ups page. Sends the transcript to Claude.")
                    }
                }
                .disabled(!claudeOn)
                if claudePath == nil {
                    caption("Claude Code is not installed, so the Claude steps are off.")
                } else if !r.claudeReady {
                    caption("Claude Code is not logged in, so the Claude steps are off. In Terminal, run: claude, then /login")
                } else if calendar {
                    caption("The calendar name needs the Google Calendar connector in claude.ai (Settings > Connectors). Claude may only read events.")
                }
                Toggle(isOn: $trashAudio) {
                    Text("Move the audio to the Trash after the transcript")
                    Text("Keeps only the text, to save disk space. Only when the transcript is there. You can get the audio back from the Trash.")
                }
                .disabled(!transcriptOn)
                Toggle(isOn: $autoArchive) {
                    Text("Move to the archive")
                    Text("When all steps are done with no problem, the meeting goes to the archive by itself, named after the calendar event or the notes.")
                }
                .disabled(!transcriptOn)
            } header: {
                Text("Steps, in this order")
            }
        }
        .formStyle(.grouped)
        .frame(height: 560) // scrolls, like the Claude Steps tab: all steps with their text do not fit on a small screen
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The speech model and the word list.
struct TranscriptSettings: View {
    @ObservedObject var r: Recorder
    @AppStorage("modelID") private var modelID = ""

    var body: some View {
        Form {
            Section("Speech model") {
                let model = r.models.first { $0.id == modelID } ?? r.models.first
                Picker(selection: $modelID) {
                    if r.models.isEmpty { Text("Loading…").tag(modelID) }
                    ForEach(r.models, id: \.id) { Text($0.name).tag($0.id) }
                } label: {
                    Text("Model")
                    Text("Turns the audio into text. It runs on this Mac.")
                }
                if let model {
                    HStack(alignment: .firstTextBaseline) {
                        Text(model.downloaded
                             ? "\(ByteCountFormatter.string(fromByteCount: model.bytes, countStyle: .file)) in \(tildePath(model.path))"
                             : "Downloads on first use (about 2.5 GB) to \(tildePath(model.path))")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(model.id)
                        Spacer()
                        if model.downloaded {
                            Button("Show in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.path)])
                            }
                            .buttonStyle(.link)
                            .help("Show the model files in Finder")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                LabeledContent {
                    Button("Edit…", action: openWordList)
                } label: {
                    Text("Word list")
                    Text("Names and terms the model must spell right, one per line. Add the ones it gets wrong.")
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Each Claude step: its name (sr-transcribe --prompt and --skill; "<name>Prompt", "<name>UseSkill" and
/// "<name>Skill" in UserDefaults), its title, and what it does, gets and answers.
let promptSettings: [(name: String, title: String, footer: String)] = [
    ("fix", "Fix names and terms", "Fixes misheard names and terms. Gets the transcript and the word list. Answers with exact replacements, new words and speaker names."),
    ("calendar", "Name from Google Calendar", "Finds the event at the time of the recording in your Google Calendar. In the prompt, {from} and {to} become the recording times. Keep the JSON answer, or this step fails."),
    ("summary", "Meeting notes", "Writes the meeting notes. Gets the transcript, the time, the speakers and the word list. Answers with the notes in Markdown."),
    ("followups", "Follow-ups", "Finds what you must do after the meeting, and notes and 1:1 points per person. Gets the transcript, the word list and the people in Wisp's People folder. Answers with the list for the Follow-ups page."),
    ("edit", "Change the transcript", "Changes the text as you ask, in Move to Archive and in Ask Claude > Change. Gets your request, the transcript and the notes. Answers with exact replacements."),
    ("ask", "Ask Claude about a meeting", "Answers your question in Ask Claude. Gets the question, the transcript and the notes. Answers in Markdown."),
]

/// The user's prompt `name` from Settings, or nil for the built-in one.
func customPrompt(_ name: String) -> String? {
    let text = (UserDefaults.standard.string(forKey: name + "Prompt") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
}

/// Each Claude step uses a prompt or one of the user's Claude skills.
struct PromptsSettings: View {
    @ObservedObject var r: Recorder
    @AppStorage(Pref.skillTools) private var skillTools = ""

    var body: some View {
        Form {
            Section {
                TextField(text: $skillTools, prompt: Text("Bash(git log:*)"), axis: .vertical) {
                    Text("Tools the skills may use")
                    Text("One per line. With none, a skill can only read the meeting files. A skill uses these tools without asking you.")
                }
                .lineLimit(1...5)
            } footer: {
                Text("Each step uses a prompt or one of your Claude Code skills. A skill gets the same files and must give the same kind of answer.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(promptSettings, id: \.name) { s in
                PromptEditor(name: s.name, title: s.title, footer: s.footer, builtIn: r.defaultPrompts[s.name] ?? "")
            }
        }
        .formStyle(.grouped)
        .frame(height: 560)
    }
}

/// One Claude step: Prompt or Skill. The prompt shows the built-in text until the user changes it, and
/// saves "" while it equals the built-in text, so a better built-in prompt in a later version still reaches the user.
struct PromptEditor: View {
    let title: String
    let footer: String
    let builtIn: String
    @AppStorage private var custom: String
    @AppStorage private var useSkill: Bool
    @AppStorage private var skill: String

    init(name: String, title: String, footer: String, builtIn: String) {
        _custom = AppStorage(wrappedValue: "", name + "Prompt")
        _useSkill = AppStorage(wrappedValue: false, name + "UseSkill")
        _skill = AppStorage(wrappedValue: "", name + "Skill")
        self.title = title
        self.footer = footer
        self.builtIn = builtIn
    }

    private var text: Binding<String> {
        Binding(get: { custom.isEmpty ? builtIn : custom },
                set: { custom = $0.trimmingCharacters(in: .whitespacesAndNewlines) == builtIn ? "" : $0 })
    }

    var body: some View {
        Section {
            Picker("Use", selection: $useSkill) {
                Text("Prompt").tag(false)
                Text("Skill").tag(true)
            }
            .pickerStyle(.segmented)
            if useSkill {
                TextField(text: $skill, prompt: Text("my-skill")) {
                    Text("Skill name")
                    Text(skill.isEmpty ? "Empty: the step uses the prompt." : "A plugin skill has the plugin name in front, like plugin:skill.")
                }
            } else {
                TextEditor(text: text)
                    .font(.caption.monospaced())
                    .frame(height: 180)
                    .disabled(builtIn.isEmpty && custom.isEmpty)
                HStack {
                    Text(custom.isEmpty ? "Built-in prompt" : "Your own prompt")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset to Default") { custom = "" }
                        .help("Use the built-in prompt again")
                        .disabled(custom.isEmpty)
                }
            }
        } header: {
            Text(title)
        } footer: {
            Text(footer)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Where archived meetings go, and how big their text shows.
struct ArchiveSettings: View {
    @ObservedObject var r: Recorder
    /// "" = the default (defaultArchiveDir). Read by archiveDir().
    @AppStorage("archiveDir") private var archiveDirPath = ""
    @AppStorage(archiveFontSizeKey) private var archiveFontSize = 15.0

    private func chooseArchiveDir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = archiveDir()
        panel.prompt = "Use as Archive"
        if panel.runModal() == .OK, let url = panel.url {
            archiveDirPath = url.path
            r.archive.reload()
        }
    }

    /// Asks first: the meetings, transcripts too, land in the vault, and Wisp's vault may be a git repo.
    private func moveIntoWisp(_ vault: URL) {
        let from = archiveDir(), to = wispArchiveDir(vault)
        let ask = NSAlert()
        ask.messageText = "Move the archive into Wisp?"
        ask.informativeText = "All meetings move from \(tildePath(from.path)) to \(tildePath(to.path)), and new ones go there. Wisp then shows them as notes.\n\nTranscripts and notes are then part of the vault. If the vault is a git repository, they get committed and pushed with it unless you list Meetings/ in its .gitignore."
        ask.addButton(withTitle: "Move")
        ask.addButton(withTitle: "Cancel")
        guard ask.runModal() == .alertFirstButtonReturn else { return }
        do {
            let n = try moveArchive(from: from, to: to)
            archiveDirPath = to.path
            // The meeting folders have new paths.
            if case .meeting = r.selection { r.selection = .recorder }
            r.addLog("Moved \(n) meetings to \(to.path)\n")
        } catch {
            let fail = NSAlert()
            fail.messageText = "Could not move all meetings"
            fail.informativeText = "\(error.localizedDescription)\n\nMeetings that moved are in \(tildePath(to.path)); the others are still in \(tildePath(from.path))."
            fail.runModal()
        }
        r.archive.reload()
    }

    var body: some View {
        Form {
            Section("Archive") {
                LabeledContent {
                    HStack {
                        Text(tildePath(archiveDir().path)).lineLimit(1).truncationMode(.middle)
                        Button("Choose…", action: chooseArchiveDir)
                            .help("Pick another archive folder")
                        if !archiveDirPath.isEmpty {
                            Button("Default") { archiveDirPath = ""; r.archive.reload() }
                                .help("Use ~/Documents/Meeting Archive again")
                        }
                    }
                } label: {
                    Text("Folder")
                    Text("One folder per meeting, with transcript, notes and follow-ups. A new folder does not move old meetings.")
                }
                if let vault = wispVault() {
                    if archiveDir().standardizedFileURL == wispArchiveDir(vault).standardizedFileURL {
                        Text("The archive is in your Wisp vault, so Wisp shows the meetings as notes.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button("Move the Archive into Wisp…") { moveIntoWisp(vault) }
                            .help("Move all meetings to \(tildePath(wispArchiveDir(vault).path)) and archive there from now on, so Wisp shows them")
                    }
                }
                LabeledContent {
                    HStack {
                        Slider(value: $archiveFontSize, in: archiveFontSizes, step: 1)
                        Text("\(Int(archiveFontSize)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                } label: {
                    Text("Text size")
                    Text("For notes and transcripts. ⌘+ and ⌘− also work.")
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ClaudeSettings: View {
    @ObservedObject var r: Recorder

    var body: some View {
        Form {
            Section {
                if let claudePath {
                    LabeledContent("Path", value: tildePath(claudePath))
                    LabeledContent("Version", value: r.claudeVersion.isEmpty ? "…" : r.claudeVersion)
                    if let s = r.claudeStatus {
                        LabeledContent("Logged in", value: s.loggedIn ? "Yes" : "No. In Terminal, run: claude, then /login")
                        if let email = s.email { LabeledContent("Account", value: email) }
                        if let plan = s.subscriptionType { LabeledContent("Plan", value: plan) }
                    } else {
                        LabeledContent("Logged in", value: r.claudeVersion.isEmpty ? "…" : "Unknown")
                    }
                    Button("Check Again", action: r.refreshClaude)
                        .help("Check the Claude Code version and login again")
                } else {
                    Text("Not installed. Without it, the Claude steps are off. Get it at claude.com/claude-code")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Claude Code")
            } footer: {
                Text("The Claude steps use this login and its plan. When you are logged out, they are off.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}
