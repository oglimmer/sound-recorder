import Foundation

struct Device: Hashable {
    let name: String
    let uid: String
}

/// Output devices from `catap list-devices` (text only, catap has no JSON mode).
func parseDevices(_ text: String) -> [Device] {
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
        } else if line.contains("[output"), let n = name, let u = uid, !out.contains(where: { $0.uid == u }) {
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
