import AppKit
import SwiftUI

// GUI apps do not get the shell PATH, so look in the usual install places.
let catapPath = ["~/.local/bin/catap", "/opt/homebrew/bin/catap", "/usr/local/bin/catap"]
    .map { NSString(string: $0).expandingTildeInPath }
    .first { FileManager.default.isExecutableFile(atPath: $0) }

let outputDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Music/Sound Recorder")

func runCatap(_ args: [String]) -> String {
    guard let catapPath else { return "" }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: catapPath)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

@MainActor
final class Recorder: ObservableObject {
    @Published var devices: [Device] = []
    @Published var apps: [String] = []
    @Published var running: Process?
    @Published var started = Date()
    @Published var log = ""
    @Published var lastFile: URL?
    // UI selection lives here, not in @State: @State is a macro whose plugin ships only with full Xcode, not the Command Line Tools (brew builds).
    @Published var mode = 0
    @Published var deviceUID = ""
    @Published var app = ""

    func refresh() {
        devices = parseDevices(runCatap(["list-devices"]))
        apps = parseApps(runCatap(["list-apps", "--all"]))
    }

    func start(source: [String], label: String, trim: Bool) {
        guard let catapPath else { return }
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "")
        let safe = label.replacingOccurrences(of: #"[/:]"#, with: "-", options: .regularExpression)
        let file = outputDir.appendingPathComponent("\(safe)-\(stamp).wav")

        let p = Process()
        p.executableURL = URL(fileURLWithPath: catapPath)
        p.arguments = ["record"] + source + ["-o", file.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            Task { @MainActor in self.log += s }
        }
        p.terminationHandler = { _ in
            // Runs off the main thread, so trimming does not block the window.
            var note = ""
            if trim, FileManager.default.fileExists(atPath: file.path) {
                do {
                    if let t = try trimSilence(file) {
                        note = String(format: "Trimmed silence: %.1f s -> %.1f s\n", t.before, t.after)
                    }
                } catch {
                    note = "Trim failed, kept the untrimmed file: \(error.localizedDescription)\n"
                }
            }
            Task { @MainActor in
                self.log += note
                pipe.fileHandleForReading.readabilityHandler = nil
                self.running = nil
                if FileManager.default.fileExists(atPath: file.path) { self.lastFile = file }
            }
        }
        log = ""
        lastFile = nil
        do {
            try p.run()
            running = p
            started = Date()
        } catch {
            log = "Could not start catap: \(error.localizedDescription)"
        }
    }

    // catap saves the file on Ctrl+C, so send SIGINT.
    func stop() { running?.interrupt() }
}

struct ContentView: View {
    @StateObject private var r = Recorder()
    @AppStorage("trimSilence") private var trim = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if catapPath == nil {
                Text("catap not found. Run: uv tool install catap").foregroundStyle(.red)
            }
            Picker("Record", selection: $r.mode) {
                Text("Output device").tag(0)
                Text("App").tag(1)
            }
            .pickerStyle(.segmented)

            HStack {
                if r.mode == 0 {
                    Picker("Device", selection: $r.deviceUID) {
                        ForEach(r.devices, id: \.uid) { Text($0.name).tag($0.uid) }
                    }
                } else {
                    Picker("App", selection: $r.app) {
                        ForEach(r.apps, id: \.self) { Text($0).tag($0) }
                    }
                }
                Button("Refresh", action: refresh)
            }
            .disabled(r.running != nil)

            HStack {
                Button(r.running == nil ? "Record" : "Stop", action: toggle)
                    .keyboardShortcut(.defaultAction)
                    .disabled(r.running == nil && (r.mode == 0 ? r.deviceUID.isEmpty : r.app.isEmpty))
                if r.running != nil {
                    TimelineView(.periodic(from: r.started, by: 1)) { ctx in
                        Text(Duration.seconds(ctx.date.timeIntervalSince(r.started))
                            .formatted(.time(pattern: .minuteSecond)))
                            .monospacedDigit()
                    }
                }
                Spacer()
                Toggle("Trim silence", isOn: $trim).disabled(r.running != nil)
                if let f = r.lastFile, r.running == nil {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f]) }
                }
            }

            Text(r.log.isEmpty ? "Saves to ~/Music/Sound Recorder" : r.log)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding()
        .frame(width: 460)
        .onAppear(perform: refresh)
    }

    private func refresh() {
        r.refresh()
        if !r.devices.contains(where: { $0.uid == r.deviceUID }) { r.deviceUID = r.devices.first?.uid ?? "" }
        if !r.apps.contains(r.app) { r.app = r.apps.first ?? "" }
    }

    private func toggle() {
        if r.running != nil { return r.stop() }
        if r.mode == 0, let d = r.devices.first(where: { $0.uid == r.deviceUID }) {
            r.start(source: ["--device", d.uid], label: d.name, trim: trim)
        } else if r.mode == 1 {
            r.start(source: [r.app], label: r.app, trim: trim)
        }
    }
}

@main
struct SoundRecorderApp: App {
    var body: some Scene {
        WindowGroup("Sound Recorder") { ContentView() }
            .windowResizability(.contentSize)
    }
}
