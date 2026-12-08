import AppKit
import SwiftUI

/// The meetings in the archive folder, and the search over them. The selection is Recorder.selection.
/// UI state lives here, not in @State (see the note on Recorder).
@MainActor
final class ArchiveStore: ObservableObject {
    @Published private(set) var entries: [ArchiveEntry] = []
    @Published var query = ""
    /// false = show the notes, true = the transcript. For recordings and meetings alike.
    @Published var showTranscript = false
    /// The meeting the Rename sheet is open for, and the name typed there.
    @Published var renaming: ArchiveEntry?
    @Published var newName = ""
    /// The meeting the Ask Claude sheet is open for, and its state. See AskClaude.swift.
    @Published var asking: ArchiveEntry?
    @Published var askMode: AskMode = .ask
    @Published var askText = ""
    /// The question the answer is for (askText can change after).
    @Published var askQuestion = ""
    @Published var askBusy = false
    @Published var askAnswer: String?
    /// What Claude changed, after Change the Text.
    @Published var askResult: String?
    @Published var askProblem: String?
    @Published var answerAdded = false
    /// Shows "Copied" for a moment after Copy Prompt.
    @Published var copied = false
    /// What went wrong on the Follow-ups page (save, or the hand-over to Wisp). nil = nothing.
    @Published var followUpProblem: String?

    var results: [ArchiveEntry] { entries.filter { archiveMatches($0, query) } }

    /// Reads the archive folder again, off the main thread.
    func reload() {
        let dir = archiveDir()
        Task.detached {
            let entries = loadArchive(dir)
            await MainActor.run { self.entries = entries }
        }
    }

    /// Copies the guide for Claude Code. It also goes to CLAUDE.md in the archive folder.
    func copyPrompt() {
        let dir = archiveDir()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        writeArchiveGuideIfMissing(dir)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(archiveGuide(dir) + "\n\nMy question: ", forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    func askRename(_ e: ArchiveEntry) {
        newName = e.meta.name
        renaming = e
    }

    /// Changes the name in meeting.json and the folder name. Returns the folder after the change.
    @discardableResult
    func rename(_ e: ArchiveEntry, to name: String) -> URL {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return e.folder }
        var folder = e.folder
        var meta = e.meta
        meta.name = name
        let fm = FileManager.default
        do {
            try ArchiveMeta.encoder.encode(meta).write(to: e.folder.appendingPathComponent("meeting.json"))
            let wanted = archiveFolderName(name: name, start: meta.start)
            if wanted != e.folder.lastPathComponent {
                let target = freeFolder(in: e.folder.deletingLastPathComponent(), wanted)
                try fm.moveItem(at: e.folder, to: target)
                folder = target
            }
        } catch {
            NSSound.beep()
        }
        reload()
        return folder
    }

    /// For setFollowUps: the file is written, so change only the list in memory.
    func replaceFollowUps(at i: Int, _ list: [FollowUp]) {
        entries[i].followUps = list
    }

    /// To the Trash, so it can come back.
    func trash(_ e: ArchiveEntry) {
        try? FileManager.default.trashItem(at: e.folder, resultingItemURL: nil)
        reload()
    }
}

struct ArchiveRow: View {
    let e: ArchiveEntry
    let query: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(e.meta.name).lineLimit(1)
            Text(e.meta.start.formatted(date: .abbreviated, time: .shortened)
                 + (e.meta.minutes.map { " · \($0) min" } ?? ""))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let s = archiveSnippet(e, query) {
                Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Text size of the notes and transcript in the archive and on the Document page. Settings > Archive, or ⌘+ and ⌘−.
let archiveFontSizeKey = "archiveFontSize"
let archiveFontSizes: ClosedRange<Double> = 11...28

/// Meeting notes as Markdown: headings, lists, quotes, code and rules from `markdownBlocks`,
/// bold, italics, code and links inside each block from SwiftUI.
struct MarkdownView: View {
    let text: String
    let size: Double

    var body: some View {
        VStack(alignment: .leading, spacing: size * 0.6) {
            ForEach(Array(markdownBlocks(text).enumerated()), id: \.offset) { _, block in
                view(block)
            }
        }
    }

    @ViewBuilder private func view(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let t):
            Text(inline(t))
                .font(.system(size: size * [1.6, 1.35, 1.15, 1.05, 1, 1][level - 1], weight: level <= 2 ? .bold : .semibold))
                .padding(.top, level <= 2 ? size * 0.5 : size * 0.2)
        case .item(let marker, let indent, let t):
            HStack(alignment: .firstTextBaseline, spacing: size * 0.4) {
                Text(marker).foregroundStyle(.secondary).frame(minWidth: size, alignment: .trailing)
                Text(inline(t)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, Double(indent) * size * 1.4)
        case .quote(let t):
            Text(inline(t))
                .foregroundStyle(.secondary)
                .padding(.leading, size * 0.7)
                .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 3) }
        case .code(let t):
            Text(t)
                .font(.system(size: size * 0.9, design: .monospaced))
                .padding(size * 0.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        case .paragraph(let t):
            Text(inline(t)).lineSpacing(size * 0.2)
        case .rule:
            Divider()
        }
    }

    private func inline(_ t: String) -> AttributedString {
        (try? AttributedString(markdown: t, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(t)
    }
}

struct RenameSheet: View {
    @ObservedObject var r: Recorder
    @ObservedObject var a: ArchiveStore
    let e: ArchiveEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Meeting").font(.headline)
            TextField("Name", text: $a.newName).frame(width: 360)
            HStack {
                Spacer()
                Button("Cancel") { a.renaming = nil }.keyboardShortcut(.cancelAction)
                    .help("Keep the old name (Esc)")
                Button("Rename") {
                    // The folder name changes, so the sidebar selection follows it.
                    r.selection = .meeting(a.rename(e, to: a.newName).path)
                    a.renaming = nil
                }
                .keyboardShortcut(.defaultAction)
                .help("Save the new name (Return)")
                .disabled(a.newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
    }
}

/// "Move to Archive" for one recording: the meeting name, and an optional prompt for Claude.
struct ArchiveSheet: View {
    @ObservedObject var r: Recorder
    let job: Job
    /// The last prompt, so a fix that is needed often does not have to be typed again.
    @AppStorage("archivePrompt") private var prompt = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Move to Archive").font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                Text("Meeting name")
                TextField("For example: Weekly sync with the data team", text: $r.archiveName)
                if let note = r.calendarNote {
                    HStack(spacing: 6) {
                        if r.calendarBusy { ProgressView().controlSize(.small) }
                        Text(note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Prompt for Claude (optional)")
                    Spacer()
                    Button("Clear") { prompt = "" }.buttonStyle(.link).disabled(prompt.isEmpty)
                        .help("Empty the prompt. Then Claude does not change the transcript.")
                }
                TextEditor(text: $prompt)
                    .font(.body)
                    .frame(height: 80)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
                    .disabled(!r.claudeReady)
                Text("Claude changes the transcript before the move. For example: \"Write Jon as John.\" or \"Speaker 1 is Anna.\" or \"Remove the small talk at the start.\" The old text is kept as transcript.original.txt.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(r.claudeReady
                 ? "Claude writes meeting notes if there are none. The transcript and notes go to \(tildePath(archiveDir().path)). The audio goes to the Trash."
                 : "Claude Code is not ready, so there is no prompt and no new notes. The transcript goes to \(tildePath(archiveDir().path)). The audio goes to the Trash.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { r.archiveSheet = nil }.keyboardShortcut(.cancelAction)
                    .help("Keep the recording in the list (Esc)")
                Button("Move to Archive") {
                    r.moveToArchive(job.id, name: r.archiveName, prompt: r.claudeReady ? prompt : "")
                    r.archiveSheet = nil
                }
                .keyboardShortcut(.defaultAction)
                .help("Run the prompt (if any), write notes if missing, copy to the archive, and move the recording files to the Trash (Return)")
                .disabled(r.archiveName.trimmingCharacters(in: .whitespaces).isEmpty || r.calendarBusy)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
