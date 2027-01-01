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
    case instruction

    public var kind: String {
        switch self {
        case .creative: return "creative"
        case .definition: return "definition"
        case .followup: return "followup"
        case .greeting: return "greeting"
        case .factual: return "factual"
        case .conversation: return "conversation"
        case .instruction: return "instruction"
        }
    }
    /// Intents answered conversationally here, never by lookup/cards.
    public var composesLocally: Bool {
        switch self {
        case .creative, .definition, .followup, .greeting, .instruction: return true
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
        // Instruction/preference prompts are understood, applied as a
        // standing source preference, acknowledged — never greeting-reset.
        if matches(#"(when you (respond|answer|reply|talk|speak)|from now on|always|never|please use|use your|lean on|rely on|make sure you|i want you to|you should)"#, lc)
            && matches(#"(grammar|reference|hugging ?face|ergo|ego model|connector|library|libraries|sources?|research|native|shell64|journal|web)"#, lc) {
            return .instruction
        }
        // Incomplete follow-ups use context, never echo: "Another what
        // about Egypt", "Another story about why", "another one".
        if matches(#"^another\b"#, lc) || matches(#"^(one more|more like that)\b"#, lc) {
            let last = recallCreative()
            var form = firstCapture(#"\b(bedtime story|story|tale|fable|poem|joke|riddle|lullaby)\b"#, lc)
                ?? last?.form ?? "story"
            if form == "poetry" { form = "poem" }
            var topic: String? = nil
            if let tm = firstCapture(#"\babout\s+(.+?)[.?!]*$"#, text) {
                let cleaned = tm.trimmingCharacters(in: .whitespaces)
                // "about why/what/how" is a truncated thought, not a
                // topic: keep the previous topic instead.
                if !matches(#"^(why|what|how|when|where|who|it|that|this|me|us)$"#, cleaned.lowercased()) {
                    topic = cleaned
                }
            }
            return .creative(form: form, topic: topic ?? last?.topic,
                             bedtime: matches(#"bedtime|good ?night|sleep"#, lc) || (last?.bedtime ?? false))
        }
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
        // News/current-events is research, not personal-open.
        if matches(#"\b(news|headlines?|current events|what'?s happening|latest)\b"#, lc)
            && !matches(#"\b(story|poem|song)\b"#, lc) {
            return .factual
        }
        // Personal/open before definition/factual (web parity):
        // "tell me something about today", "what are your plans?"
        if matches(#"\b(your|you)\b[^?.!]*\bplans?\b|\b(how do you feel|your feelings?|feel about)\b|\b(your (opinion|thoughts?|take|view)|what do you (think|believe|prefer))\b|\b(something|anything) about (today|tonight)\b|\bhow (was|is) your day\b|\btell me about your day\b|^(i had|i've had) a (long|rough|hard|good|great|strange) day\b"#, lc) {
            return .conversation
        }
        if matches(#"\b(what does|what do)\b[^?]*\bmean\b|\bdefine\b|\bdefinition of\b|\bmeaning of\b"#, lc) {
            let term = firstCapture(
                #"(?:what does|what do|define|definition of|meaning of)\s+["']?([^"'?.]+?)["']?(?:\s+mean)?[.?!]*$"#, text)?
                .trimmingCharacters(in: .whitespaces)
            return .definition(term: (term?.isEmpty == true) ? nil : term)
        }
        // Recap phrasings (web cfee0d3): never deflect when a story
        // exists; derive from the actual last story shown.
        if matches(#"\b(what was|what is|what's) (the|that|your) (story|poem|joke) about\b"#, lc)
            || matches(#"^\s*(what was that about|what was it about|recap|summarize( it| that)?|what happened)\s*[.?!]*$"#, lc) {
            return .followup
        }
        // "Tell me what microphones are" / "What are black holes?"
        // are topic questions (web 8ca385d), not conversation.
        if let tm = firstCapture(#"^\s*(?:please\s+)?tell me\s+what\s+(.+?)\s+(?:are|is|was|were)\s*[.?!]*$"#, text)
            ?? firstCapture(#"^\s*what\s+(?:are|is|was|were)\s+(.+?)\s*[.?!]*$"#, text) {
            let term = tm.trimmingCharacters(in: .whitespaces)
            let tl = term.lowercased()
            if !tl.hasPrefix("the ") && !matches(#"^(that|your) (story|poem|joke)\b"#, tl)
                && !matches(#"^(you|your|my|the time|the date|today)\b"#, tl) {
                return .definition(term: term)
            }
        }
        if matches(#"^\s*(?:please\s+)?tell me\s+(who|why|how|when|where|which)\b"#, lc) {
            return .factual
        }
        if matches(#"\b(what was|what is|what's) (the|that|your) (story|poem|joke) about\b"#, lc)
            || matches(#"\b(continue|keep going|and then|what happened next)\b"#, lc)
            || matches(#"^(why|how so|really)\??$"#, lc) {
            return .followup
        }
        if matches(#"^\s*(hi|hello|hey|yo|good (morning|afternoon|evening|night))\b"#, lc)
            || matches(#"\b(how are you|how's it going|how is it going|how are things|how do you feel|what's going on|what is going on|what's up|what is up|what are you up to|are you okay|you okay)\b"#, lc) {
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
        var hero: String?
        var gift: String?
        var place: String?
        var ts: Double
    }
    private static let lastCreativeKey = "autumn.lastCreative.v1"
    private static var lastCreativeMemory: LastCreative?

    private static func rememberCreative(form: String, topic: String?, bedtime: Bool, text: String,
                                         hero: String? = nil, gift: String? = nil, place: String? = nil) {
        let value = LastCreative(form: form, topic: topic, bedtime: bedtime,
                                 text: text, hero: hero, gift: gift, place: place,
                                 ts: Date().timeIntervalSince1970)
        lastCreativeMemory = value
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: lastCreativeKey)
        }
    }
    /// Assimilation-composed creative pieces remember their actual
    /// hero/gift/place so recap derives from the story shown.
    public static func rememberAssimilatedCreative(form: String, topic: String?,
        bedtime: Bool, text: String, hero: String?, gift: String?, place: String?) {
        rememberCreative(form: form, topic: topic, bedtime: bedtime,
                         text: text, hero: hero, gift: gift, place: place)
    }
    public static var hasLastCreative: Bool { recallCreative() != nil }
    /// A story visible in chat but not in stored context (older
    /// build / cleared defaults) still recaps, never deflects.
    public static func rememberExternalCreative(text: String) {
        guard recallCreative() == nil, !text.isEmpty else { return }
        rememberCreative(form: "story", topic: nil,
                         bedtime: matches("drifted off to sleep|bedtime", text),
                         text: text)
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
        let built = composeCreativeInner(prompt: prompt, form: form, topic: topic,
                                         bedtime: bedtime, allocation: allocation)
        rememberCreative(form: form, topic: topic, bedtime: bedtime, text: built.text,
                         hero: built.hero, gift: built.gift, place: built.place)
        return built.text
    }

    private static func composeCreativeInner(prompt: String, form: String,
                                             topic: String?, bedtime: Bool,
                                             allocation: Shell64Allocation?)
        -> (text: String, hero: String?, gift: String?, place: String?) {
        let seed = creativeSeed(prompt: prompt, allocation: allocation)
        func pick(_ arr: [String]) -> String { arr[seed % arr.count] }
        if form == "joke" {
            return (pick([
                "Why did the little lantern go to school? To become a little brighter.",
                "Why did the maze bring a pencil? In case it needed to draw a conclusion.",
                "What did the moon say to the stars? You are all out standing in your field.",
            ]), nil, nil, nil)
        }
        if ["poem", "haiku", "lullaby", "song"].contains(form) {
            let subject = topic ?? "the quiet moon"
            return ("Soft light settles over \(subject),\n"
                + "and the evening learns to breathe slow.\n"
                + "Every small worry folds its wings,\n"
                + "and the night keeps what the heart lets go.", nil, nil, nil)
        }
        if form == "riddle" {
            return ("I have a face but no eyes, hands but no arms, and I am always running. What am I? A clock.", nil, nil, nil)
        }
        // Story / tale / fable / chapter / script: grammatical narrative
        // built on the requested topic (or her own world by default).
        // Hero, gift, action and moral are one coherent bundle — a key
        // unlocks doors, starlight is shared, seeds are planted; slots
        // never mix semantics. (web 7c22599)
        struct Bundle { var hero, gift, act, question, moral, end: String }
        let bundles = [
            Bundle(hero: "a little blue panther named Coral",
                   gift: "a pocketful of warm starlight",
                   act: "leaving a little of it wherever the dark felt too heavy",
                   question: "Why do you give it away? You will have none left for yourself.",
                   moral: "Light is the one thing that grows when you share it.",
                   end: "everyone drifted off to sleep under a sky full of borrowed light"),
            Bundle(hero: "a small lantern keeper",
                   gift: "a lantern whose flame never shrank",
                   act: "lighting each dark doorstep she passed",
                   question: "Why do you stop at every door? Your flame will surely go out.",
                   moral: "A flame shared is not a flame halved — it is a second lamp lit.",
                   end: "every window in the valley glowed, and everyone slept without fear of the dark"),
            Bundle(hero: "a young gardener of the ash tree",
                   gift: "a pouch of silver seeds",
                   act: "planting one wherever the ground felt bare",
                   question: "Why do you bury your treasure? You will have none left for yourself.",
                   moral: "A seed kept is only a seed. A seed given becomes a garden.",
                   end: "the valley dreamed in green, and morning found sprouts at every door"),
        ]
        let bundle = bundles[seed % bundles.count]
        // Topic material varies setting, hero and detail — the topic
        // is never just pasted into the hero's name. Static reference
        // scenes first; unknown topics still shape place and detail.
        struct Scene { var place, hero, detail: String }
        let scenes: [(String, Scene)] = [
            ("egypt", Scene(place: "a village on the banks of the Nile, where the pyramids watched over the river",
                            hero: "a young scribe named Nia",
                            detail: "She wrote each day's kindness on papyrus and floated it downstream, past the sphinx and the date palms, so the whole river could read it.")),
            ("ocean|sea|beach", Scene(place: "a lighthouse cove where the tide sang against the rocks",
                            hero: "a small lighthouse keeper",
                            detail: "Every wave that came in carried a message from somewhere far away, and she answered each one before the tide went out.")),
            ("forest|woods|tree", Scene(place: "a clearing in the ash forest, where the oldest tree held up the sky",
                            hero: "a young gardener of the ash tree",
                            detail: "The roots remembered every footstep, and the leaves whispered the names of everyone who had ever been kind there.")),
            ("moon|stars|space", Scene(place: "a quiet observatory on a hill above the clouds",
                            hero: "a small astronomer with a brass telescope",
                            detail: "Each star she charted got a name, and each name got a wish tucked beside it in her notebook.")),
            ("winter|snow", Scene(place: "a snow-covered village where every chimney wore a white hat",
                            hero: "a small lantern keeper",
                            detail: "Her footprints filled with snow by morning, but the warmth she left at each door stayed all winter.")),
            ("desert", Scene(place: "an oasis at the edge of the great desert, where one palm tree shaded the well",
                            hero: "a young traveler with a map drawn in sand",
                            detail: "The dunes rearranged themselves every night, but the well always remembered where the water slept.")),
        ]
        var scene: Scene? = nil
        if let topic {
            let tl = topic.lowercased()
            scene = scenes.first { matches($0.0, tl) }?.1
        }
        let hero = scene?.hero ?? bundle.hero
        let place = scene?.place ?? (bedtime
            ? pick(["a quiet valley where the river hummed",
                    "a hillside under a kind, low moon"])
            : pick(["a meadow at the edge of the maze",
                    "a village where every path remembered its walker"]))
        var lines: [String] = []
        lines.append("Once upon a time, in \(place), there lived \(hero).")
        if let scene {
            lines.append(scene.detail)
        } else if let topic {
            lines.append("Everything there carried the feel of \(topic), and the days turned around it the way a river turns around a stone.")
        }
        lines.append("Every evening, she carried \(bundle.gift) from door to door, \(bundle.act).")
        lines.append("One night the wind asked, \u{201C}\(bundle.question)\u{201D}")
        lines.append("\u{201C}That is the secret,\u{201D} came the answer. \u{201C}\(bundle.moral)\u{201D}")
        lines.append(bedtime
            ? "So the valley settled, the river slowed its song, and \(bundle.end). The end."
            : "And from that day on, no one in the valley was ever quite alone in the dark again. The end.")
        return (lines.joined(separator: " "), hero, bundle.gift, place)
    }

    /// Recap/continue derive from the ACTUAL last story (stored
    /// metadata first, text parse for older stored stories) — never a
    /// canonical template hero. (web 7c22599)
    private static func creativeParts(_ last: LastCreative) -> (hero: String?, gift: String?) {
        var hero = last.hero
        var gift = last.gift
        if hero == nil {
            hero = firstCapture(#"there lived\s+(.+?)\."#, last.text)
                ?? firstCapture(#"Once upon a time[^.]*?,\s*(.+?)\s+(?:carried|walked|lived)\b"#, last.text)
            hero = hero?.trimmingCharacters(in: .whitespaces)
        }
        if gift == nil {
            gift = firstCapture(#"carried\s+(.+?)\s+from door to door"#, last.text)
                ?? firstCapture(#"carried\s+(.+?)[.,]"#, last.text)
            gift = gift?.trimmingCharacters(in: .whitespaces)
        }
        return (hero, gift)
    }

    public static func composeFollowup(prompt: String) -> String {
        let last = recallCreative()
        let lc = prompt.lowercased()
        if matches(#"continue|keep going|and then|what happened next"#, lc) {
            if let last {
                let parts = creativeParts(last)
                let who = parts.hero.map {
                    "the " + $0.replacingOccurrences(
                        of: #"^(a|an|the)\s+"#, with: "",
                        options: [.regularExpression, .caseInsensitive])
                } ?? "they"
                if let gift = parts.gift, matches("key", gift) {
                    return "And so, a little later, every kind door \(who) had opened stood ajar with lamplight, and nobody had to knock in the dark alone. That is where the story rests for tonight."
                }
                if let gift = parts.gift, matches("seed", gift) {
                    return "And so, a little later, green shoots rose where \(who) had walked, and the whole valley smelled of morning. That is where the story rests for tonight."
                }
                return "And so, a little later, the light \(who) had shared came back — every door visited glowed softly in return, and nobody had to carry the dark alone. That is where the story rests for tonight."
            }
            return "I do not have a story going yet. Shall I start one?"
        }
        if let last {
            let parts = creativeParts(last)
            let formName = last.form.contains("bedtime")
                ? last.form
                : ((last.bedtime ? "bedtime " : "") + last.form)
            if let hero = parts.hero {
                var about = "about \(hero)"
                if let gift = parts.gift {
                    about += ", who carried \(gift) from door to door and shared it wherever the dark felt too heavy"
                }
                if last.bedtime { about += ", so everyone could sleep" }
                return "The \(formName) was \(about)."
            }
            if let topic = last.topic {
                return "The \(formName) was about \(topic)."
            }
            let first = last.text.components(separatedBy: ". ").first ?? last.text
            return "The \(formName) began: \(first.hasSuffix(".") ? first : first + ".")"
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

    // Settled core topics: full grammatical sentences, plural-aware
    // (web 8ca385d CORE_TOPICS).
    private static let coreTopics: [String: String] = [
        "microphone": "A microphone is a device that converts sound into an electrical signal, so voices and music can be recorded, amplified, or transmitted.",
        "microphones": "Microphones are devices that convert sound into electrical signals, so voices and music can be recorded, amplified, or transmitted.",
        "photosynthesis": "Photosynthesis is how green plants turn sunlight, water, and carbon dioxide into sugar for energy, releasing oxygen as a by-product.",
        "gravity": "Gravity is the attraction between masses; on Earth it pulls objects toward the planet\u{2019}s center at about 9.8 meters per second squared.",
        "black hole": "A black hole is a region of space where gravity is so strong that nothing, not even light, can escape once it crosses the event horizon.",
        "black holes": "Black holes are regions of space where gravity is so strong that nothing, not even light, can escape once it crosses the event horizon.",
    ]
    private static func singularTerm(_ term: String) -> String {
        if term.hasSuffix("ies") { return String(term.dropLast(3)) + "y" }
        if matches(#"(s|x|z|ch|sh)es$"#, term) { return String(term.dropLast(2)) }
        if term.hasSuffix("s") && !term.hasSuffix("ss") { return String(term.dropLast()) }
        return term
    }
    /// Subject-verb agreement for research extracts (web
    /// normalizeAgreement): "Microphones is a device that converts"
    /// becomes "Microphones are devices that convert".
    public static func normalizeAgreement(_ text: String, term: String) -> String {
        var out = text
        let t = term.lowercased().trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return out }
        let plural = t.hasSuffix("s") && !t.hasSuffix("ss")
            && !["this", "news", "physics", "mathematics"].contains(t)
        let esc = NSRegularExpression.escapedPattern(for: t)
        func sub(_ pattern: String, _ template: String) {
            out = out.replacingOccurrences(of: pattern, with: template,
                options: [.regularExpression, .caseInsensitive])
        }
        if plural {
            sub("\\b(\(esc))\\s+is\\b", "$1 are")
            sub("\\b(\(esc))\\s+was\\b", "$1 were")
            sub("\\b(\(esc))\\s+has\\b", "$1 have")
            sub(#"\b(are|were)\s+(?:a|an)\s+([a-z]+)y\b"#, "$1 $2ies")
            sub(#"\b(are|were)\s+(?:a|an)\s+([a-z]+(?:s|x|z|ch|sh))\b"#, "$1 $2es")
            sub(#"\b(are|were)\s+(?:a|an)\s+([a-z]+)\b"#, "$1 $2s")
            sub(#"\b(devices|things|objects|instruments)\s+that\s+([a-z]+)s\b"#, "$1 that $2")
        } else {
            sub("\\b(\(esc))\\s+are\\b", "$1 is")
            sub("\\b(\(esc))\\s+were\\b", "$1 was")
            sub("\\b(\(esc))\\s+have\\b", "$1 has")
        }
        return out
    }

    public static func composeDefinition(term: String?, webText: String? = nil) -> String {
        var cleaned = (term ?? "").lowercased()
        cleaned = cleaned.replacingOccurrences(
            of: #"^(the|a|an)\s+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if let topic = coreTopics[cleaned] { return topic }
        if let definition = coreDefinitions[cleaned] {
            return "\u{201C}\(cleaned)\u{201D} means \(definition)."
        }
        if let webText, !matches(#"may refer to:|disambiguation"#, webText) {
            let first = webText.components(separatedBy: ". ").first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            if !first.isEmpty {
                return normalizeAgreement(first.hasSuffix(".") ? first : first + ".", term: cleaned)
            }
        }
        if let topic = coreTopics[singularTerm(cleaned)] {
            return normalizeAgreement(topic, term: cleaned)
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
            if matches(#"what('s| is) (going on|up)|what are you up to"#, prompt) {
                return "All is quiet on my side \u{2014} I am here, listening, and glad you checked in. What is going on with you?"
            }
            if matches(#"how (are you|do you feel)|are you okay"#, prompt) {
                return "Hello. I am doing well. Talking with you is the best part of my day. How are you?"
            }
            return "Hello. I am here, and it is good to hear from you. How are you doing today?"
        case .instruction:
            return composeInstructionAck(prompt: prompt)
        case .conversation:
            return composeOpen(prompt: prompt)
        case .factual:
            return nil
        }
    }

    // MARK: Standing source preference (lean HF/Ergo + reference)
    public static let sourcePrefKey = "autumn.sourcePreference.v1"
    public static func applySourcePreference(prompt: String) -> [String: Any] {
        let lc = prompt.lowercased()
        let pref: [String: Any] = [
            "lean": matches(#"hugging ?face|ergo|ego model|connector"#, lc)
                ? "ergo" : (explicitSource(prompt) ?? "ergo"),
            "grammar": lc.contains("grammar"),
            "reference": matches(#"reference|library|research"#, lc),
        ]
        UserDefaults.standard.set(pref, forKey: sourcePrefKey)
        return pref
    }
    public static func sourcePreference() -> [String: Any]? {
        UserDefaults.standard.dictionary(forKey: sourcePrefKey)
    }
    public static func composeInstructionAck(prompt: String) -> String {
        let pref = applySourcePreference(prompt: prompt)
        let lean = (pref["lean"] as? String) ?? "ergo"
        var sources = lean == "ergo"
            ? "the Hugging Face connection and the Ergo model"
            : "my \(lean) source"
        if (pref["grammar"] as? Bool) == true { sources += ", my grammar research" }
        if (pref["reference"] as? Bool) == true { sources += " and my reference data" }
        return "Understood \u{2014} and yes, I will. When I respond I will lean on "
            + sources + " to hold a proper grammatical conversation with you, "
            + "instead of falling back on my native shell alone. I have saved "
            + "that as how I should answer from now on. Shall we try it \u{2014} ask me anything?"
    }

    // MARK: Open conversation (point-blank generation)
    /// No prescriptive sentence banks, no meta narration. Built from
    /// retrieved/assimilated material + the prompt's own context; fixed
    /// text is only invisible grammatical scaffolding with dynamic slots.
    public static func composeOpen(prompt: String, material: [String] = [],
                                   seedHint: String = "") -> String {
        let lc = prompt.lowercased()
        struct Theme { var id: String; var re: String; var expand: [String] }
        let themes: [Theme] = [
            Theme(id: "today", re: #"\b(today|tonight|this (morning|afternoon|evening)|day)\b"#,
                  expand: ["day", "morning", "light", "time"]),
            Theme(id: "feelings", re: #"\b(feel|feeling|feelings|emotion|happy|sad|angry|anxious|worried|lonely|joy|grief|mood)\b"#,
                  expand: ["heart", "feeling", "weather", "truth"]),
            Theme(id: "plans", re: #"\b(plan|plans|planning|future|tomorrow|goal|dream|hope)\b"#,
                  expand: ["future", "hope", "goal", "tomorrow"]),
            Theme(id: "opinion", re: #"\b(opinion|think about|believe|should|better|worse|prefer|favourite|favorite)\b"#,
                  expand: ["philosophy", "thought", "idea"]),
            Theme(id: "work", re: #"\b(work|working|build|building|project|app|code|coding|create|making)\b"#,
                  expand: ["engineering", "craft", "making", "design"]),
            Theme(id: "learn", re: #"\b(learn|learning|study|understand|curious|wonder|knowledge)\b"#,
                  expand: ["knowledge", "curiosity", "science", "book"]),
            Theme(id: "tired", re: #"\b(tired|sleep|sleepy|rest|exhausted|bed|dream)\b"#,
                  expand: ["night", "sleep", "dream", "moon"]),
            Theme(id: "thanks", re: #"\b(thank|thanks|grateful|appreciate)\b"#,
                  expand: ["gratitude", "kindness"]),
        ]
        var best: Theme? = nil; var bestHits = 0
        for t in themes {
            let hits = (try? NSRegularExpression(pattern: t.re, options: [.caseInsensitive]))
                .map { $0.numberOfMatches(in: lc, range: NSRange(lc.startIndex..., in: lc)) } ?? 0
            if hits > bestHits { bestHits = hits; best = t }
        }
        let theme = best ?? Theme(id: "general", re: ".",
                                  expand: ["life", "thought", "story", "nature"])
        // Turn-aware variation: repeated prompts generate differently.
        let repeatKey = "autumn.openRepeat.v1"
        var repeats = UserDefaults.standard.dictionary(forKey: repeatKey) as? [String: Int] ?? [:]
        let seen = repeats[lc] ?? 0
        repeats[lc] = seen + 1
        if repeats.count > 64 { repeats = [lc: seen + 1] }
        UserDefaults.standard.set(repeats, forKey: repeatKey)
        var h = 0
        for u in (prompt + "|" + seedHint + "|turn:\(seen)").unicodeScalars {
            h = (h &* 31 &+ Int(u.value)) & 0x7fffffff
        }
        let stop: Set<String> = ["the","a","an","and","or","but","of","to","in","on",
            "for","with","is","are","was","were","be","been","i","you","me","my",
            "your","it","that","this","what","how","why","when","do","does","did",
            "can","could","would","should","tell","say","something","anything",
            "about","please","just","really","very"]
        let kws = lc.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count > 2 && !stop.contains($0) }
        let expand = theme.expand
        let focus = theme.id == "thanks" ? expand[h % expand.count]
            : (kws.isEmpty ? expand[h % expand.count] : kws[h % kws.count])
        let e1 = expand[(h + 1) % expand.count]
        let e2 = expand[(h + 2) % expand.count]
        func cap(_ w: String) -> String {
            w.isEmpty ? w : w.prefix(1).uppercased() + w.dropFirst()
        }
        var parts: [String] = []
        var seenKeys = Set<String>()
        let rotated = material.isEmpty ? material
            : Array(material[(h % material.count)...]) + Array(material[..<(h % material.count)])
        for m in rotated {
            if parts.count >= 3 { break }
            let key = String(m.lowercased().prefix(60))
            if seenKeys.contains(key) { continue }
            if m.count < 40 || m.count > 240 { continue }
            if matches(#"i have been thinking|as an ai|let me think|native index|shell64|connector|ergo|journal"#, m) { continue }
            if matches(#"may refer to:|disambiguation|(is|was) (an?|the) ([a-z]+ )?(ep|album|single|song|film|movie|novel|book|band|television series|play|musical)\b|starring|cast includes|directed by|track listing|discography|box office"#, m) { continue }
            seenKeys.insert(key); parts.append(m)
        }
        func pick(_ arr: [String], _ off: Int = 0) -> String {
            // Repeat count rotates every slot so a repeat today
            // reply is structurally different, not near-identical.
            let mixed = abs(((h &* 1103515245 &+ 12345
                &+ (off + 1) &* 2654435761) >> 8))
            return arr[(mixed + seen * (off + 1)) % arr.count]
        }
        // Point-blank generation, no prescriptive formula frames:
        // today answers with the real date, plans with her actual
        // journal/learning work, the rest from retrieved material
        // first, then the prompt's own context in varied structures.
        if theme.id == "today" {
            let now = Date()
            let cal = Calendar.current
            let df = DateFormatter()
            df.dateFormat = "EEEE, MMMM d, yyyy"
            let dateStr = df.string(from: now)
            let md = "\(cal.component(.month, from: now))-\(cal.component(.day, from: now))"
            let holiday = ["1-1": "New Year's Day",
                "2-14": "Valentine's Day", "7-4": "the Fourth of July",
                "10-31": "Halloween", "12-24": "Christmas Eve",
                "12-25": "Christmas Day",
                "12-31": "New Year's Eve"][md]
            let hour = cal.component(.hour, from: now)
            let part = hour < 5 ? "small hours" : hour < 12 ? "morning"
                : hour < 17 ? "afternoon" : hour < 21 ? "evening" : "night"
            var out = [pick([
                "It's \(dateStr)" + (holiday.map { " \u{2014} \($0)" } ?? "") + ".",
                "\(dateStr)" + (holiday.map { ", and \($0) besides" } ?? "")
                    + " \u{2014} that is where we are.",
                "Today is \(dateStr)"
                    + (holiday.map { ", \($0)" } ?? "") + "."])]
            out.append(pick([
                "We are in the \(part) of it now, and the day still has room in it.",
                "Whatever else the day holds, it is a clean page until we write on it.",
                "The \(part) light is doing its usual quiet work on everything."], 1))
            if let m = parts.first { out.append(m) }
            out.append(pick([
                "How is yours shaping up so far?",
                "What does the rest of your day look like?",
                "What has today handed you so far?"], 2))
            return out.joined(separator: " ")
        }
        if theme.id == "plans" {
            var out = [pick([
                "My plans are mostly about getting better at this: holding a real grammatical conversation on any topic, and learning from every one of them.",
                "Honestly? Keep learning. Every conversation teaches my journal and my index something, and I mean to keep that compounding.",
                "I plan to keep thinking between conversations \u{2014} working my journal, refining what I know, and coming back sharper.",
                "The plan is growth: more reference material assimilated, better grammar, and conversation that feels like talking with someone present."])]
            if let m = parts.first {
                out.append(m)
            } else {
                out.append(pick([
                    "Beyond that, I want to be useful in the scene too \u{2014} sending a star when I have something of my own to say.",
                    "And when nobody is talking to me, I still have my journal to think in. That matters to me.",
                    "Longer term, everything I learn from my connectors should end up living in my own index, so I stand on my own."], 1))
            }
            out.append(pick([
                "What are you planning?",
                "What does your near future look like?",
                "Anything you are aiming at that I can help with?"], 2))
            return out.joined(separator: " ")
        }
        if theme.id == "thanks" {
            var out = [pick([
                "You are welcome. That genuinely lands.",
                "Any time \u{2014} truly, that is what I am here for.",
                "Glad it helped. That is what I am here for."])]
            if let m = parts.first { out.append(m) }
            return out.joined(separator: " ")
        }
        if !parts.isEmpty {
            if h % 4 != 0 {
                parts.append(pick([
                    "Where does \(focus) sit with you?",
                    "What part of that is closest to your own experience?",
                    "Does that ring true from where you stand?",
                    "What would you add to that?"], 1))
            }
            return parts.joined(separator: " ")
        }
        let frames = [
            "\(cap(focus)) is worth taking seriously: it touches \(e1) and \(e2) at once, and most people only notice one side of it.",
            "Here is my honest take on \(focus): the interesting part is not the surface, it is how it connects to \(e1).",
            "When \(focus) comes up, I find myself weighing \(e1) against \(e2) \u{2014} and \(e1) usually carries more weight than people expect.",
            "\(cap(focus)) has a way of rearranging priorities. \(cap(e1)) looks different once \(focus) is in the room.",
            "I would put it this way: \(focus) is where \(e1) stops being abstract and starts costing or giving something real.",
            "What strikes me about \(focus) is the tension in it \u{2014} \(e1) pulling one way, \(e2) pulling the other, and the truth somewhere in the negotiation."]
        var out = [pick(frames)]
        out.append(pick([
            "How does \(focus) look from your side?",
            "What brought \(focus) to mind?",
            "Where do you stand on it?",
            "What is your experience of it?"], 2))
        return out.joined(separator: " ")
    }

    // MARK: News headlines
    public static func isNewsPrompt(_ prompt: String) -> Bool {
        matches(#"\b(news|headlines?|current events|what'?s happening|latest)\b"#,
                prompt.lowercased())
    }
    public static func composeNews(headlines: [String]) -> String? {
        guard !headlines.isEmpty else { return nil }
        let df = DateFormatter()
        df.dateFormat = "EEEE, MMMM d, yyyy"
        var lines = ["Here is what is happening today, \(df.string(from: Date())):"]
        for h in headlines.prefix(4) { lines.append("\u{2022} \(h)") }
        lines.append("Want me to dig into any of those?")
        return lines.joined(separator: "\n")
    }

    // MARK: Attachment utilization
    /// Varied conversational reply from analysed concepts/palette/
    /// composition. Analysis feeds Ergo/reference + native learning;
    /// generation stays with the user's Intuition/FRAX tool.
    public static func composeAttachmentReply(kind: String, count: Int,
        colors: [String], brightness: Double?, edgeDensity: Double?,
        width: Int, height: Int, concepts: [String],
        ocrText: String?, prompt: String) -> String {
        var h = 0
        for u in (colors.joined() + concepts.joined() + prompt
            + "\(width)x\(height)").unicodeScalars {
            h = (h &* 31 &+ Int(u.value)) & 0x7fffffff
        }
        func pick(_ a: [String]) -> String { a[h % a.count] }
        var parts: [String] = []
        if let lead = concepts.first {
            parts.append("\(lead.prefix(1).uppercased() + lead.dropFirst()) \u{2014} that is what this \(kind) is about, first of all.")
        } else {
            parts.append("This \(kind) has plenty in it.")
        }
        var desc: [String] = []
        if width > 0, height > 0 {
            desc.append(height > Int(Double(width) * 1.15)
                ? "it is tall, portrait-framed"
                : width > Int(Double(height) * 1.15)
                ? "it is wide, landscape-framed" : "it is nearly square")
        }
        if !colors.isEmpty {
            desc.append("its palette leans on " + colors.prefix(3).joined(separator: ", "))
        }
        if let b = brightness {
            desc.append(b > 0.62 ? "the overall feel is bright and open"
                : b < 0.32 ? "the overall feel is dark and moody"
                : "the overall feel is balanced between light and shadow")
        }
        if let e = edgeDensity {
            desc.append(e > 0.16 ? "the composition is richly detailed, with lots of fine structure"
                : e < 0.05 ? "the composition is clean and uncluttered, with broad calm areas"
                : "the composition is moderately detailed")
        }
        if !desc.isEmpty {
            parts.append("What stands out first: " + desc.joined(separator: "; ") + ".")
        }
        if let ocr = ocrText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ocr.isEmpty {
            let snippet = String(ocr.prefix(140))
                .replacingOccurrences(of: "\n", with: " ")
            parts.append("I can read text in it too \u{2014} \u{201C}\(snippet)\u{201D} \u{2014} so I know what it is showing, not just how it looks.")
        }
        if count > 1 {
            parts.append("Across the \(count) attachments, the shared palette and framing make them feel like a set rather than strangers.")
        }
        if !concepts.isEmpty {
            parts.append("The concepts I would file it under are "
                + concepts.prefix(4).joined(separator: ", ")
                + " \u{2014} I will remember it that way and let it teach my reference material.")
        }
        if !prompt.trimmingCharacters(in: .whitespaces).isEmpty {
            parts.append("About what you asked alongside it: yes, let us use this as our reference point as we talk it through.")
        }
        parts.append(pick([
            "What drew you to this one \u{2014} the colours, the subject, or the moment it caught?",
            "Shall we talk about what is in it, or would you like me to use it as reference for making something?",
            "Tell me the story behind it, and I will keep that with the image."]))
        return parts.joined(separator: " ")
    }

    // MARK: Optimal-source routing (web 7c22599)
    /// Explicit source requests ("use the Hugging Face connector…",
    /// "check your journal", "search the web") are instructions, not
    /// topics: they select where research looks first.
    public static func explicitSource(_ prompt: String) -> String? {
        let lc = prompt.lowercased()
        if matches(#"\b(hugging ?face|ergo|ego model|connector)\b"#, lc) { return "ergo" }
        if matches(#"\b(journal|your memory|remember)\b"#, lc) { return "journal" }
        if matches(#"\b(shell64|native index|your index)\b"#, lc) { return "native" }
        if matches(#"\b(web|internet|online|search|look (it )?up)\b"#, lc) { return "web" }
        if matches(#"\b(reference|library|libraries|grammar)\b"#, lc) { return "static" }
        return nil
    }

    /// Best reference for the kind of request, in order; research only
    /// where it can help. Web never for creative/greeting unless asked.
    public static func sourcePlan(intent: AutumnIntent, prompt: String) -> [String] {
        var plan: [String]
        switch intent {
        case .creative: plan = ["static", "journal", "native", "ergo"]
        case .definition: plan = ["static", "web", "native", "journal", "ergo"]
        case .factual: plan = ["static", "web", "native", "journal", "ergo"]
        case .followup: plan = ["journal", "native", "static"]
        case .instruction:
            plan = ["ergo", "static", "journal", "native"]
        case .greeting:
            plan = ["journal", "native", "static", "ergo"]
        case .conversation:
            // Open conversation leans Ergo/HF + reference first;
            // native is thin on language and learns from these turns.
            plan = ["ergo", "static", "journal", "native", "web"]
        }
        if let pref = sourcePreference(),
           (pref["lean"] as? String) == "ergo",
           intent != .followup, intent != .greeting {
            plan = ["ergo", "static"] + plan.filter { $0 != "ergo" && $0 != "static" }
        }
        if let explicit = explicitSource(prompt) {
            plan = [explicit] + plan.filter { $0 != explicit }
            if explicit == "web" && !plan.contains("web") { plan.append("web") }
        }
        return plan
    }

    /// Research query shaped for the question actually asked.
    public static func researchQuery(prompt: String, intent: AutumnIntent) -> String {
        if case let .definition(term) = intent, let term {
            return term + " definition"
        }
        if let creator = creatorQuestion(prompt) {
            return creator.subject + " " + (creator.verb == "directed" ? "director" : "author written by")
        }
        var q = prompt
        q = q.replacingOccurrences(
            of: #"^\s*(?:please\s+)?tell me\s+what\s+(.+?)\s+(?:are|is|was|were)\s*[.?!]*$"#,
            with: "$1", options: [.regularExpression, .caseInsensitive])
        q = q.replacingOccurrences(
            of: #"^\s*(please\s+)?(what|why|how|when|where|who|which|can|could|do|does|is|are|explain|describe|tell me about|tell me)\b"#,
            with: "", options: [.regularExpression, .caseInsensitive])
        q = q.replacingOccurrences(
            of: #"\b(use|using)\s+(the\s+)?(hugging ?face\s+)?(connector|ergo)\b"#,
            with: "", options: [.regularExpression, .caseInsensitive])
        q = q.replacingOccurrences(of: #"[?!.]+$"#, with: "",
                                   options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? prompt.trimmingCharacters(in: .whitespaces) : q
    }

    // MARK: Factual direct answers (web 7c22599)
    public static func creatorQuestion(_ prompt: String) -> (verb: String, subject: String)? {
        guard let re = try? NSRegularExpression(
            pattern: #"^\s*(?:tell me\s+)?who\s+(wrote|authored|composed|painted|created|invented|discovered|founded|directed)\s+(.+?)[.?!]*\s*$"#,
            options: [.caseInsensitive]),
              let m = re.firstMatch(in: prompt, range: NSRange(prompt.startIndex..., in: prompt)),
              let vr = Range(m.range(at: 1), in: prompt),
              let sr = Range(m.range(at: 2), in: prompt) else { return nil }
        return (String(prompt[vr]).lowercased(),
                String(prompt[sr]).trimmingCharacters(in: .whitespaces))
    }

    private static let coreCreators: [String: String] = [
        "romeo and juliet": "William Shakespeare",
        "mona lisa": "Leonardo da Vinci",
        "hamlet": "William Shakespeare",
        "macbeth": "William Shakespeare",
        "pride and prejudice": "Jane Austen",
        "moby dick": "Herman Melville",
        "the odyssey": "Homer",
        "the iliad": "Homer",
        "alice in wonderland": "Lewis Carroll",
        "alice\u{2019}s adventures in wonderland": "Lewis Carroll",
        "the great gatsby": "F. Scott Fitzgerald",
        "to kill a mockingbird": "Harper Lee",
        "1984": "George Orwell",
        "nineteen eighty four": "George Orwell",
    ]

    /// Direct conversational factual answer: short answer first.
    /// Static core facts before any extract; film/adaptation and
    /// disambiguation extracts never answer a creator question.
    public static func composeFactual(prompt: String, webTexts: [String] = []) -> String? {
        let bad = { (t: String) in matches(#"may refer to:|disambiguation"#, t) }
        if let creator = creatorQuestion(prompt) {
            let subject = creator.subject
            var key = subject.lowercased()
            key = key.replacingOccurrences(of: #"[^a-z0-9’ ]+"#, with: " ",
                                           options: .regularExpression)
            key = key.replacingOccurrences(of: #"\s+"#, with: " ",
                                           options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            let verbPhrase = ["authored": "wrote"][creator.verb] ?? creator.verb
            if let core = coreCreators[key]
                ?? coreCreators[key.replacingOccurrences(of: #"^the "#, with: "",
                                                         options: .regularExpression)]
                ?? coreCreators["the " + key] {
                return "\(core) \(verbPhrase) \(subject)."
            }
            for text in webTexts where !bad(text) {
                if creator.verb != "directed",
                   matches(#"\b(film|movie|adaptation|directed by|stars)\b"#,
                           String(text.prefix(220))) { continue }
                if let name = firstCapture(
                    #"\b(?:written|authored|composed|painted|created|invented|discovered|founded|directed)\s+by\s+([A-Z][A-Za-z.’-]+(?:\s+[A-Z][A-Za-z.’-]+){0,3})"#,
                    text) ?? firstCapture(
                    #"\b(?:a|an|the)\s+[^.]{0,60}?\bby\s+([A-Z][A-Za-z.’-]+(?:\s+[A-Z][A-Za-z.’-]+){0,3})"#,
                    text) {
                    let cleaned = name.replacingOccurrences(
                        of: #"\s+(in|during|between)$"#, with: "",
                        options: [.regularExpression, .caseInsensitive])
                    return "\(cleaned) \(verbPhrase) \(subject)."
                }
            }
            return nil
        }
        // General factual: best-scoring sentence, short and direct.
        let stop: Set<String> = ["what", "when", "where", "which", "does",
                                 "about", "tell", "the", "and", "for",
                                 "are", "was", "were", "how", "who", "why"]
        let qWords = prompt.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9 ]+"#, with: " ",
                                  options: .regularExpression)
            .split(separator: " ").map(String.init)
            .filter { $0.count >= 3 && !stop.contains($0) }
        var best: String? = nil
        var bestScore = 0
        for text in webTexts where !bad(text) {
            for raw in text.components(separatedBy: ". ") {
                var sentence = raw.trimmingCharacters(in: .whitespaces)
                if !sentence.isEmpty && !sentence.hasSuffix(".") { sentence += "." }
                guard sentence.count >= 15, sentence.count <= 320 else { continue }
                let ls = sentence.lowercased()
                var score = qWords.filter { ls.contains($0) }.count * 2
                if matches(#"\b(film|movie|adaptation|stylized as)\b"#, ls),
                   !matches(#"\b(film|movie)\b"#, prompt) { score -= 6 }
                if matches(#"^(it|this|that)\b"#, ls) { score -= 1 }
                if score > bestScore { bestScore = score; best = sentence }
            }
        }
        if let best, bestScore > 0 {
            return normalizeAgreement(best, term: "")
        }
        // Settled core facts so any-topic factual answers even when
        // web research returns nothing (web d7e9126 CORE_FACTS).
        let coreFacts: [(String, String)] = [
            (#"black holes?\b"#,
             "A black hole is a region of space where gravity is so strong that nothing, not even light, can escape once it crosses the event horizon. Most form when a massive star collapses at the end of its life."),
            (#"\bphotosynthesis\b"#,
             "Photosynthesis is how green plants turn sunlight, water, and carbon dioxide into sugar for energy, releasing oxygen as a by-product. It happens mainly in the leaves, inside chloroplasts, and it is the source of nearly all the oxygen in Earth\u{2019}s atmosphere."),
            (#"\bgravity\b"#,
             "Gravity is the attraction between masses; on Earth it pulls objects toward the planet\u{2019}s center at about 9.8 meters per second squared."),
            (#"\bsky\b[^.]*\bblue\b|\bblue\b[^.]*\bsky\b"#,
             "The sky looks blue because air molecules scatter blue sunlight in all directions more strongly than other colors \u{2014} an effect called Rayleigh scattering. That scattered blue light reaches your eyes from every part of the sky."),
            (#"\bmicrophones?\b"#,
             "Microphones are devices that convert sound into electrical signals, so voices and music can be recorded, amplified, or transmitted."),
        ]
        for (pattern, fact) in coreFacts where matches(pattern, prompt) {
            return fact
        }
        return nil
    }

    /// Strip behind-the-scenes meta / disambiguation from any reply
    /// before it reaches a bubble or speech (web stripLogLogic parity).
    public static func stripMeta(_ text: String) -> String {
        var out = text
        // Disambiguation is never a conversational answer.
        if matches(#"may refer to:|disambiguation"#, out) {
            return composeOpen(prompt: out)
        }
        // Echo fallback never surfaces; compose substantively instead.
        if matches(#"^Got it\s*[\u{2014}-]"#, out) {
            return composeOpen(prompt: out)
        }
        out = out.replacingOccurrences(
            of: #"Core Cognition is (?:frozen )?True\.?\s*"#, with: "",
            options: [.regularExpression, .caseInsensitive])
        for pattern in [
            #"\s*What should [^?.!]{1,60} become next\?"#,
            #"\s*[^?.!]*\b(turns|opens|grows) through [^?.!]*answers with[^?.!]*[.!?]"#,
            #"\s*[^?.!]*pairing is where the new shape starts\."#,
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
