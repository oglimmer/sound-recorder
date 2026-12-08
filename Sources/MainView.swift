import AppKit
import SwiftUI

/// What the sidebar of the main window can select.
enum SidebarItem: Hashable {
    /// The "New Recording" page: source and after-recording settings.
    case recorder
    /// The follow-ups from all recordings and meetings, to confirm.
    case followUps
    /// A recording in the queue or done (Job.id).
    case job(UUID)
    /// A meeting in the archive (ArchiveEntry.id, its folder path).
    case meeting(String)
}

/// The text of the selected recording, read once. `key` says which files and state it was read for.
struct JobText: Equatable {
    struct Key: Equatable {
        var id: UUID
        var notesFile: URL?
        var transcriptFile: URL?
        var state: Job.State
    }
    var key: Key
    var notes: String?
    var transcript: String?
}

/// The one app window: a sidebar with the recordings and the archive, and the selected item on the right.
/// The window keeps its size whatever is selected.
struct MainView: View {
    @ObservedObject var r: Recorder
    @ObservedObject var a: ArchiveStore
    @Environment(\.openWindow) private var openWindow
    // Only one model for now; the picker shows which one and where it is. sr-transcribe does not read this yet.
    @AppStorage("modelID") private var modelID = ""

    init(r: Recorder) {
        self.r = r
        self.a = r.archive
    }

    var body: some View {
        NavigationSplitView {
            Sidebar(r: r, a: a)
                .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 420)
        } detail: {
            detail
                .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItemGroup {
                FontSizeButtons()
                    .disabled(!r.selection.showsText)
                // ⌘F is in the Edit menu (AppCommands).
                Button { documentFind(.showFindInterface) } label: {
                    Label("Find in Text", systemImage: "text.magnifyingglass")
                }
                .disabled(!r.selection.showsText)
                .help("Find in the notes or the transcript (⌘F). ⌘G finds the next one.")
                Button(action: a.copyPrompt) {
                    Label(a.copied ? "Copied" : "Copy Prompt for Claude Code", systemImage: a.copied ? "checkmark" : "doc.on.clipboard")
                }
                .help("Copies a text that tells Claude Code where the archive is and how to search it. Paste it in Claude Code, then ask your question. Claude Code may ask for access to the folder.")
                Button {
                    let dir = archiveDir()
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(dir)
                } label: { Label("Open Archive Folder", systemImage: "folder") }
                    .help("Open the archive folder in Finder")
            }
        }
        .frame(minWidth: 820, minHeight: 520)
        .sheet(item: $r.archiveSheet) { job in ArchiveSheet(r: r, job: job) }
        .sheet(item: $a.renaming) { e in RenameSheet(r: r, a: a, e: e) }
        .sheet(item: $a.asking) { e in AskClaudeSheet(r: r, a: a, e: e) }
        .onAppear {
            a.reload()
            r.reloadSources()
        }
        .onChange(of: r.showLog) { _, show in
            if show { openWindow(id: "log"); r.showLog = false }
        }
        .onChange(of: r.models) { _, models in
            if !models.contains(where: { $0.id == modelID }) { modelID = models.first?.id ?? "" }
        }
    }

    @ViewBuilder private var detail: some View {
        switch r.selection {
        case .recorder:
            ContentView(r: r)
        case .followUps:
            FollowUpsView(r: r, a: a)
        case .job(let id):
            if let job = r.jobs.first(where: { $0.id == id }) {
                JobDetail(r: r, a: a, job: job)
            }
        case .meeting(let id):
            if let e = a.entries.first(where: { $0.id == id }) {
                MeetingDetail(r: r, a: a, e: e)
            } else {
                ProgressView()
            }
        case nil:
            Text("Select a recording or a meeting.")
                .foregroundStyle(.secondary)
        }
    }
}

/// New Recording, the recordings after Stop (newest first), and the archived meetings.
/// The record button sits at the bottom, so recording can start and stop from any page.
struct Sidebar: View {
    @ObservedObject var r: Recorder
    @ObservedObject var a: ArchiveStore

    private var searching: Bool { !a.query.trimmingCharacters(in: .whitespaces).isEmpty }
    private var waiting: Int { r.jobs.filter { $0.state == .waiting }.count }

    var body: some View {
        List(selection: $r.selection) {
            if !searching {
                Label("New Recording", systemImage: "waveform.badge.mic")
                    .tag(SidebarItem.recorder)
                Label("Follow-ups", systemImage: "checklist")
                    .badge(followUpsToConfirm(r, a))
                    .tag(SidebarItem.followUps)
                    .help("What you have to do after your meetings. Confirm what Claude found.")

                if !r.jobs.isEmpty {
                    Section {
                        ForEach(r.jobs.reversed()) { job in
                            JobRow(r: r, job: job)
                                .tag(SidebarItem.job(job.id))
                                .contextMenu { jobMenu(job) }
                        }
                    } header: {
                        HStack {
                            Text(waiting > 0 ? "Recordings, \(waiting) waiting" : "Recordings")
                            Spacer()
                            Button("Clear Finished", action: r.clearFinished)
                                .buttonStyle(.borderless)
                                .font(.caption)
                                .disabled(!r.jobs.contains(where: \.finished))
                                .help("Takes finished recordings off this list. The files stay.")
                        }
                    }
                }
            }

            Section(searching ? "Archive results" : "Archive") {
                ForEach(a.results) { e in
                    ArchiveRow(e: e, query: a.query)
                        .tag(SidebarItem.meeting(e.id))
                        .contextMenu { meetingMenu(e) }
                }
                if a.results.isEmpty {
                    Text(a.entries.isEmpty
                         ? "No meetings yet. Select a finished recording, then click Move to Archive."
                         : "No meeting matches.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $a.query, placement: .sidebar, prompt: "Search meetings")
        .safeAreaInset(edge: .bottom, spacing: 0) { RecordBar(r: r) }
    }

    @ViewBuilder private func jobMenu(_ job: Job) -> some View {
        if job.state == .failed { Button("Try Again") { r.retry(job.id) } }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([job.shownFile]) }
        if job.finished {
            Divider()
            Button("Move to Trash") { r.trashJob(job.id) }
                .disabled(r.isBusy(job.id))
        }
    }

    @ViewBuilder private func meetingMenu(_ e: ArchiveEntry) -> some View {
        if transcribePath != nil, r.claudeReady { Button("Ask Claude…") { a.askClaude(e) } }
        Button("Rename…") { a.askRename(e) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([e.folder]) }
        Divider()
        Button("Move to Trash") { trash(e) }
    }

    private func trash(_ e: ArchiveEntry) {
        if r.selection == .meeting(e.id) { r.selection = nil }
        a.trash(e)
    }
}

extension Optional where Wrapped == SidebarItem {
    /// A page with notes or a transcript, for Find and the text size buttons.
    var showsText: Bool {
        switch self {
        case .job, .meeting: true
        default: false
        }
    }
}

extension Job {
    /// The file Finder shows for this recording: the audio, or the transcript if the audio is gone.
    var shownFile: URL { audioTrashed ? (transcript ?? file) : file }
}

/// The bottom of the sidebar: the record button, the time, and what is happening.
struct RecordBar: View {
    @ObservedObject var r: Recorder
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var recording: Bool { r.running != nil }
    private var canRecord: Bool {
        catapPath != nil && (r.mode == 0 ? !r.deviceUID.isEmpty : !r.app.isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Button(action: toggle) {
                    ZStack {
                        Circle().strokeBorder(.secondary.opacity(0.5), lineWidth: 2)
                        if recording {
                            RoundedRectangle(cornerRadius: 3).fill(.red).frame(width: 14, height: 14)
                        } else {
                            Circle().fill(canRecord ? Color.red : Color.secondary.opacity(0.4)).padding(5)
                        }
                    }
                    .frame(width: 38, height: 38)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!recording && !canRecord)
                .accessibilityLabel(recording ? "Stop" : "Record")
                .help(recording ? "Stop and save (⌘R)" : "Record (⌘R)")

                VStack(alignment: .leading, spacing: 1) {
                    if recording {
                        TimelineView(.periodic(from: r.started, by: 1)) { ctx in
                            let secs = ctx.date.timeIntervalSince(r.started)
                            HStack(spacing: 6) {
                                Circle().fill(.red).frame(width: 7, height: 7)
                                    .opacity(reduceMotion || Int(secs) % 2 == 0 ? 1 : 0.25)
                                Text(Duration.seconds(secs).formatted(.time(pattern: .minuteSecond)))
                                    .font(.system(size: 20, weight: .light).monospacedDigit())
                            }
                        }
                    }
                    status.font(.caption)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(.bar)
    }

    @ViewBuilder private var status: some View {
        Group {
            if let problem = r.problem {
                Text(problem).foregroundStyle(.red)
            } else if recording {
                Text("Recording \(r.recordingLabel)").foregroundStyle(.secondary)
            } else if canRecord {
                Text(r.mode == 0 ? "Ready: \(r.devices.first { $0.uid == r.deviceUID }?.name ?? "")" : "Ready: \(r.app)")
                    .foregroundStyle(.secondary)
            } else {
                Text("Pick a source in New Recording").foregroundStyle(.secondary)
            }
        }
        .lineLimit(3)
        .truncationMode(.middle)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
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
            r.start(source: source, label: label, micUID: mic)
        }
    }
}

/// One recording in the sidebar: what it is, and what happens to it now.
struct JobRow: View {
    @ObservedObject var r: Recorder
    let job: Job

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(job.displayName).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 4) {
                    Text(job.created.formatted(date: .omitted, time: .shortened))
                    jobStatus(r, job).lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .help(job.problem ?? "")
    }

    @ViewBuilder private var icon: some View {
        if r.isBusy(job.id) {
            ProgressView().controlSize(.small)
        } else {
            switch job.state {
            case .waiting: Image(systemName: "clock").foregroundStyle(.secondary)
            case .working: ProgressView().controlSize(.small)
            case .done: Image(systemName: job.problem == nil ? "checkmark.circle" : "exclamationmark.circle")
                .foregroundStyle(job.problem == nil ? Color.green : Color.orange)
            case .failed: Image(systemName: "xmark.circle").foregroundStyle(.red)
            }
        }
    }
}

/// What happens to a recording now, in a few words. Problems come in full in JobDetail.
@MainActor
func jobStatus(_ r: Recorder, _ job: Job) -> Text {
    if r.archiving.contains(job.id) { return Text("Moving to the archive…") }
    if r.summarizing.contains(job.id) { return Text("Writing notes…") }
    if let step = r.steps[job.id] { return Text(step) }
    switch job.state {
    case .waiting: return Text("Waiting")
    case .working: return Text(job.prepared ? "Writing the transcript…" : "Mixing and trimming…")
    case .failed: return Text("Failed").foregroundColor(.red)
    case .done:
        if job.problem != nil { return Text("Done, with a problem").foregroundColor(.orange) }
        if job.transcript == nil { return Text("Saved") }
        if let n = job.followUps?.count, n > 0 { return Text("\(n) follow-up\(n == 1 ? "" : "s") to confirm") }
        return Text(job.summary == nil ? "Transcript" : "Transcript and notes")
    }
}

/// A recording on the right: its transcript and notes when there are some, else what happens to it.
struct JobDetail: View {
    @ObservedObject var r: Recorder
    @ObservedObject var a: ArchiveStore
    let job: Job

    private var summarizing: Bool { r.summarizing.contains(job.id) }
    private var busy: Bool { r.isBusy(job.id) }
    private var text: JobText? { r.jobText?.key.id == job.id ? r.jobText : nil }

    var body: some View {
        DocumentPage(title: job.displayName, facts: facts, problem: job.problem,
                     notes: text?.notes, transcript: text?.transcript,
                     showTranscript: $a.showTranscript,
                     empty: { empty }, actions: { actions })
    }

    private var facts: String {
        var parts = [job.created.formatted(date: .complete, time: .shortened)]
        if job.title != nil { parts.append(job.name) }
        if job.hasMic { parts.append("with microphone") }
        return parts.joined(separator: ", ")
    }

    /// The page before there is a transcript.
    @ViewBuilder private var empty: some View {
        VStack(spacing: 10) {
            switch job.state {
            case .waiting:
                Image(systemName: "clock").font(.largeTitle).foregroundStyle(.secondary)
                Text("Waiting for its turn").font(.title3)
                Text("The app works on one recording at a time.").foregroundStyle(.secondary)
            case .working:
                ProgressView()
                jobStatus(r, job).font(.title3)
            case .failed:
                Image(systemName: "xmark.circle").font(.largeTitle).foregroundStyle(.red)
                Text("This recording failed").font(.title3)
                Text("Choose Window > Log for the details.").foregroundStyle(.secondary)
            case .done:
                Image(systemName: "waveform").font(.largeTitle).foregroundStyle(.secondary)
                Text("Saved without a transcript").font(.title3)
                Text("The transcript pipeline was off when you stopped this recording.").foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
    }

    @ViewBuilder private var actions: some View {
        if job.state == .failed {
            Button("Try Again") { r.retry(job.id) }
        }
        if job.transcript != nil, job.summary == nil, transcribePath != nil, r.claudeReady {
            Button { r.summary(job.id) } label: {
                if summarizing { ProgressView().controlSize(.small) } else { Text("Write Notes") }
            }
            .disabled(busy)
            .help("Claude writes meeting notes: summary, decisions, action items. The transcript text goes to Claude.")
        }
        FollowUpsButton(r: r, items: job.followUps)
        if job.transcript != nil, job.followUps == nil, job.state == .done, transcribePath != nil, r.claudeReady {
            Button {
                r.followUps(job.id)
            } label: {
                if r.steps[job.id] != nil { ProgressView().controlSize(.small) } else { Text("Find Follow-ups") }
            }
            .disabled(busy)
            .help("Claude lists what you have to do after this meeting. You confirm them on the Follow-ups page. The transcript text goes to Claude.")
        }
        if job.transcript != nil, job.state == .done {
            Button { r.askArchive(job) } label: {
                if r.archiving.contains(job.id) { ProgressView().controlSize(.small) } else { Text("Move to Archive…") }
            }
            .disabled(busy)
            .help("Give the meeting a name, and optionally let Claude change the transcript first")
        }
        if job.finished {
            Button("Move to Trash") { r.trashJob(job.id) }
                .disabled(busy)
                .help("Not worth keeping: the audio, transcript and notes go to the Trash")
        }
        Button { NSWorkspace.shared.activateFileViewerSelecting([job.shownFile]) } label: { Image(systemName: "folder") }
            .help("Show in Finder")
            .accessibilityLabel("Show in Finder")
    }
}

/// An archived meeting on the right.
struct MeetingDetail: View {
    @ObservedObject var r: Recorder
    @ObservedObject var a: ArchiveStore
    let e: ArchiveEntry

    var body: some View {
        DocumentPage(title: e.meta.name, facts: facts,
                     problem: e.meta.editPrompt.map { "Changed before archiving: \($0)" },
                     problemIsNote: true,
                     notes: e.notes.isEmpty ? nil : e.notes, transcript: e.transcript,
                     showTranscript: $a.showTranscript,
                     empty: { Text("This meeting has no text.").foregroundStyle(.secondary) },
                     actions: { actions })
    }

    private var facts: String {
        var parts = [e.meta.start.formatted(date: .complete, time: .shortened)]
        if let m = e.meta.minutes { parts.append("\(m) min") }
        if !e.meta.speakers.isEmpty { parts.append(e.meta.speakers.joined(separator: ", ")) }
        if !e.meta.source.isEmpty { parts.append(e.meta.source) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private var actions: some View {
        FollowUpsButton(r: r, items: e.followUps)
        if transcribePath != nil, r.claudeReady {
            Button("Ask Claude…") { a.askClaude(e) }
                .help("Ask a question about this meeting, or let Claude change the transcript and notes (for example a wrong name)")
        }
        Button("Rename…") { a.askRename(e) }
            .help("Give this meeting a new name. The folder name changes too.")
        Button { NSWorkspace.shared.activateFileViewerSelecting([e.folder]) } label: { Image(systemName: "folder") }
            .help("Show in Finder")
            .accessibilityLabel("Show in Finder")
        Button {
            r.selection = nil
            a.trash(e)
        } label: { Image(systemName: "trash") }
            .help("Move this meeting to the Trash")
            .accessibilityLabel("Move this meeting to the Trash")
    }
}

/// The right side for a recording or a meeting: title, facts, actions, then the notes or the transcript.
struct DocumentPage<Empty: View, Actions: View>: View {
    let title: String
    let facts: String
    var problem: String? = nil
    /// true = `problem` is only information, not something that went wrong.
    var problemIsNote = false
    let notes: String?
    let transcript: String?
    @Binding var showTranscript: Bool
    @ViewBuilder let empty: () -> Empty
    @ViewBuilder let actions: () -> Actions
    @AppStorage(archiveFontSizeKey) private var fontSize = 15.0

    private var hasText: Bool { notes != nil || !(transcript ?? "").isEmpty }
    /// Without notes, the transcript shows whatever the picker says.
    private var onTranscript: Bool { showTranscript || notes == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.title2.weight(.semibold)).textSelection(.enabled)
                    Text(facts).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer(minLength: 16)
                HStack(spacing: 8) { actions() }
            }
            if let problem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(problemIsNote ? Color.secondary : Color.orange)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if hasText {
                Picker("Show", selection: Binding(get: { onTranscript }, set: { showTranscript = $0 })) {
                    Text("Notes").tag(false)
                    Text("Transcript").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help(notes == nil ? "No meeting notes yet" : "Show the meeting notes or the full transcript")
            }
            Divider()
            if hasText {
                // An AppKit text view, for the find bar (⌘F) and selection across lines.
                DocumentText(text: (onTranscript ? transcript : notes) ?? "", markdown: !onTranscript, size: fontSize)
            } else {
                empty().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
    }
}

/// Smaller and bigger text for notes and transcripts (⌘− and ⌘+).
struct FontSizeButtons: View {
    @AppStorage(archiveFontSizeKey) private var fontSize = 15.0

    var body: some View {
        ControlGroup {
            Button { fontSize = max(archiveFontSizes.lowerBound, fontSize - 1) } label: {
                Label("Smaller Text", systemImage: "textformat.size.smaller")
            }
            .keyboardShortcut("-")
            .help("Smaller text (⌘−)")
            Button { fontSize = min(archiveFontSizes.upperBound, fontSize + 1) } label: {
                Label("Bigger Text", systemImage: "textformat.size.larger")
            }
            .keyboardShortcut("+")
            .help("Bigger text (⌘+)")
        }
    }
}
