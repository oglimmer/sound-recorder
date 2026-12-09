import AppKit
import SwiftUI

/// The "How Sound Recorder works" window (Help menu, or the ? button).
/// It reads the real paths and what is installed, so it matches this Mac.
struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("How Sound Recorder works")
                    .font(.title2.weight(.semibold))

                step("record.circle", "1. Recording") {
                    para("The app records the sound of one output device (for example your headset) or one app. It uses catap, which listens to the sound before it reaches the speaker. Other apps keep playing as usual.")
                    para("With a microphone picked, the app also records your own voice. The microphone is shared, so Zoom or Meet keep using it. Use headphones: with speakers, the microphone also hears the others.")
                    para("Click the red button at the bottom of the sidebar, or press Command-R, to start and to stop. The app saves a WAV file in \(tildePath(outputDir.path)).")
                }

                step("waveform", "2. After Stop") {
                    para("With a microphone, the app keeps two tracks (the others, and you) in a .tracks folder and mixes them into one WAV file.")
                    para("Trim silence cuts silent parts at the start and the end (Settings > Pipeline).")
                    para("Then the transcript pipeline runs, if its switch on the New Recording page is on. You pick its steps in Settings > Pipeline: transcript, fix names and terms, name from your calendar, meeting notes, follow-ups, audio to the Trash, and the archive. In Settings > Claude Steps, each Claude step uses its prompt or one of your Claude Code skills.")
                    para("You can record the next meeting at once. Each recording goes to Recordings in the sidebar and waits its turn. The app works on one at a time, also while you record. If you quit the app, it continues at the next start.")
                }

                step("text.bubble", "3. Transcript") {
                    para("The speech model Qwen3-ASR turns the speech into text. It runs on this Mac, and the audio does not leave it. It finds the language by itself.")
                    para("A second model on this Mac (Nemotron 3 Diarization) tells voices apart. Your microphone is \"Me\". The others are \"Speaker 1\", \"Speaker 2\", and so on, up to 8. A new line starts when the speaker changes or after a pause.")
                    para("The transcript is a .txt file next to the recording. A 20 minute meeting takes about 1 to 2 minutes.")
                }

                step("archivebox", "Archive") {
                    para("With \"Move to the archive\" on in Settings > Pipeline, a recording goes to the archive by itself when its steps are done, named after the calendar event, else after the notes. If a step had a problem, it waits in the list.")
                    para("To keep a recording for the long term, select it and click Move to Archive. Give it a name. If your Google Calendar has an event at the time of the recording, Claude puts its title in the name field (Settings > Pipeline > Name the recording from Google Calendar). A prompt for Claude can fix the transcript first, for example \"Write Jon as John\". Claude writes meeting notes if there are none. The audio goes to the Trash. A recording you do not want to keep: click Move to Trash. The audio, transcript and notes go to the Trash.")
                    para("Archive in the sidebar lists all archived meetings. The search field searches their names, notes and transcripts. Copy Prompt for Claude Code gives Claude Code what it needs to search the archive and answer your questions.")
                    para("To work on one meeting, select it and click Ask Claude. Ask a Question: Claude answers from the transcript and notes, and no file changes. You can copy the answer, or add it to the end of the notes. Change the Text: Claude changes the transcript and the notes, for example \"Write Jon as John.\" The old text of each file is kept as .original.")
                    para("To find a word in the notes or the transcript, press ⌘F. ⌘G finds the next one, ⇧⌘G the one before. Esc closes the find bar.")
                }

                step("list.bullet", "4. Word list") {
                    para("The word list holds names of products, teams, bots and internal terms, one per line. The speech model gets them as hints, so it spells them right. To change it, choose File > Edit Word List.")
                    path(wordsFile.path)
                }

                step("sparkles", "5. Fix names and terms with Claude") {
                    para("If this is on, Claude reads the finished transcript. It fixes only misheard names and terms, and it lists each change in the log. It never rewrites other text.")
                    para("It also puts in real names for speakers when the talk makes them clear, for example \"Hi, Robin\" and then that voice answers. If it is not sure, the label stays \"Speaker N\".")
                    para("It adds new company terms to the word list: at most 5 per meeting, no people's names.")
                    para("Privacy: the transcript text goes to Anthropic through your Claude Code login. The audio stays on this Mac. If Claude fails, the transcript stays as it is.")
                }

                step("trash", "6. Move the audio to the Trash") {
                    para("If this is on, the app keeps only the transcript. The audio goes to the Trash, and only after the transcript was written. You can put it back from the Trash.")
                }

                step("doc.text", "7. Meeting notes") {
                    para("After the transcript, select the recording and click Write Notes, or turn on \"Write meeting notes with Claude\" in Settings > Pipeline to get them every time. Claude writes meeting notes: a short summary, decisions, action items with owners, the discussion by topic, and open questions. The notes are in the language of the meeting.")
                    para("They are saved next to the transcript as <name>.summary.md and show next to the transcript when they are done. The transcript text goes to Claude.")
                }

                step("checklist", "8. Follow-ups") {
                    para("Turn on \"Find my follow-ups with Claude\" in Settings > Pipeline, or click Find Follow-ups on a recording. Claude lists what you have to do after the meeting: tasks you took or got, things you promised, and things others promised you.")
                    para("Nothing counts until you confirm it. Open Follow-ups in the sidebar (⌘3). Change the wording and the due day if you like, then click Confirm: it becomes a reminder in Wisp (list \"todo\") and leaves this list. ✕ deletes it. Follow-ups you have not confirmed yet go to the archive with the meeting.")
                    para("Claude also finds points for your next 1:1 with someone, and notes about a person. Change the kind and the person if you like. Confirm adds them to that person's note in Wisp's People folder: 1:1 points under \"Next 1:1\", notes under \"Notes\" with the date of the meeting. Wisp's 1:1s view lists the people.")
                    para("Settings > Archive > Move the Archive into Wisp puts the meetings into Wisp's folder, so Wisp shows them as notes and each reminder links to its meeting notes.")
                }

                step("gearshape", "On this Mac") {
                    status("catap (recording)", catapPath)
                    status("sr-transcribe (transcript)", transcribePath)
                    status("claude (fix names and terms)", claudePath)
                    para("The app remembers all your settings.")
                }

                step("exclamationmark.triangle", "If something goes wrong") {
                    para("A recording with only silence: allow Sound Recorder in System Settings > Privacy & Security > Screen & System Audio Recording, then restart the app.")
                    para("No voice from the microphone: allow Sound Recorder in System Settings > Privacy & Security > Microphone.")
                    para("Any other problem shows in red at the bottom of the sidebar. Choose Window > Log for the details.")
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 520, height: 640)
        .textSelection(.enabled)
    }

    private func step(_ icon: String, _ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                content()
            }
        }
    }

    private func para(_ text: String) -> some View {
        Text(text).fixedSize(horizontal: false, vertical: true)
    }

    private func path(_ p: String) -> some View {
        Text(tildePath(p)).font(.callout.monospaced()).foregroundStyle(.secondary)
    }

    private func status(_ name: String, _ found: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: found == nil ? "xmark.circle" : "checkmark.circle")
                .foregroundStyle(found == nil ? Color.red : Color.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(found.map(tildePath) ?? "not installed")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A "?" button that opens the help window.
struct HelpButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: "help") } label: { Image(systemName: "questionmark.circle") }
            .buttonStyle(.borderless)
            .help("How Sound Recorder works")
            .accessibilityLabel("How Sound Recorder works")
    }
}

/// Replaces the default Help menu item, which has no help book to open.
struct HelpCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("How Sound Recorder Works") { openWindow(id: "help") }
                .keyboardShortcut("?", modifiers: .command)
        }
    }
}
