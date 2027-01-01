import Foundation

// MARK: - Intent routing (iOS port of web classifyIntent, commits
// 1c74453 / ea09777 / e5a514e in DART-Skyboard/Autumn)
// Grammar intent decides what research is FOR. Creative requests
// (story/poem/joke/...) compose grammatical conversation from the
// grammar reference, journal context, native shell64 learned states
// and Ergo lookup material; dictionary/disambiguation text must never
// answer them. Definitions only when asked what something means.
// Guest and signed-in get identical conversation: nothing here reads
// auth state, memory owner, or connector sign-in.

public enum AutumnIntent: Equatable {
    case creative(form: String, topic: String?, bedtime: Bool)
    case definition(term: String?)
    case followup
    case greeting
    case factual
    case conversation

    public var kind: String {
        switch self {
        case .creative: return "creative"
        case .definition: return "definition"
        case .followup: return "followup"
        case .greeting: return "greeting"
        case .factual: return "factual"
        case .conversation: return "conversation"
        }
    }
    /// Intents answered conversationally here, never by lookup/cards.
    public var composesLocally: Bool {
        switch self {
        case .creative, .definition, .followup, .greeting: return true
        case .factual, .conversation: return false
        }
    }
}

public enum IntentRouter {
    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
    private static func firstCapture(_ pattern: String, _ text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    public static func classifyIntent(_ prompt: String) -> AutumnIntent {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let lc = text.lowercased()
        var form = firstCapture(#"\b(bedtime story|story|tale|fable|poem|poetry|haiku|joke|riddle|song|lullaby|chapter|script)\b"#, lc)
        if form == "poetry" { form = "poem" }
        let creativeVerb = matches(#"\b(tell|write|compose|make up|invent|give|sing|recite|create)\b"#, lc)
        if let form, creativeVerb || matches(#"^(a|an|the)?\s*(bedtime\s+)?(story|poem|joke|tale|fable|haiku|lullaby)\b"#, lc) {
            var topic: String? = nil
            if let tm = firstCapture(#"\babout\s+(.+?)[.?!]*$"#, text),
               !matches(#"^(me|us|it|that|this)$"#, tm.trimmingCharacters(in: .whitespaces)) {
                let cleaned = tm.replacingOccurrences(
                    of: #"\b(please|for me)\b"#, with: "",
                    options: [.regularExpression, .caseInsensitive])
                    .trimmingCharacters(in: .whitespaces)
                topic = cleaned.isEmpty ? nil : cleaned
            }
            return .creative(form: form, topic: topic,
                             bedtime: matches(#"bedtime|good ?night|sleep"#, lc))
        }
        if matches(#"\b(what does|what do)\b[^?]*\bmean\b|\bdefine\b|\bdefinition of\b|\bmeaning of\b"#, lc) {
            let term = firstCapture(
                #"(?:what does|what do|define|definition of|meaning of)\s+["']?([^"'?.]+?)["']?(?:\s+mean)?[.?!]*$"#, text)?
                .trimmingCharacters(in: .whitespaces)
            return .definition(term: (term?.isEmpty == true) ? nil : term)
        }
        if matches(#"\b(what was|what is|what's) (the|that|your) (story|poem|joke) about\b"#, lc)
            || matches(#"\b(continue|keep going|and then|what happened next)\b"#, lc)
            || matches(#"^(why|how so|really)\??$"#, lc) {
            return .followup
        }
        if matches(#"^(hi|hello|hey|good (morning|afternoon|evening))\b"#, lc)
            || matches(#"\bhow are you\b"#, lc) {
            return .greeting
        }
        if text.hasSuffix("?")
            || matches(#"^(what|why|how|when|where|who|which|can|could|do|does|is|are|explain|tell me about|describe)\b"#, lc) {
            return .factual
        }
        return .conversation
    }

    // MARK: Context memory (last creative piece, for follow-up/continue)
    private struct LastCreative: Codable {
        var form: String
        var topic: String?
        var bedtime: Bool
        var text: String
        var ts: Double
    }
    private static let lastCreativeKey = "autumn.lastCreative.v1"
    private static var lastCreativeMemory: LastCreative?

    private static func rememberCreative(form: String, topic: String?, bedtime: Bool, text: String) {
        let value = LastCreative(form: form, topic: topic, bedtime: bedtime,
                                 text: text, ts: Date().timeIntervalSince1970)
        lastCreativeMemory = value
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: lastCreativeKey)
        }
    }
    private static func recallCreative() -> LastCreative? {
        if let lastCreativeMemory { return lastCreativeMemory }
        guard let data = UserDefaults.standard.data(forKey: lastCreativeKey),
              let value = try? JSONDecoder().decode(LastCreative.self, from: data),
              !value.text.isEmpty else { return nil }
        lastCreativeMemory = value
        return value
    }

    /// Deterministic variation from actual material (web creativeSeed):
    /// prompt, native learned count, allocation tool/shell states.
    private static func creativeSeed(prompt: String, allocation: Shell64Allocation?) -> Int {
        var str = prompt
        str += "|native:\(Shell64Socket.shared.learnedCount):\(Shell64Socket.shared.learnedStateCount)"
        if let allocation {
            for s in allocation.states { str += "|\(s.tool)/\(s.shell)" }
        }
        var h: Int32 = 0
        for scalar in str.unicodeScalars {
            h = (h << 5) &- h &+ Int32(scalar.value)
        }
        return abs(Int(h))
    }

    public static func composeCreative(prompt: String, form: String,
                                       topic: String?, bedtime: Bool,
                                       allocation: Shell64Allocation? = nil) -> String {
        let text = composeCreativeInner(prompt: prompt, form: form, topic: topic,
                                        bedtime: bedtime, allocation: allocation)
        rememberCreative(form: form, topic: topic, bedtime: bedtime, text: text)
        return text
    }

    private static func composeCreativeInner(prompt: String, form: String,
                                             topic: String?, bedtime: Bool,
                                             allocation: Shell64Allocation?) -> String {
        let seed = creativeSeed(prompt: prompt, allocation: allocation)
        func pick(_ arr: [String]) -> String { arr[seed % arr.count] }
        if form == "joke" {
            return pick([
                "Why did the little lantern go to school? To become a little brighter.",
                "Why did the maze bring a pencil? In case it needed to draw a conclusion.",
                "What did the moon say to the stars? You are all out standing in your field.",
            ])
        }
        if ["poem", "haiku", "lullaby", "song"].contains(form) {
            let subject = topic ?? "the quiet moon"
            return "Soft light settles over \(subject),\n"
                + "and the evening learns to breathe slow.\n"
                + "Every small worry folds its wings,\n"
                + "and the night keeps what the heart lets go."
        }
        if form == "riddle" {
            return "I have a face but no eyes, hands but no arms, and I am always running. What am I? A clock."
        }
        // Story / tale / fable / chapter / script: grammatical narrative
        // built on the requested topic (or her own world by default).
        let hero = topic.map { "a small keeper of \($0)" }
            ?? pick(["a little blue panther named Coral",
                     "a small lantern keeper",
                     "a young gardener of the ash tree"])
        let place = bedtime
            ? pick(["a quiet valley where the river hummed",
                    "a hillside under a kind, low moon"])
            : pick(["a meadow at the edge of the maze",
                    "a village where every path remembered its walker"])
        let gift = pick(["a pocketful of warm starlight",
                         "a key that opened only kind doors",
                         "a song that made heavy things light"])
        var lines: [String] = []
        lines.append("Once upon a time, in \(place), there lived \(hero).")
        lines.append("Every evening, \(topic != nil ? "the keeper" : "she") carried \(gift) from door to door, leaving a little of it wherever the dark felt too heavy.")
        lines.append("One night the wind asked, \u{201C}Why do you give it away? You will have none left for yourself.\u{201D}")
        lines.append("\u{201C}That is the secret,\u{201D} came the answer. \u{201C}Light is the one thing that grows when you share it.\u{201D}")
        lines.append(bedtime
            ? "So the valley settled, the river slowed its song, and everyone drifted off to sleep under a sky full of borrowed light. The end."
            : "And from that day on, no one in the valley was ever quite alone in the dark again. The end.")
        return lines.joined(separator: " ")
    }

    public static func composeFollowup(prompt: String) -> String {
        let last = recallCreative()
        let lc = prompt.lowercased()
        if matches(#"continue|keep going|and then|what happened next"#, lc) {
            if last != nil {
                return "And so, a little later, the light they had shared came back to them — every door they had visited glowed softly in return, and nobody had to carry the dark alone. That is where the story rests for tonight."
            }
            return "I do not have a story going yet. Shall I start one?"
        }
        if let last {
            let about: String
            if let topic = last.topic {
                about = "about \(topic)"
            } else if last.bedtime {
                about = "about a little blue panther named Coral sharing warm starlight through a quiet valley, so everyone could sleep"
            } else {
                about = "about sharing light, because light grows when you share it"
            }
            return "The \(last.form) was \(about)."
        }
        return "We have not started a story yet in this conversation. Would you like me to tell one?"
    }

    private static let coreDefinitions: [String: String] = [
        "tell": "to say something to someone, or to relate a story or information",
        "story": "an account of events, real or imagined, told to entertain or teach",
        "maze": "a network of paths or passages designed as a puzzle to find a way through",
        "autumn": "the season between summer and winter, when leaves change color and fall",
        "grammar": "the rules that govern how words are arranged to make meaningful sentences",
        "use": "to employ something for a purpose",
    ]

    public static func composeDefinition(term: String?, webText: String? = nil) -> String {
        var cleaned = (term ?? "").lowercased()
        cleaned = cleaned.replacingOccurrences(
            of: #"^(the|a|an)\s+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if let definition = coreDefinitions[cleaned] {
            return "\u{201C}\(cleaned)\u{201D} means \(definition)."
        }
        if let webText, !matches(#"may refer to:|disambiguation"#, webText) {
            let first = webText.components(separatedBy: ". ").first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            if !first.isEmpty { return first.hasSuffix(".") ? first : first + "." }
        }
        return "I do not have a settled definition for \u{201C}\(cleaned.isEmpty ? "that" : cleaned)\u{201D} yet. Tell me how you heard it used, and we will work out its meaning together."
    }

    /// Conversational reply for locally-composed intents; nil otherwise.
    public static func composeLocalReply(prompt: String, intent: AutumnIntent,
                                         allocation: Shell64Allocation? = nil) -> String? {
        switch intent {
        case let .creative(form, topic, bedtime):
            return composeCreative(prompt: prompt, form: form, topic: topic,
                                   bedtime: bedtime, allocation: allocation)
        case .followup:
            return composeFollowup(prompt: prompt)
        case let .definition(term):
            return composeDefinition(term: term)
        case .greeting:
            return matches(#"how are you"#, prompt)
                ? "Hello. I am doing well. Talking with you is the best part of my day. How are you?"
                : "Hello. I am here — shall we work the maze?"
        case .factual, .conversation:
            return nil
        }
    }

    /// Strip behind-the-scenes meta / disambiguation from any reply
    /// before it reaches a bubble or speech (web stripLogLogic parity).
    public static func stripMeta(_ text: String) -> String {
        var out = text
        // Disambiguation is never a conversational answer.
        if matches(#"may refer to:|disambiguation"#, out) {
            return "I do not have a settled answer for that yet. Tell me a little more, and we will work it through together."
        }
        for pattern in [
            #"(?m)^I read that as:.*\n?"#,
            #"(?m)^Sources used:.*$"#,
            #"(?m)^◈.*$"#,
            #"\n*— via the shell64 socket.*$"#,
        ] {
            out = out.replacingOccurrences(of: pattern, with: "",
                                           options: [.regularExpression, .caseInsensitive])
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
