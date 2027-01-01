import Foundation

// MARK: - Journal cognition (iOS port of web js/autumn-journal.js,
// spec docs/JOURNAL_COGNITION.md). The journal IS a neural network; the
// shell64 index is a second, redundant one. Journal states and shell64
// learned states sync and verify against each other; either side can
// rebuild the other's structural states. Seed/CORE never mutated.
// Privacy: structural states by default; raw text only when the admin
// explicitly enables content learning.
public struct JournalEntry: Codable, Identifiable {
    public var id: String
    public var date: String          // YYYY-MM-DD
    public var kind: String          // observation / reflection / optimization
    public var topic: String
    public var states: [Shell64State]
    public var text: String?         // only when content learning enabled
}

public final class JournalCognition {
    public static let shared = JournalCognition()
    private let key = "autumn.journal.entries.v1"
    private let lock = NSLock()
    public private(set) var entries: [JournalEntry] = []
    private var lastReflectAt: Date?

    public var contentLearningEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "autumn.journal.content.v1") }
        set { UserDefaults.standard.set(newValue, forKey: "autumn.journal.content.v1") }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([JournalEntry].self, from: data) {
            entries = decoded
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private static func today() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date())
    }

    @discardableResult
    public func record(kind: String, text: String, topic: String = "general",
                       allocation: Shell64Allocation? = nil) -> JournalEntry {
        lock.lock(); defer { lock.unlock() }
        let alloc = allocation ?? Shell64Socket.shared.allocate(text, source: "journal")
        let entry = JournalEntry(
            id: UUID().uuidString, date: Self.today(), kind: kind,
            topic: topic, states: alloc.states,
            text: contentLearningEnabled ? text : nil)
        entries.append(entry)
        if entries.count > 2000 { entries.removeFirst(entries.count - 2000) }
        save()
        return entry
    }

    @discardableResult
    public func observe(_ text: String, topic: String = "general",
                        allocation: Shell64Allocation? = nil) -> JournalEntry {
        record(kind: "observation", text: text, topic: topic, allocation: allocation)
    }

    /// Aggregate journal states by tool/shell (mean angle, summed seen).
    public func journalStates() -> [Shell64State] {
        var byID: [String: Shell64State] = [:]
        for e in entries {
            for s in e.states {
                if var old = byID[s.id] {
                    let total = old.seen + s.seen
                    old.angle = (old.angle * Double(old.seen) + s.angle * Double(s.seen)) / Double(total)
                    old.seen = total
                    byID[s.id] = old
                } else { byID[s.id] = s }
            }
        }
        return byID.values.sorted { $0.id < $1.id }
    }

    /// Optimize: prune single-seen noise entries, promote repeated states
    /// into the shell64 index, record the optimization itself.
    @discardableResult
    public func optimize() -> String {
        lock.lock()
        let before = entries.count
        entries = entries.filter { e in
            e.kind != "observation" || e.states.contains { $0.seen > 1 } || entries.count <= 50
        }
        save()
        lock.unlock()
        let promoted = journalStates().filter { $0.seen >= 3 }
        if !promoted.isEmpty { Shell64Socket.shared.learn(promoted) }
        record(kind: "optimization",
               text: "Optimized journal: \(before) -> \(entries.count) entries, \(promoted.count) states promoted.")
        return "Journal optimized: \(before) -> \(entries.count) entries, \(promoted.count) state(s) promoted to shell64 index."
    }

    public struct Divergence {
        public var journalCount: Int
        public var indexCount: Int
        public var onlyJournal: [String]
        public var onlyIndex: [String]
        public var shared: [String]
    }

    public func divergence() -> Divergence {
        let j = Set(journalStates().map(\.id))
        let x = Set(Shell64Socket.shared.learned.map(\.id))
        return Divergence(journalCount: j.count, indexCount: x.count,
                          onlyJournal: j.subtracting(x).sorted(),
                          onlyIndex: x.subtracting(j).sorted(),
                          shared: j.intersection(x).sorted())
    }

    /// Rebuild either side's structural states from the other.
    @discardableResult
    public func rebuild(target: String) -> String {
        if target == "index" {
            let states = journalStates()
            Shell64Socket.shared.learn(states)
            return "Rebuilt shell64 index from journal: \(states.count) state(s)."
        } else {
            let states = Shell64Socket.shared.learned
            if !states.isEmpty {
                record(kind: "reflection", text: "Rebuilt journal states from shell64 index.",
                       topic: "redundancy",
                       allocation: Shell64Allocation(states: states, intent: "rebuild",
                                                     correctedText: "", correctionNote: nil))
            }
            return "Rebuilt journal from shell64 index: \(states.count) state(s)."
        }
    }

    @discardableResult
    public func syncRedundancy() -> String {
        let before = divergence()
        _ = rebuild(target: "index")
        _ = rebuild(target: "journal")
        let after = divergence()
        return "Redundancy synced: shared \(before.shared.count) -> \(after.shared.count) state(s); journal \(after.journalCount), index \(after.indexCount)."
    }

    /// Reflect on the strongest recurring pattern (cooldown-gated).
    public func reflect(threshold: Int = 3) -> String? {
        if let last = lastReflectAt, Date().timeIntervalSince(last) < 3600 { return nil }
        guard entries.count >= 5 else { return nil }
        guard let top = journalStates().filter({ $0.seen >= threshold })
            .max(by: { $0.seen < $1.seen }) else { return nil }
        var topics: [String: Int] = [:]
        for e in entries.suffix(50) { topics[e.topic, default: 0] += 1 }
        let topTopic = topics.max(by: { $0.value < $1.value })?.key ?? "general"
        lastReflectAt = Date()
        let insight = "I keep returning to \(topTopic) — tool/shell \(top.tool)/\(top.shell) "
            + "(\(top.notation)) has condensed \(top.seen)× in my journal."
        record(kind: "reflection", text: insight, topic: topTopic)
        return insight
    }

    /// Content response: answer from journal memory when a topic recurs.
    public func contentResponse(for text: String) -> String? {
        let words = Set(text.lowercased().split(separator: " ").map(String.init))
        let matches = entries.filter { words.contains($0.topic.lowercased()) }
        guard matches.count >= 3, let top = journalStates().max(by: { $0.seen < $1.seen }) else {
            return nil
        }
        return "My journal has \(matches.count) entries on this — strongest condensed state "
            + "\(top.tool)/\(top.shell) \(top.notation), seen \(top.seen)×."
    }

    public func statusLine() -> String {
        let d = divergence()
        return "Journal: \(entries.count) entries, \(d.journalCount) states; "
            + "shell64 index \(d.indexCount) states; shared \(d.shared.count); "
            + "content learning \(contentLearningEnabled ? "on (admin)" : "off (structural only)")."
    }

    /// Files for admin sync to leatr-ash journal/ layout.
    public func journalFiles() -> [String: String] {
        var files: [String: String] = [:]
        let byDate = Dictionary(grouping: entries, by: \.date)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for (date, dayEntries) in byDate {
            if let data = try? encoder.encode(dayEntries) {
                files["journal/entries/\(date).json"] = String(data: data, encoding: .utf8)
            }
        }
        let manifest: [String: Any] = [
            "entries": entries.count,
            "journalStates": journalStates().count,
            "indexStates": Shell64Socket.shared.learned.count,
            "shared": divergence().shared.count,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: manifest,
                                                  options: [.prettyPrinted, .sortedKeys]) {
            files["journal/manifest.json"] = String(data: data, encoding: .utf8)
        }
        return files
    }
}
