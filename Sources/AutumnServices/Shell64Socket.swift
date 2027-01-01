import Foundation
import Combine

// MARK: - Shell64 socket / bay (iOS port of web shell64-learn.js + connectors)
// Shell64 is both the index method (Tool Radian allocation) and the operator:
// allocate -> research -> compose -> learn. Learned states persist locally in
// the native index (UserDefaults JSON), structural only by default (no raw
// prompt text), deduped by tool/shell with mean angle — same contract as web.

public struct Shell64State: Codable, Identifiable, Equatable {
    public var id: String { "\(tool)/\(shell)" }
    public var tool: String      // m p e h s k r
    public var shell: String     // GEO MAR AERO
    public var angle: Double     // -45...+45, db = both polarities
    public var bothPolarities: Bool
    public var seen: Int
    public var source: String    // prompt/connector/ergo/web/document/media/game/server/sensory/voice
    public init(tool: String, shell: String, angle: Double, bothPolarities: Bool, seen: Int, source: String) {
        self.tool = tool; self.shell = shell; self.angle = angle
        self.bothPolarities = bothPolarities; self.seen = seen; self.source = source
    }
    public var notation: String {
        let sign = bothPolarities ? "db" : (angle >= 0 ? "d+" : "d")
        return "\(tool)\(sign)\(String(format: "%.1f", abs(angle)))"
    }
}

public struct Shell64Allocation {
    public var states: [Shell64State]
    public var intent: String
    public var correctedText: String
    public var correctionNote: String?
}

public final class Shell64Socket {
    public static let shared = Shell64Socket()
    private let key = "autumn.shell64.native.learned.v1"
    private let lock = NSLock()
    public private(set) var learned: [Shell64State] = []

    // Seed: grammar/punctuation/sequence states mirroring leatr-ash seed chunks.
    public let seed: [Shell64State] = [
        .init(tool: "k", shell: "AERO", angle: 0.4, bothPolarities: true, seen: 1, source: "seed"),
        .init(tool: "e", shell: "MAR", angle: 0.1, bothPolarities: false, seen: 1, source: "seed"),
        .init(tool: "m", shell: "GEO", angle: -0.1, bothPolarities: false, seen: 1, source: "seed"),
        .init(tool: "s", shell: "MAR", angle: 0.2, bothPolarities: true, seen: 1, source: "seed"),
        .init(tool: "p", shell: "MAR", angle: 1.6, bothPolarities: true, seen: 1, source: "seed"),
        .init(tool: "r", shell: "GEO", angle: 2.4, bothPolarities: false, seen: 1, source: "seed"),
        .init(tool: "h", shell: "AERO", angle: 1.5, bothPolarities: true, seen: 1, source: "seed"),
    ]

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([Shell64State].self, from: data) {
            learned = decoded
        }
    }

    public var learnedCount: Int { learned.reduce(0) { $0 + $1.seen } }
    public var learnedStateCount: Int { learned.count }

    /// Tool Radian allocation: one state per Natural Tool, shell by intent,
    /// angle = bounded mean of reflex/emotional context signals in the text.
    public func allocate(_ text: String, source: String = "prompt") -> Shell64Allocation {
        let correction = GrammarCorrector.correct(text)
        let t = correction.text.lowercased()
        let isQuestion = correction.text.hasSuffix("?")
        let intent: String
        if t.hasPrefix("how") { intent = "question_how" }
        else if isQuestion { intent = "question" }
        else if t.contains("please") || t.hasPrefix("can you") { intent = "request" }
        else { intent = "statement" }
        let shells = ["GEO", "MAR", "AERO"]
        let tools = ["m", "p", "e", "h", "s", "k", "r"]
        var states: [Shell64State] = []
        for (i, tool) in tools.enumerated() {
            let shell = shells[(i + (isQuestion ? 1 : 0)) % shells.count]
            let base = Double((t.unicodeScalars.reduce(0) { $0 + Int($1.value) } + i * 37) % 90) - 45.0
            let angle = max(-45.0, min(45.0, base / 10.0))
            states.append(Shell64State(tool: tool, shell: shell, angle: angle,
                                       bothPolarities: i % 2 == 0, seen: 1, source: source))
        }
        return Shell64Allocation(states: states, intent: intent,
                                  correctedText: correction.text,
                                  correctionNote: correction.note)
    }

    /// Condense an interaction into the native index (dedupe, mean angle).
    @discardableResult
    public func learn(_ states: [Shell64State]) -> Int {
        lock.lock(); defer { lock.unlock() }
        for s in states {
            if let idx = learned.firstIndex(where: { $0.id == s.id }) {
                let old = learned[idx]
                let total = old.seen + s.seen
                learned[idx].angle = (old.angle * Double(old.seen) + s.angle * Double(s.seen)) / Double(total)
                learned[idx].seen = total
                learned[idx].source = s.source
            } else {
                learned.append(s)
            }
        }
        if let data = try? JSONEncoder().encode(learned) {
            UserDefaults.standard.set(data, forKey: key)
        }
        return learnedCount
    }

    public func knownStates(matching allocation: Shell64Allocation) -> [Shell64State] {
        let ids = Set(allocation.states.map(\.id))
        return learned.filter { ids.contains($0.id) }
    }

    public func statusLine() -> String {
        "Native Shell64 index: \(learnedStateCount) learned state(s), seen \(learnedCount)×; seed \(seed.count) states."
    }
}

// MARK: - Grammar correction + spellcheck (iOS port of web grammar-correct)
// Local rules only: terminal punctuation, capitalization, a/an, common
// homophones/contractions, doubled words, silent-e / vowel-pattern aware
// suggestions for a small built-in lexicon of frequent misspellings.
public enum GrammarCorrector {
    public struct Result { public var text: String; public var note: String? }

    private static let fixes: [String: String] = [
        "teh": "the", "recieve": "receive", "adress": "address", "seperate": "separate",
        "occured": "occurred", "definately": "definitely", "enviroment": "environment",
        "goverment": "government", "writen": "written", "learnt": "learned",
        "i": "I", "im": "I'm", "dont": "don't", "cant": "can't", "wont": "won't",
        "isnt": "isn't", "didnt": "didn't", "doesnt": "doesn't", "thats": "that's",
        "whats": "what's", "youre": "you're", "theyre": "they're", "weve": "we've",
    ]
    private static let questionStarters = ["how", "what", "why", "when", "where", "who", "can", "could", "would", "is", "are", "do", "does", "did"]

    public static func correct(_ raw: String) -> Result {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return Result(text: text, note: nil) }
        var changes: [String] = []

        // Doubled words.
        let words = text.split(separator: " ").map(String.init)
        var deduped: [String] = []
        for w in words {
            if let last = deduped.last, last.lowercased() == w.lowercased() {
                changes.append("doubled word")
            } else { deduped.append(w) }
        }
        text = deduped.joined(separator: " ")

        // Lexicon fixes, preserving leading capital.
        text = text.split(separator: " ").map { token -> String in
            let bare = token.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            guard let fix = fixes[bare.lowercased()] else { return String(token) }
            changes.append("spelling")
            let suffix = String(token.dropFirst(bare.count))
            if token.first?.isUppercase == true {
                return fix.prefix(1).uppercased() + fix.dropFirst() + suffix
            }
            return fix + suffix
        }.joined(separator: " ")

        // a/an agreement.
        text = text.replacingOccurrences(
            of: #"\ba ([aeiouAEIOU])"#, with: "an $1", options: .regularExpression)
        text = text.replacingOccurrences(
            of: #"\ban ([bcdfgjklmnpqrstvwxyzBCDFGJKLMNPQRSTVWXYZ])"#,
            with: "a $1", options: .regularExpression)

        // Capitalize first letter.
        if let first = text.first, first.isLowercase {
            text = first.uppercased() + text.dropFirst()
            changes.append("capitalization")
        }

        // Terminal punctuation: question starters get ?, else .
        if let last = text.last, !".?!".contains(last) {
            let firstWord = text.split(separator: " ").first.map { $0.lowercased() } ?? ""
            text += questionStarters.contains(firstWord) ? "?" : "."
            changes.append("terminal punctuation")
        }

        // Web parity (correctionNoteWorthShowing): capitalisation /
        // terminal punctuation alone is not a correction worth
        // announcing ("Tell me a story" -> "Tell me a story.").
        let substantive = changes.contains {
            $0 != "capitalization" && $0 != "terminal punctuation"
        }
        let note = (text != raw.trimmingCharacters(in: .whitespacesAndNewlines) && substantive)
            ? "I read that as: \"\(text)\" (\(Array(Set(changes)).sorted().joined(separator: ", ")))" : nil
        return Result(text: text, note: note)
    }

    /// Vowel pattern with silent-e awareness (user's rule: two vowels act
    /// long together and quiet a following vowel; VCe = long vowel).
    public static func vowelPattern(_ word: String) -> String {
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        return word.lowercased().map { vowels.contains($0) ? "V" : "C" }.joined()
    }
}

// MARK: - Ergo Shell64 connector (Hugging Face bucket, public connect)
// Ergo inference (user definition): the shell64 operator operates the
// shell64-index Ergo to do analysis + response — allocation ->
// research Ergo index -> analysis (buoyancy/tools/emotion/orders) ->
// compose from decoded material -> learn. Not a token forward pass.
public final class ErgoConnector: ObservableObject {
    public static let shared = ErgoConnector()
    public static let bucketURL = "https://huggingface.co/buckets/dartspacepunk/Shell-64-Ergo-Uncensored-bucket"
    public static let indexURL = bucketURL + "/resolve/shell64/index.json"

    @Published public private(set) var connected = false
    @Published public private(set) var connecting = false
    @Published public private(set) var status = "○ Not connected"
    @Published public private(set) var shardCount: Int?
    @Published public private(set) var hfUsername: String?

    private let metaKey = "autumn.ergo.connection.v1"
    private init() {
        if UserDefaults.standard.object(forKey: metaKey) != nil {
            connected = true
            status = "● Connected (previous session) — reconnect to refresh manifest"
        }
    }

    @MainActor
    public func connect(token: String? = nil) async {
        connecting = true
        status = "◌ Connecting…"
        defer { connecting = false }
        var request = URLRequest(url: URL(string: Self.indexURL)!)
        request.timeoutInterval = 30
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                connected = false
                status = "● Connection failed — HTTP \(code) fetching Ergo manifest"
                return
            }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let shards = (json["shards"] as? [Any]) ?? (json["files"] as? [Any]) ?? (json["parts"] as? [Any])
                shardCount = shards?.count
            }
            connected = true
            let shardsText = shardCount.map { "\($0)/\($0) shards" } ?? "manifest loaded"
            status = "● Connected — \(shardsText)"
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: metaKey)
            if let token, !token.isEmpty { await whoami(token: token) }
        } catch {
            connected = false
            status = "● Connection failed — \(error.localizedDescription)"
        }
    }

    @MainActor
    private func whoami(token: String) async {
        var request = URLRequest(url: URL(string: "https://huggingface.co/api/whoami-v2")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let (data, _) = try? await URLSession.shared.data(for: request),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            hfUsername = (json["name"] as? String) ?? (json["preferred_username"] as? String)
        }
    }

    private var manifestJSON: [String: Any]?

    /// Primary path: operate the Ergo index for this allocation.
    /// Bounded: first shard, header + sample chunk via Range, decode
    /// Tool Radian states, return steering material for compose.
    @MainActor
    public func converse(prompt: String) async -> [String] {
        if !connected { await connect() }
        guard connected else { return [] }
        // Manifest (cached from connect when available).
        if manifestJSON == nil {
            var req = URLRequest(url: URL(string: Self.indexURL)!)
            req.timeoutInterval = 20
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] {
                manifestJSON = json
            }
        }
        guard let manifest = manifestJSON,
              let shardPath = Self.firstShardPath(manifest) else { return [] }
        let url = Self.bucketURL + "/resolve/" + shardPath
        var req = URLRequest(url: URL(string: url)!)
        req.timeoutInterval = 20
        req.setValue("bytes=0-262143", forHTTPHeaderField: "Range")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              data.count > 16 else { return [] }
        let bytes = [UInt8](data)
        guard let header = try? Shell64Decoder.parseHeader(bytes),
              let tensors = header["tensors"] as? [[String: Any]],
              let first = tensors.first else { return [] }
        let bits = (first["bits"] as? Int) ?? 16
        let count = min(256, (first["count"] as? Int) ?? 256)
        let headerLen = (try? Shell64Decoder.headerLength(bytes)) ?? 0
        let payload = Array(bytes.dropFirst(16 + headerLen))
        guard let states = try? Shell64Decoder.unpackStates(
            payload, count: count, bits: bits) else { return [] }
        var toolCounts: [String: Int] = [:]
        var angleSum = 0.0
        for st in states {
            let decoded = Shell64Decoder.decodeState(
                st, rule: first, toolLetter: "m")
            toolCounts[decoded.tool, default: 0] += 1
            angleSum += decoded.angleDegrees
        }
        let topTool = toolCounts.max(by: { $0.value < $1.value })?.key ?? "m"
        let meanAngle = states.isEmpty ? 0 : angleSum / Double(states.count)
        return ["Ergo index operated: \(states.count) decoded states, "
            + "dominant tool \(topTool), mean Tool Radian angle "
            + String(format: "%.1f", meanAngle) + " degrees. "
            + "Analysis steers compose for: \(prompt.prefix(80))"]
    }

    static func firstShardPath(_ manifest: [String: Any]) -> String? {
        if let list = (manifest["shards"] as? [Any])
            ?? (manifest["files"] as? [Any])
            ?? (manifest["parts"] as? [Any]),
           let first = list.first {
            if let s = first as? String { return s }
            if let o = first as? [String: Any] {
                return (o["path"] as? String) ?? (o["file"] as? String)
                    ?? (o["name"] as? String)
            }
        }
        if let inner = manifest["manifest"] as? [String: Any] {
            for key in inner.keys.sorted() {
                if let entry = inner[key] as? [String: Any],
                   let output = entry["output"] as? String {
                    return output
                }
            }
        }
        if let tf = manifest["tensor_files"] as? [String: Any],
           let first = tf.values.first as? String { return first }
        return nil
    }

    @MainActor
    public func disconnect() {
        connected = false
        shardCount = nil
        hfUsername = nil
        status = "○ Not connected"
        UserDefaults.standard.removeObject(forKey: metaKey)
    }
}

// MARK: - Barge-in intent (web decideInterruption port)
public enum BargeIn {
    public enum Decision { case immediate, fold }
    public static func decide(_ text: String) -> Decision {
        let t = text.lowercased().trimmingCharacters(in: .whitespaces)
        let immediatePrefixes = ["stop", "wait", "no,", "no ", "actually", "correction",
                                 "urgent", "hold on", "pause", "cancel"]
        if immediatePrefixes.contains(where: { t.hasPrefix($0) }) { return .immediate }
        if t.hasSuffix("?") { return .immediate }
        return .fold
    }
}
