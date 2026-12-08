import AppKit
import SwiftUI

/// The follow-ups of one recording or one meeting that wait for me.
struct FollowUpGroup: Identifiable {
    enum Owner { case job(UUID), meeting(String) }
    var owner: Owner
    var id: String
    var title: String
    var start: Date
    /// The meeting notes, for the link in Wisp. Only a meeting in the vault gets one.
    var notes: URL?
    var items: [FollowUp]
    /// The recording moves to the archive or Claude works on it: changes would get lost.
    var locked: Bool
    var link: SidebarItem {
        switch owner {
        case .job(let id): .job(id)
        case .meeting(let path): .meeting(path)
        }
    }
}

/// All groups with follow-ups to confirm, newest first.
@MainActor
func followUpGroups(_ r: Recorder, _ a: ArchiveStore) -> [FollowUpGroup] {
    let jobs = r.jobs.compactMap { j -> FollowUpGroup? in
        guard let items = j.followUps, !items.isEmpty else { return nil }
        return FollowUpGroup(owner: .job(j.id), id: j.id.uuidString, title: j.displayName,
                             start: recordingStart(j.file.deletingPathExtension().lastPathComponent) ?? j.created,
                             notes: nil, items: items, locked: r.isBusy(j.id))
    }
    let meetings = a.entries.filter { !$0.followUps.isEmpty }.map {
        FollowUpGroup(owner: .meeting($0.id), id: $0.id, title: $0.meta.name, start: $0.meta.start,
                      notes: $0.notesFile, items: $0.followUps, locked: false)
    }
    return (jobs + meetings).sorted { $0.start > $1.start }
}

@MainActor
func followUpsToConfirm(_ r: Recorder, _ a: ArchiveStore) -> Int {
    r.jobs.reduce(0) { $0 + ($1.followUps?.count ?? 0) } + a.entries.reduce(0) { $0 + $1.followUps.count }
}

extension ArchiveStore {
    /// Saves a meeting's followups.json, and shows the change at once (no reload).
    func setFollowUps(_ id: String, _ list: [FollowUp]) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        do {
            try writeFollowUps(list, to: entries[i].followUpsFile)
            replaceFollowUps(at: i, list)
        } catch {
            followUpProblem = "Could not save \(followUpsFileName): \(error.localizedDescription)"
        }
    }
}

/// "Follow-ups (2)" on a recording or meeting page, when it has some. Opens the Follow-ups page.
struct FollowUpsButton: View {
    @ObservedObject var r: Recorder
    let items: [FollowUp]?

    var body: some View {
        if let items, !items.isEmpty {
            Button("Follow-ups (\(items.count))") { r.selection = .followUps }
                .help("Confirm the follow-ups Claude found for you in this meeting")
        }
    }
}

/// The Follow-ups page: what Claude found for me in all recordings and meetings. I change the
/// wording and the day, then Confirm: it becomes a reminder in Wisp and leaves this list.
/// See docs/decisions/0011-*.md and 0012-*.md.
struct FollowUpsView: View {
    @ObservedObject var r: Recorder
    @ObservedObject var a: ArchiveStore

    var body: some View {
        let groups = followUpGroups(r, a)
        let count = groups.reduce(0) { $0 + $1.items.count }
        let vault = wispVault()
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Follow-ups").font(.title2.weight(.semibold))
                Group {
                    if let vault {
                        Text("\(count) to confirm. Confirmed ones go to your Wisp reminders, list \"\(wispList)\", in \(tildePath(vault.path)).")
                    } else {
                        Text("\(count) to confirm. Wisp is not set up on this Mac, so nothing can be confirmed. Open Wisp and pick its folder first.")
                    }
                }
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let p = a.followUpProblem {
                HStack(alignment: .firstTextBaseline) {
                    Text(p).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("OK") { a.followUpProblem = nil }
                }
            }
            Divider()
            if groups.isEmpty {
                empty.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        ForEach(groups) { g in group(g, vault: vault) }
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(20)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "checklist").font(.largeTitle).foregroundStyle(.secondary)
            Text("Nothing to confirm").font(.title3)
            Text(Pref.get(Pref.followUps)
                 ? "After each transcript, Claude lists what you have to do. They show here, and what you confirm goes to Wisp."
                 : "Turn on \"Find my follow-ups with Claude\" in Settings > Pipeline, or click Find Follow-ups on a recording.")
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 380)
    }

    private func group(_ g: FollowUpGroup, vault: URL?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Button { r.selection = g.link } label: { Text(g.title).font(.headline) }
                    .buttonStyle(.link)
                    .help("Open this meeting")
                Text(g.start.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if g.items.count > 1 {
                    Button("Confirm All") { confirm(g, g.items.map(\.id), vault: vault) }
                        .disabled(g.locked || vault == nil)
                        .help("Send all follow-ups of this meeting to Wisp, as they are now")
                }
            }
            ForEach(g.items) { item in row(g, item, vault: vault) }
        }
    }

    private func row(_ g: FollowUpGroup, _ item: FollowUp, vault: URL?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "sparkles").foregroundStyle(.secondary)
                .help("Claude found this. Change the wording and the day if you like, then confirm it.")
            VStack(alignment: .leading, spacing: 3) {
                TextField("Follow-up", text: Binding(get: { item.text }, set: { v in edit(g, item.id) { $0.text = v } }),
                          axis: .vertical)
                    .textFieldStyle(.plain)
                if let details = details(item) {
                    Text(details).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            DatePicker("Due", selection: Binding(get: { dueDay(item) }, set: { d in edit(g, item.id) { $0.dueDate = dayString(d) } }),
                       displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.field)
                .fixedSize()
                .help(item.dueDate == nil ? "No due date was said: the next work day. Change it if you like." : "The due day in Wisp")
            Button("Confirm") { confirm(g, [item.id], vault: vault) }
                .disabled(vault == nil)
                .help("Add it to your Wisp reminders, and take it off this list")
            Button { remove(g, [item.id]) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Not a follow-up for me: delete it")
                .accessibilityLabel("Dismiss")
        }
        .disabled(g.locked)
    }

    /// The day the reminder gets: Claude's or mine, else the next work day.
    private func dueDay(_ f: FollowUp) -> Date {
        f.dueDate.flatMap(dayDate) ?? nextWorkday(after: Date())
    }

    /// "Due Friday · 12:34 · “I'll send it to you”"
    private func details(_ f: FollowUp) -> String? {
        let parts = [f.due.map { "Due \($0)" }, f.at, f.quote.map { "“\($0)”" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Sends the follow-ups to Wisp, then takes them off the list. If Wisp cannot get them, they stay.
    private func confirm(_ g: FollowUpGroup, _ ids: [UUID], vault: URL?) {
        guard let vault else { return }
        let picked = g.items.filter { ids.contains($0.id) }
        let reminders = picked.map {
            wispReminder($0, due: dayString(dueDay($0)), meeting: g.title, start: g.start, notes: g.notes, vault: vault)
        }
        do {
            try dropInWispInbox(reminders, vault: vault)
            a.followUpProblem = nil
            r.addLog("[\(g.title)] To Wisp: " + picked.map(\.text).joined(separator: "; ") + "\n")
            remove(g, ids)
        } catch {
            a.followUpProblem = "Could not hand the follow-ups to Wisp: \(error.localizedDescription)"
        }
    }

    private func remove(_ g: FollowUpGroup, _ ids: [UUID]) {
        change(g) { $0.removeAll { ids.contains($0.id) } }
    }

    private func edit(_ g: FollowUpGroup, _ id: UUID, _ apply: @escaping (inout FollowUp) -> Void) {
        change(g) { items in
            if let i = items.firstIndex(where: { $0.id == id }) { apply(&items[i]) }
        }
    }

    private func change(_ g: FollowUpGroup, _ apply: (inout [FollowUp]) -> Void) {
        var items = g.items
        apply(&items)
        switch g.owner {
        case .job(let id): r.setFollowUps(id, items)
        case .meeting(let id): a.setFollowUps(id, items)
        }
    }
}
