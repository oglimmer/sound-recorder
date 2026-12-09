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
/// wording, the kind, the person and the day, then Confirm: a to-do becomes a reminder in Wisp, a 1:1
/// point or note goes to the person's note in Wisp, and it leaves this list.
/// See docs/decisions/0011-*.md, 0012-*.md and 0013-*.md.
struct FollowUpsView: View {
    @ObservedObject var r: Recorder
    @ObservedObject var a: ArchiveStore

    var body: some View {
        let groups = followUpGroups(r, a)
        let count = groups.reduce(0) { $0 + $1.items.count }
        let vault = wispVault()
        let people = vault.map(wispPeople) ?? []
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Follow-ups").font(.title2.weight(.semibold))
                Group {
                    if let vault {
                        Text("\(count) to confirm. A to-do goes to your Wisp reminders, list \"\(wispList)\". A 1:1 point or note goes to the person's note in \(tildePath(wispPeopleDir(vault).path)).")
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
                        ForEach(groups) { g in group(g, vault: vault, people: people) }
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
                 ? "After each transcript, Claude lists what you have to do, and notes and points for your next 1:1s. They show here, and what you confirm goes to Wisp."
                 : "Turn on \"Find my follow-ups with Claude\" in Settings > Pipeline, or click Find Follow-ups on a recording.")
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 380)
    }

    private func group(_ g: FollowUpGroup, vault: URL?, people: [String]) -> some View {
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
                        .disabled(g.locked || vault == nil || g.items.contains { !ready($0) })
                        .help(g.items.contains { !ready($0) }
                              ? "Pick the person for each 1:1 point and note first"
                              : "Send all follow-ups of this meeting to Wisp, as they are now")
                }
            }
            ForEach(g.items) { item in row(g, item, vault: vault, people: people) }
        }
    }

    private func row(_ g: FollowUpGroup, _ item: FollowUp, vault: URL?, people: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon(item.type)).foregroundStyle(.secondary)
                .help("Claude found this. Change the wording, the kind and the person if you like, then confirm it.")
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
            Picker("Kind", selection: Binding(get: { item.type }, set: { k in edit(g, item.id) { $0.kind = k } })) {
                ForEach(FollowUpKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .help("To-do: a Wisp reminder. Next 1:1: a point for your next 1:1 with the person. 1:1 Note: a note about the person, under the meeting's date.")
            if item.type == .action {
                DatePicker("Due", selection: Binding(get: { dueDay(item) }, set: { d in edit(g, item.id) { $0.dueDate = dayString(d) } }),
                           displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.field)
                    .fixedSize()
                    .help(item.dueDate == nil ? "No due date was said: the next work day. Change it if you like." : "The due day in Wisp")
            } else {
                personField(g, item, people: people)
            }
            Button("Confirm") { confirm(g, [item.id], vault: vault) }
                .disabled(vault == nil || !ready(item))
                .help(ready(item) ? destination(item) : "Pick the person first")
            Button { remove(g, [item.id]) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Not a follow-up for me: delete it")
                .accessibilityLabel("Dismiss")
        }
        .disabled(g.locked)
    }

    /// The person a 1:1 point or note goes to: typed, or picked from the notes in People/.
    /// A new name gets a new note in Wisp.
    private func personField(_ g: FollowUpGroup, _ item: FollowUp, people: [String]) -> some View {
        let name = Binding(get: { item.person ?? "" }, set: { v in edit(g, item.id) { $0.person = v } })
        let known = person(item).map { p in people.contains { $0.caseInsensitiveCompare(p) == .orderedSame } } ?? true
        return HStack(spacing: 2) {
            TextField("Person", text: name)
                .frame(width: 120)
                .help(known ? "Who this is about: their note in Wisp's People folder"
                            : "Not in Wisp's People folder yet: confirming makes a new note for this name")
            if !people.isEmpty {
                Menu {
                    ForEach(people, id: \.self) { p in Button(p) { name.wrappedValue = p } }
                } label: { Image(systemName: "person.crop.circle") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Pick a person from Wisp's People folder")
            }
            if !known { Image(systemName: "plus.circle").foregroundStyle(.secondary).help("A new person in Wisp") }
        }
    }

    private func icon(_ k: FollowUpKind) -> String {
        switch k {
        case .action: "checkmark.circle"
        case .oneonone: "person.2"
        case .note: "note.text"
        }
    }

    /// The person, trimmed. nil = none.
    private func person(_ f: FollowUp) -> String? {
        let p = (f.person ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return p.isEmpty ? nil : p
    }

    /// Can be confirmed: a to-do always, the others once they have a person.
    private func ready(_ f: FollowUp) -> Bool { f.type == .action || person(f) != nil }

    private func destination(_ f: FollowUp) -> String {
        switch f.type {
        case .action: "Add it to your Wisp reminders, and take it off this list"
        case .oneonone: "Add it to \(person(f) ?? "")'s note in Wisp, under Next 1:1, and take it off this list"
        case .note: "Add it to \(person(f) ?? "")'s note in Wisp, under Notes with the meeting's date, and take it off this list"
        }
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

    /// Sends the follow-ups to Wisp, then takes them off the list: to-dos to the reminders, 1:1 points
    /// and notes to the people's notes. What Wisp cannot get stays.
    private func confirm(_ g: FollowUpGroup, _ ids: [UUID], vault: URL?) {
        guard let vault else { return }
        let picked = g.items.filter { ids.contains($0.id) && ready($0) }
        let actions = picked.filter { $0.type == .action }
        let notes = picked.filter { $0.type != .action }
        var sent: [FollowUp] = [], problems: [String] = []
        if !actions.isEmpty {
            let reminders = actions.map {
                wispReminder($0, due: dayString(dueDay($0)), meeting: g.title, start: g.start, notes: g.notes, vault: vault)
            }
            do { try dropInWispInbox(reminders, vault: vault); sent += actions } catch { problems.append(error.localizedDescription) }
        }
        if !notes.isEmpty {
            let items = notes.map {
                wispOneOnOne($0, person: person($0) ?? "", meeting: g.title, start: g.start, notes: g.notes, vault: vault)
            }
            do { try dropInWispPeopleInbox(items, vault: vault); sent += notes } catch { problems.append(error.localizedDescription) }
        }
        a.followUpProblem = problems.isEmpty ? nil : "Could not hand the follow-ups to Wisp: " + problems.joined(separator: "; ")
        guard !sent.isEmpty else { return }
        r.addLog("[\(g.title)] To Wisp: " + sent.map { f in
            f.type == .action ? f.text : "\(f.type.label) with \(person(f) ?? ""): \(f.text)"
        }.joined(separator: "; ") + "\n")
        remove(g, sent.map(\.id))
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
