import Foundation

struct Device: Hashable {
    let name: String
    let uid: String
}

/// Output devices (or input devices with kind "input") from `catap list-devices` (text only, catap has no JSON mode).
func parseDevices(_ text: String, kind: String = "output") -> [Device] {
    var out: [Device] = []
    var name: String?
    var uid: String?
    for line in text.split(separator: "\n") {
        if !line.hasPrefix(" ") {
            name = String(line).replacingOccurrences(
                of: #" \((default|system)[^)]*\)$"#, with: "", options: .regularExpression)
            uid = nil
        } else if let r = line.range(of: "UID: ") {
            uid = String(line[r.upperBound...])
        } else if line.contains("[\(kind)"), let n = name, let u = uid, !out.contains(where: { $0.uid == u }) {
            out.append(Device(name: n, uid: u))
        }
    }
    return out
}

/// Unique app names from `catap list-apps --all`. Columns are split by 2+ spaces; the first 3 chars are the status.
func parseApps(_ text: String) -> [String] {
    var names = Set<String>()
    for line in text.split(separator: "\n").dropFirst(2) {
        let name = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
            .components(separatedBy: "  ")[0]
        if !name.isEmpty { names.insert(name) }
    }
    return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
}

/// A transcription model, as `sr-transcribe --info` reports it.
struct ModelInfo: Decodable, Hashable {
    let id: String
    let name: String
    let path: String
    let downloaded: Bool
    let bytes: Int64
}

/// Models from the JSON line of `sr-transcribe --info`. Other lines (warnings) are skipped.
func parseModelInfo(_ text: String) -> [ModelInfo] {
    struct Info: Decodable { let models: [ModelInfo] }
    for line in text.split(separator: "\n").reversed() where line.hasPrefix("{") {
        if let info = try? JSONDecoder().decode(Info.self, from: Data(line.utf8)) { return info.models }
    }
    return []
}

/// Rewrites catap's terminal text for the app log. catap talks about Ctrl+C and "this terminal",
/// which is wrong inside the app. `withMic`: the silent file is only the output track.
func cleanCatapLog(_ text: String, withMic: Bool) -> String {
    let silent = withMic
        ? "The output track is silent. That is normal if nobody else talked. If someone did, allow Sound Recorder in System Settings > Privacy & Security > Screen & System Audio Recording, then restart the app.\n"
        : "The recording is silent. If audio was playing, allow Sound Recorder in System Settings > Privacy & Security > Screen & System Audio Recording, then restart the app.\n"
    return text
        .replacingOccurrences(of: " (Ctrl+C to stop)", with: "")
        .replacingOccurrences(of: #"Warning: the capture contained only silence\.\n(?:.*\n){0,3}?.*restart the terminal app\.\n?"#,
                              with: silent, options: .regularExpression)
}

/// Words from words.txt: one per line, "#" starts a comment. Same rules as sr-transcribe.
func parseWordList(_ text: String) -> [String] {
    var seen = Set<String>()
    return text.split(separator: "\n").compactMap { line in
        let w = (line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            .trimmingCharacters(in: .whitespaces)
        return w.isEmpty || !seen.insert(w).inserted ? nil : w
    }
}

/// From `claude auth status` (pretty-printed JSON). nil = not JSON (old claude or an error).
struct ClaudeStatus: Decodable, Equatable {
    let loggedIn: Bool
    var email: String?
    var subscriptionType: String?
}

func parseClaudeStatus(_ text: String) -> ClaudeStatus? {
    guard let start = text.firstIndex(of: "{") else { return nil }
    return try? JSONDecoder().decode(ClaudeStatus.self, from: Data(text[start...].utf8))
}
