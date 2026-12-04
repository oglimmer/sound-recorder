import AppKit
import SwiftUI

/// "Ask Claude" for an archived meeting: change the transcript and notes as the user asks
/// (for example a wrong name), or ask a question and get an answer that changes no file.
/// The text goes to Claude, like the meeting notes. The work is in sr-transcribe (--edit, --ask).
enum AskMode: String, CaseIterable, Identifiable {
    case ask, change
    var id: Self { self }
    var title: String { self == .ask ? "Ask a Question" : "Change the Text" }
}

extension ArchiveStore {
    func askClaude(_ e: ArchiveEntry) {
        if asking?.id != e.id {
            askText = ""
            askAnswer = nil
            askQuestion = ""
            askResult = nil
            askProblem = nil
        }
        asking = e
    }

    /// Adds the answer to the end of notes.md, with the question as a heading.
    func appendAnswer(_ e: ArchiveEntry, question: String, answer: String) {
        let heading = question.split(whereSeparator: \.isNewline).joined(separator: " ")
        var notes = (try? String(contentsOf: e.notesFile, encoding: .utf8)) ?? ""
        if !notes.isEmpty && !notes.hasSuffix("\n") { notes += "\n" }
        notes += (notes.isEmpty ? "" : "\n") + "## \(heading)\n\n\(answer.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        do {
            try notes.write(to: e.notesFile, atomically: true, encoding: .utf8)
            answerAdded = true
        } catch {
            askProblem = "Could not write notes.md: \(error.localizedDescription)"
        }
        reload()
    }
}

extension Recorder {
    /// Runs the Ask Claude sheet's request for meeting `e`, off the main thread.
    func runAskClaude(_ e: ArchiveEntry) {
        let a = archive
        let request = a.askText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !a.askBusy, let claudePath, let transcribePath, claudeReady else { return }
        let mode = a.askMode
        a.askBusy = true
        a.askAnswer = nil
        a.askResult = nil
        a.askProblem = nil
        a.answerAdded = false
        a.askQuestion = request
        let tag = "[\(e.meta.name)] "
        let also = FileManager.default.fileExists(atPath: e.notesFile.path) ? ["--also", e.notesFile.path] : []
        addLog(tag + (mode == .ask ? "Question for Claude: " : "Change by Claude: ") + request + "\n")
        Task.detached {
            let (answer, result, problem) = self.askClaudeWork(e, mode: mode, request: request, claude: claudePath,
                                                               transcribePath: transcribePath, also: also, tag: tag)
            await MainActor.run {
                a.askBusy = false
                a.askAnswer = answer
                a.askResult = result
                a.askProblem = problem
                if mode == .change, problem == nil {
                    a.askText = ""
                    a.reload()
                }
            }
        }
    }
    /// The work of runAskClaude. Returns the answer (ask), what changed (change), or a problem.
    nonisolated func askClaudeWork(_ e: ArchiveEntry, mode: AskMode, request: String, claude: String,
                                   transcribePath: String, also: [String], tag: String) -> (String?, String?, String?) {
        switch mode {
        case .ask:
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("answer-\(UUID().uuidString).md")
            defer { try? FileManager.default.removeItem(at: out) }
            let (output, failed) = runHelper(transcribePath, [e.transcriptFile.path, "--ask", request,
                                                              "--answer", out.path, "--claude", claude] + also, tag: tag)
            guard failed == nil, let answer = try? String(contentsOf: out, encoding: .utf8) else {
                return (nil, nil, lastProblem(output) ?? "Claude could not answer. Open the log for details.")
            }
            return (answer, nil, nil)
        case .change:
            let (output, failed) = runHelper(transcribePath, [e.transcriptFile.path, "--edit", request, "--claude", claude,
                                                              "--words", wordsFile.path] + also, tag: tag)
            if failed != nil { return (nil, nil, lastProblem(output) ?? "Claude could not change the text. Open the log for details.") }
            // What Claude did: its note, the file names and the replacements.
            let result = output.split(separator: "\n").filter { !$0.hasPrefix("Changing the text") }.joined(separator: "\n")
            return (nil, result, nil)
        }
    }
}

struct AskClaudeSheet: View {
    @ObservedObject var r: Recorder
    @ObservedObject var a: ArchiveStore
    let e: ArchiveEntry
    @AppStorage(archiveFontSizeKey) private var fontSize = 15.0
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Ask Claude").font(.headline)
                Spacer()
                Picker("", selection: $a.askMode) {
                    ForEach(AskMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(a.askBusy)
            }
            TextEditor(text: $a.askText)
                .font(.body)
                .frame(height: 70)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
                .disabled(a.askBusy)
            Text(a.askMode == .ask
                 ? "Claude answers from the transcript and notes. No file changes. For example: \"What did Anna promise to do?\""
                 : "Claude changes the transcript and the notes. For example: \"Write Jon as John.\" or \"Speaker 1 is Anna.\" The old text of each file is kept as .original.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if a.askBusy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(a.askMode == .ask ? "Claude reads the meeting…" : "Claude changes the text…")
                        .foregroundStyle(.secondary)
                }
            }
            if let p = a.askProblem {
                Text(p).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let result = a.askResult {
                ScrollView {
                    Text(result.isEmpty ? "Claude changed nothing." : result)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
            }
            if let answer = a.askAnswer {
                Divider()
                ScrollView {
                    MarkdownView(text: answer, size: fontSize)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 120, maxHeight: 360)
            }

            HStack {
                if let answer = a.askAnswer {
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(answer, forType: .string)
                        copied = true
                    }
                    .help("Copy the answer as Markdown")
                    Button(a.answerAdded ? "Added to Notes" : "Add to Notes") {
                        a.appendAnswer(e, question: a.askQuestion, answer: answer)
                    }
                    .disabled(a.answerAdded)
                    .help("Add the question and the answer to the end of the meeting notes")
                }
                Spacer()
                Button("Close") { a.asking = nil }
                    .keyboardShortcut(.cancelAction)
                    .help(a.askBusy ? "Close. Claude goes on, and a change still gets saved (Esc)" : "Close (Esc)")
                Button(a.askMode == .ask ? "Ask" : "Change") { r.runAskClaude(e) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(a.askBusy || a.askText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help(a.askMode == .ask ? "Send the question, the transcript and the notes to Claude (⌘Return)"
                                            : "Let Claude change the transcript and the notes (⌘Return)")
            }
        }
        .padding(20)
        .frame(width: 560)
        .onChange(of: a.askAnswer) { _, _ in copied = false }
    }
}
