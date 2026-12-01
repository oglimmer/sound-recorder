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
// Optional: transcribes the file after Stop. Install: uv tool install <repo>/transcribe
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
    @Published var log = ""
    @Published var lastFile: URL?
    @Published var transcribing = false
    @Published var lastTranscript: URL?
    /// Claude writes meeting notes from lastTranscript to <name>.summary.md (the Summary button).
    @Published var summarizing = false
    @Published var lastSummary: URL?
    /// The built-in summary instructions, from sr-transcribe. "" = not loaded yet.
    @Published var defaultSummaryPrompt = ""
    /// What went wrong last, shown in red in the record bar. nil = no problem.
    @Published var problem: String?
    /// Set to true to open the log window (ContentView opens it and resets this).
    @Published var showLog = false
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

    func refresh() {
        let list = runCatap(["list-devices"])
        devices = parseDevices(list)
        mics = parseDevices(list, kind: "input")
        apps = parseApps(runCatap(["list-apps", "--all"]))
        refreshModels()
        refreshClaude()
        refreshSummaryPrompt()
    }

    func refreshSummaryPrompt() {
        guard transcribePath != nil, defaultSummaryPrompt.isEmpty else { return }
        Task.detached {
            let text = runTool(transcribePath, ["--default-summary-prompt"]).trimmingCharacters(in: .whitespacesAndNewlines)
            await MainActor.run { self.defaultSummaryPrompt = text }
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
    func start(source: [String], label: String, trim: Bool, transcribe: Bool, fix: Bool, trashAudio: Bool, micUID: String) {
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
        log = ""
        lastFile = nil
        lastTranscript = nil
        lastSummary = nil
        problem = nil
        recordingLabel = micUID.isEmpty ? label : "\(label) and your microphone"

        let mic: MicRecorder?
        do {
            if micUID.isEmpty {
                mic = nil
            } else {
                try FileManager.default.createDirectory(at: tracks, withIntermediateDirectories: true)
                mic = try MicRecorder(deviceUID: micUID, url: micFile)
            }
        } catch {
            log = "Microphone: \(error.localizedDescription)"
            problem = log
            return
        }
        let othersStart = HostTime()

        let p = Process()
        p.executableURL = URL(fileURLWithPath: catapPath)
        p.arguments = ["record"] + source + ["-o", othersFile.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            // catap prints this once capture runs. Start the mic now, so both tracks start together.
            if let mic, s.contains("Recording..."), othersStart.set(mach_absolute_time()) {
                // Warn during the recording, not only after Stop, if the mic sends nothing.
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                    if mic.firstHostTime == 0 {
                        Task { @MainActor in
                            if self.running != nil {
                                self.problem = "The microphone sends no audio. Check the microphone, or stop and try again."
                            }
                        }
                    }
                }
                do { try mic.start() } catch {
                    Task { @MainActor in
                        self.log += "Microphone: \(error.localizedDescription)\n"
                        self.problem = "Microphone: \(error.localizedDescription)"
                    }
                }
            }
            Task { @MainActor in self.log += s }
        }
        p.terminationHandler = { _ in
            // Runs off the main thread, so mixing and trimming do not block the window.
            var note = ""
            var problem: String?
            var meOffset: Double?
            if let mic {
                mic.stop()
                if FileManager.default.fileExists(atPath: othersFile.path) {
                    if mic.firstHostTime != 0, othersStart.value != 0 {
                        let offset = AVAudioTime.seconds(forHostTime: mic.firstHostTime)
                            - AVAudioTime.seconds(forHostTime: othersStart.value)
                        do {
                            try mixTracks(others: othersFile, mic: micFile, micOffset: offset, to: file)
                            meOffset = offset
                            note += "Mixed in the microphone\n"
                        } catch {
                            note += "Mix failed, saved without the microphone: \(error.localizedDescription)\n"
                            problem = "Could not mix in the microphone. Saved without it."
                        }
                    } else {
                        note += "The microphone recorded nothing, saved without it\n"
                        problem = "The microphone recorded nothing. Saved without it."
                    }
                    if meOffset == nil { try? FileManager.default.copyItem(at: othersFile, to: file) }
                }
            }
            var trimStart = 0.0
            if trim, FileManager.default.fileExists(atPath: file.path) {
                do {
                    if let t = try trimSilence(file) {
                        trimStart = t.start
                        note += String(format: "Trimmed silence: %.1f s -> %.1f s\n", t.before, t.after)
                    }
                } catch {
                    note += "Trim failed, kept the untrimmed file: \(error.localizedDescription)\n"
                    problem = "Could not trim silence. Kept the full recording."
                }
            }
            if let meOffset {
                // Tells sr-transcribe how to label speakers: "Me" from mic.wav, "Others" from others.wav.
                let meta: [String: Any] = ["me": "mic.wav", "others": "others.wav",
                                           "me_offset": meOffset, "trim_start": trimStart]
                if let data = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: tracks.appendingPathComponent("tracks.json"))
                }
            }
            let saved = FileManager.default.fileExists(atPath: file.path)
            let willTranscribe = transcribe && saved && transcribePath != nil
            if !saved { problem = "Nothing was saved. Open the log for details." }
            Task { @MainActor in
                self.log = cleanCatapLog(self.log, withMic: mic != nil) + note
                if let problem { self.problem = problem }
                if !saved { self.showLog = true }
                pipe.fileHandleForReading.readabilityHandler = nil
                self.running = nil
                self.transcribing = willTranscribe
                if saved { self.lastFile = file }
            }
            if willTranscribe { self.runTranscriber(file, fix: fix, trashAudio: trashAudio) }
        }
        do {
            try p.run()
            running = p
            started = Date()
        } catch {
            log = "Could not start catap: \(error.localizedDescription)"
            problem = log
        }
    }

    // catap saves the file on Ctrl+C, so send SIGINT.
    func stop() { running?.interrupt() }

    /// Opens the meeting notes for the last transcript. Claude writes them first if they are not there yet.
    func summary() {
        guard let txt = lastTranscript, let transcribePath, let claudePath, !summarizing else { return }
        let dest = txt.deletingPathExtension().appendingPathExtension("summary.md")
        if FileManager.default.fileExists(atPath: dest.path) {
            lastSummary = dest
            NSWorkspace.shared.open(dest)
            return
        }
        summarizing = true
        problem = nil
        Task.detached {
            // The user's own instructions from Settings, if any. Empty = the built-in ones.
            let custom = (UserDefaults.standard.string(forKey: "summaryPrompt") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let failed = self.runHelper(transcribePath, [txt.path, "--summary", "--claude", claudePath, "--words", wordsFile.path]
                                        + (custom.isEmpty ? [] : ["--summary-prompt", custom]))
            let ok = failed == nil && FileManager.default.fileExists(atPath: dest.path)
            await MainActor.run {
                if let failed { self.log += failed }
                self.summarizing = false
                if ok {
                    self.lastSummary = dest
                    NSWorkspace.shared.open(dest)
                } else {
                    self.problem = self.log.split(separator: "\n").last(where: { $0.hasPrefix("Problem: ") })
                        .map { String($0.dropFirst("Problem: ".count)) } ?? "The summary failed. Open the log for details."
                }
            }
        }
    }

    /// Runs a tool, adds its output to the log as it comes, and waits. Returns a log note if it failed.
    nonisolated func runHelper(_ path: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            Task { @MainActor in self.log += s }
        }
        defer { pipe.fileHandleForReading.readabilityHandler = nil }
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0 ? nil : "\(URL(fileURLWithPath: path).lastPathComponent) failed (exit \(p.terminationStatus))\n"
        } catch {
            return "Could not start \(URL(fileURLWithPath: path).lastPathComponent): \(error.localizedDescription)\n"
        }
    }

    /// Runs sr-transcribe on the file and waits. Call it off the main thread: it takes about
    /// 1/25 of the recording length, plus the model download the first time.
    /// fix: Claude fixes names and terms after. trashAudio: moves the audio to the Trash if the transcript is there.
    nonisolated func runTranscriber(_ file: URL, fix: Bool, trashAudio: Bool) {
        guard let transcribePath else { return }
        let failed = runHelper(transcribePath,
                               [file.path, "--words", wordsFile.path] + (fix && claudePath != nil ? ["--claude", claudePath!] : []))
        var note = failed ?? ""
        let exitOK = failed == nil
        let txt = file.deletingPathExtension().appendingPathExtension("txt")
        let ok = exitOK && FileManager.default.fileExists(atPath: txt.path)
        var trashed = false
        if ok, trashAudio {
            // The Trash, not a delete: a wrong transcript can still be redone from the audio.
            let tracks = file.deletingPathExtension().appendingPathExtension("tracks")
            do {
                try FileManager.default.trashItem(at: file, resultingItemURL: nil)
                if FileManager.default.fileExists(atPath: tracks.path) {
                    try FileManager.default.trashItem(at: tracks, resultingItemURL: nil)
                }
                trashed = true
                note += "Moved the audio to the Trash\n"
            } catch {
                note += "Could not move the audio to the Trash: \(error.localizedDescription)\n"
            }
        }
        Task { @MainActor in
            self.log += note
            // sr-transcribe reports problems that did not stop it as "Problem: ..." lines.
            if let line = self.log.split(separator: "\n").last(where: { $0.hasPrefix("Problem: ") }) {
                self.problem = String(line.dropFirst("Problem: ".count))
            }
            if !ok { self.problem = "The transcript failed. Open the log for details." }
            self.transcribing = false
            if ok { self.lastTranscript = txt }
            if trashed { self.lastFile = txt }
            self.refreshModels() // the first run downloads the model
        }
    }
}

struct ContentView: View {
    @ObservedObject var r: Recorder
    @Environment(\.openWindow) private var openWindow
    @AppStorage("trimSilence") private var trim = true
    @AppStorage("transcribe") private var transcribe = true
    @AppStorage("fixWithClaude") private var fixWithClaude = true
    @AppStorage("trashAudio") private var trashAudio = false
    // Only one model for now; the picker shows which one and where it is. sr-transcribe does not read this yet.
    @AppStorage("modelID") private var modelID = ""

    private var busy: Bool { r.running != nil || r.transcribing || r.summarizing }

    var body: some View {
        VStack(spacing: 0) {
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
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            Divider()
            RecordBar(r: r, toggle: toggle, canRecord: canRecord)
        }
        .frame(width: 480)
        .onAppear(perform: refresh)
        .onChange(of: r.showLog) { _, show in
            if show { openWindow(id: "log"); r.showLog = false }
        }
        .onChange(of: r.models) { _, models in
            if !models.contains(where: { $0.id == modelID }) { modelID = models.first?.id ?? "" }
        }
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

    private var afterSection: some View {
        Section("After recording") {
            Toggle("Trim silence at start and end", isOn: $trim)
            Toggle("Write a transcript", isOn: $transcribe)
                .disabled(transcribePath == nil)
            if transcribePath == nil {
                Text("The transcription helper is not installed. In a clone of this repo, run: uv tool install ./transcribe")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } else if transcribe {
                Toggle("Fix names and terms with Claude", isOn: r.claudeReady ? $fixWithClaude : .constant(false))
                    .disabled(!r.claudeReady)
                    .help("Claude finds misheard names and terms, fixes only those places, and adds new words to the word list. The transcript text goes to Claude.")
                if claudePath == nil {
                    Text("Claude Code is not installed, so this is off.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if !r.claudeReady {
                    Text("Claude Code is not logged in, so this is off. In Terminal, run: claude, then /login")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Toggle("Move the audio to the Trash after the transcript", isOn: $trashAudio)
                    .help("Keeps only the transcript. Only if the transcript was written.")
            }
        }
        .disabled(busy)
    }

    private var canRecord: Bool {
        catapPath != nil && !r.transcribing && !r.summarizing && (r.mode == 0 ? !r.deviceUID.isEmpty : !r.app.isEmpty)
    }

    private func refresh() {
        r.refresh()
        let saved = UserDefaults.standard
        let device = saved.string(forKey: "deviceUID") ?? ""
        r.deviceUID = r.devices.contains { $0.uid == device } ? device : r.devices.first?.uid ?? ""
        let app = saved.string(forKey: "app") ?? ""
        r.app = r.apps.contains(app) ? app : r.apps.first ?? ""
        let mic = saved.string(forKey: "micUID") ?? ""
        r.micUID = r.mics.contains { $0.uid == mic } ? mic : ""
    }

    /// A picker binding that also saves the user's pick for the next app start.
    private func remembered(_ key: ReferenceWritableKeyPath<Recorder, String>, _ name: String) -> Binding<String> {
        Binding(get: { r[keyPath: key] }, set: {
            r[keyPath: key] = $0
            UserDefaults.standard.set($0, forKey: name)
        })
    }

    private func toggle() {
        if r.running != nil { return r.stop() }
        let source: [String], label: String
        if r.mode == 0, let d = r.devices.first(where: { $0.uid == r.deviceUID }) {
            (source, label) = (["--device", d.uid], d.name)
        } else if r.mode == 1 {
            (source, label) = ([r.app], r.app)
        } else { return }
        let mic = r.micUID
        Task {
            if !mic.isEmpty, !(await micPermission()) {
                r.problem = MicError.noPermission.errorDescription
                return
            }
            r.start(source: source, label: label, trim: trim, transcribe: transcribe,
                    fix: fixWithClaude && r.claudeReady, trashAudio: trashAudio, micUID: mic)
        }
    }
}

/// The bottom bar: the record button, the time, what is happening, and the results.
struct RecordBar: View {
    @ObservedObject var r: Recorder
    let toggle: () -> Void
    let canRecord: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var recording: Bool { r.running != nil }

    var body: some View {
        HStack(spacing: 14) {
            Button(action: toggle) {
                ZStack {
                    Circle().strokeBorder(.secondary.opacity(0.5), lineWidth: 2)
                    if recording {
                        RoundedRectangle(cornerRadius: 4).fill(.red).frame(width: 16, height: 16)
                    } else {
                        Circle().fill(canRecord ? Color.red : Color.secondary.opacity(0.4)).padding(6)
                    }
                }
                .frame(width: 42, height: 42)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            .disabled(!recording && !canRecord)
            .accessibilityLabel(recording ? "Stop" : "Record")
            .help(recording ? "Stop and save (Return)" : "Record (Return)")

            VStack(alignment: .leading, spacing: 2) {
                if recording {
                    TimelineView(.periodic(from: r.started, by: 1)) { ctx in
                        let secs = ctx.date.timeIntervalSince(r.started)
                        HStack(spacing: 8) {
                            Circle().fill(.red).frame(width: 8, height: 8)
                                .opacity(reduceMotion || Int(secs) % 2 == 0 ? 1 : 0.25)
                            Text(Duration.seconds(secs).formatted(.time(pattern: .minuteSecond)))
                                .font(.system(size: 26, weight: .light).monospacedDigit())
                        }
                    }
                }
                status
            }

            Spacer(minLength: 0)

            if !recording {
                if let t = r.lastTranscript {
                    Button("Open Transcript") { NSWorkspace.shared.open(t) }
                    if transcribePath != nil, r.claudeReady {
                        Button("Summary", action: r.summary)
                            .disabled(r.summarizing)
                            .help(r.lastSummary == nil
                                  ? "Claude writes meeting notes: summary, decisions, action items. The transcript text goes to Claude."
                                  : "Open the meeting notes")
                    }
                }
                if let f = r.lastFile {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f]) }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
    }

    @ViewBuilder private var status: some View {
        Group {
            if let problem = r.problem {
                Text(problem).foregroundStyle(.red)
            } else if recording {
                Text("Recording \(r.recordingLabel)").foregroundStyle(.secondary)
            } else if r.transcribing || r.summarizing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(r.transcribing ? "Writing the transcript…" : "Writing the summary…").foregroundStyle(.secondary)
                }
            } else if let f = r.lastFile {
                Text("Saved \(f.lastPathComponent)").foregroundStyle(.secondary)
            } else {
                Text("Saves to ~/Music/Sound Recorder").foregroundStyle(.secondary)
            }
        }
        .lineLimit(2)
        .truncationMode(.middle)
        .fixedSize(horizontal: false, vertical: true)
    }
}

@main
struct SoundRecorderApp: App {
    @StateObject private var r = Recorder()

    var body: some Scene {
        WindowGroup("Sound Recorder") { ContentView(r: r) }
            .windowResizability(.contentSize)
            .commands {
                HelpCommands()
                AppCommands()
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

/// Log window and word list, in the menu bar instead of the main window.
struct AppCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Edit Word List…", action: openWordList)
        }
        CommandGroup(before: .windowList) {
            Button("Log") { openWindow(id: "log") }
                .keyboardShortcut("l", modifiers: .command)
        }
    }
}

/// Opened with Sound Recorder > Settings (⌘,).
struct SettingsView: View {
    @ObservedObject var r: Recorder
    @AppStorage("modelID") private var modelID = ""
    /// The user's summary instructions. "" = use the built-in ones (r.defaultSummaryPrompt).
    @AppStorage("summaryPrompt") private var summaryPrompt = ""

    /// Shows the built-in text until the user changes it. Saves "" while it equals the built-in text,
    /// so a better built-in prompt in a later version still reaches the user.
    private var promptText: Binding<String> {
        Binding(get: { summaryPrompt.isEmpty ? r.defaultSummaryPrompt : summaryPrompt },
                set: { summaryPrompt = $0.trimmingCharacters(in: .whitespacesAndNewlines) == r.defaultSummaryPrompt ? "" : $0 })
    }

    var body: some View {
        Form {
            Section("Transcript") {
                let model = r.models.first { $0.id == modelID } ?? r.models.first
                Picker("Model", selection: $modelID) {
                    if r.models.isEmpty { Text("Loading…").tag(modelID) }
                    ForEach(r.models, id: \.id) { Text($0.name).tag($0.id) }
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
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Button("Edit Word List…", action: openWordList)
            }
            if transcribePath != nil {
                Section {
                    TextEditor(text: promptText)
                        .font(.caption.monospaced())
                        .frame(height: 220)
                        .disabled(r.defaultSummaryPrompt.isEmpty && summaryPrompt.isEmpty)
                    HStack {
                        Text(summaryPrompt.isEmpty ? "Built-in instructions" : "Your own instructions")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Reset to Default") { summaryPrompt = "" }
                            .disabled(summaryPrompt.isEmpty)
                    }
                } header: {
                    Text("Summary instructions")
                } footer: {
                    Text("Claude gets these instructions with the transcript, the start time, the length, the speaker labels and the word list.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Claude Code") {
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
                } else {
                    Text("Not installed. Without it, names and terms are not fixed. Get it at claude.com/claude-code")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize()
    }
}
