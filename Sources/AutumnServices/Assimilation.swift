import Foundation

// MARK: - Assimilation (iOS port of web js/autumn-assimilate.js,
// commit cfee0d3; spec docs/ASSIMILATION_IOS_SPEC.md)
// Per prompt: allocate (Tool Radian, via Shell64Socket) -> retrieve
// relevant material from ALL sources (training-tree library index,
// topic packs, journal, native learned, Ergo, web) -> rank/dedupe ->
// compose a grammatical reply FROM the retrieved material ->
// condense back into journal + native learned index (ChatViewModel).
// Provenance is debug-only; chat stays conversation-only.

public struct AssimilationMaterial {
    public var keys: [String]
    public var packID: String?
    public var items: [(text: String, source: String, score: Int)]
    public var libRefs: [(title: String, topic: String, tree: String, score: Int)]
    public var trees: [String]
}

public enum Assimilation {
    struct Pack: Codable {
        var id: String; var keys: [String]; var facts: [String]
        var setting: String; var hero: String; var objects: [String]
        var motif: String; var images: [String]; var joke: String
    }
    struct PackData: Codable { var packs: [Pack]; var book: [String]; var code: [String] }
    private static let packData: PackData = {
        let json = #"""
{"packs":[{"id":"egypt","keys":["egypt","egyptian","nile","pyramid","pharaoh","sphinx"],"facts":["Egypt grew along the Nile, whose yearly flood left dark, rich soil for wheat and flax.","The pyramids at Giza were royal tombs, built from millions of limestone blocks hauled into place by organized crews.","Egyptian scribes wrote in hieroglyphs, picture-signs carved on temple walls and painted on papyrus."],"setting":"a bend of the Nile where the water ran green and slow","hero":"a young scribe named Merit","objects":["a reed pen","a roll of papyrus","a clay lamp"],"motif":"the river that gives everything back","images":["papyrus shadows on slow green water","limestone holding the last of the sun"],"joke":"Why did the pharaoh keep a ladder by the pyramid? He wanted to reach the high point of his reign."},{"id":"microphone","keys":["microphone","microphones","mic","audio","sound"],"facts":["Microphones are devices that convert sound waves into electrical signals.","Inside most microphones a thin diaphragm vibrates with the air, and that motion becomes a changing voltage.","A condenser microphone uses a charged plate and needs phantom power, while a dynamic microphone moves a coil in a magnetic field and needs none."],"setting":"a quiet studio after the last song","hero":"a small microphone named Dia","objects":["a pop filter","a coiled cable","a shock mount"],"motif":"listening before speaking","images":["a diaphragm trembling at a whisper","sound becoming a ribbon of voltage"],"joke":"Why did the microphone go to school? To improve its feedback."},{"id":"black-hole","keys":["black","hole","holes","event","horizon","singularity"],"facts":["A black hole is a region where gravity is so strong that nothing, not even light, can escape.","Its boundary is the event horizon, the point past which every path leads inward.","Gas spiralling toward a black hole heats up and shines brightly before it crosses that boundary."],"setting":"the edge of a quiet galaxy","hero":"a lighthouse keeper of falling light","objects":["a brass telescope","a chart of bent starlight"],"motif":"the shore where light turns back","images":["starlight bending like water around a stone","a dark shore no wave returns from"],"joke":"Why did the black hole break up with the star? It needed more space — and took all of it."},{"id":"gravity","keys":["gravity","gravitational","orbit","falling","weight"],"facts":["Gravity is the attraction between masses; on Earth it pulls objects toward the planet’s centre.","The Moon stays in orbit because it is forever falling toward Earth while moving sideways fast enough to keep missing.","Einstein described gravity as the curvature of spacetime around mass and energy."],"setting":"an orchard under a patient moon","hero":"a girl who weighed moonlight","objects":["a falling apple","a plumb line","a tide table"],"motif":"everything leaning home","images":["apples rehearsing their fall","the moon falling forever and missing"],"joke":"Why did the apple blush? It saw the gravity of the situation."},{"id":"sky","keys":["sky","blue","rayleigh","atmosphere","sunlight"],"facts":["The sky is blue because air molecules scatter short blue wavelengths of sunlight far more than other colours — Rayleigh scattering.","At sunset the light travels through more air, the blue is scattered away, and reds and oranges remain.","The sky itself has no colour; the blue is sunlight redirected by the atmosphere into your eyes."],"setting":"a hill above a waking valley","hero":"a painter who bottled mornings","objects":["a prism","a jar of blue air"],"motif":"light learning to scatter kindly","images":["blue scattered like seed over the fields","evening keeping only the red letters"],"joke":"Why is the sky so good at parties? It really knows how to scatter a crowd."},{"id":"rain","keys":["rain","storm","cloud","thunder","puddle"],"facts":["Rain begins when water vapour condenses on tiny particles in clouds and droplets grow heavy enough to fall.","A raindrop is not tear-shaped; small drops are nearly round and larger ones flatten like a bun.","The smell after rain, petrichor, comes from plant oils and soil bacteria released into the air."],"setting":"a tin-roofed cottage at the edge of the fields","hero":"a keeper of puddles","objects":["a yellow umbrella","a rain gauge","a kettle"],"motif":"the sky returning what it borrowed","images":["rain stitching silver thread through the dark","puddles holding upside-down lanterns","the roof drumming a slow lullaby"],"joke":"Why did the cloud stay home? It was feeling under the weather."},{"id":"photosynthesis","keys":["photosynthesis","plant","plants","leaf","leaves","chlorophyll"],"facts":["Photosynthesis is how green plants turn sunlight, water and carbon dioxide into sugar and oxygen.","Chlorophyll, the green pigment in leaves, captures the light that drives the reaction.","Nearly all the oxygen in the air came from photosynthesis, first by ocean microbes."],"setting":"a greenhouse at first light","hero":"a gardener of the ash tree","objects":["a pouch of silver seeds","a watering can"],"motif":"eating sunlight, breathing out sky","images":["leaves spending sunlight like coins","green kitchens open to the morning"],"joke":"Why did the leaf go to the doctor? It was feeling a little green."},{"id":"moon","keys":["moon","lunar","tide","tides"],"facts":["The Moon is Earth’s only natural satellite, about 384,000 kilometres away.","Its gravity raises the ocean tides, and the same face always turns toward Earth.","Moonlight is reflected sunlight, which is why the Moon has phases."],"setting":"a harbour where the tide kept time","hero":"a tide-watcher named Selene","objects":["a silver key","a tide chart"],"motif":"borrowed light, faithfully returned","images":["the moon signing the harbour in silver","tides breathing in and out"],"joke":"Why did the moon skip dinner? It was already full."},{"id":"ocean","keys":["ocean","sea","wave","waves","coral","whale"],"facts":["The ocean covers about seventy percent of Earth’s surface and holds most of its water.","Ocean currents carry heat around the planet and shape the weather on every coast.","Coral reefs are built by tiny animals and shelter a quarter of all marine species."],"setting":"a reef where the water glowed blue","hero":"a little blue panther named Coral","objects":["a pocketful of warm starlight","a shell that remembered songs"],"motif":"light that grows when shared","images":["waves folding the shore like a letter","blue panther light under green water"],"joke":"Why did the ocean blush? The seaweed."},{"id":"volcano","keys":["volcano","lava","eruption","magma"],"facts":["A volcano forms where magma from beneath the crust reaches the surface as lava.","Most volcanoes sit along tectonic plate boundaries, especially around the Pacific Ring of Fire.","Volcanic ash can cool the whole planet for a year or more after a great eruption."],"setting":"a village in the shadow of a sleeping mountain","hero":"a keeper of the mountain bell","objects":["a warning bell","a map of old lava flows"],"motif":"the mountain dreaming in fire","images":["embers writing on the night","the mountain clearing its throat"],"joke":"Why did the volcano break up? It needed to let off steam."},{"id":"bee","keys":["bee","bees","honey","hive","pollination"],"facts":["Honey bees communicate the direction of flowers with a waggle dance inside the hive.","Bees pollinate roughly a third of the food crops people eat.","A single bee makes about a twelfth of a teaspoon of honey in her lifetime."],"setting":"a meadow loud with clover","hero":"a bee named Amber","objects":["a map drawn in dance","a drop of honey"],"motif":"small work, sweetly shared","images":["amber traffic over the clover","a dance that points to breakfast"],"joke":"What did the bee say to the flower? Hello, honey."},{"id":"code","keys":["code","coding","programming","python","javascript","function","algorithm","software"],"facts":["A function is a named block of code that takes inputs, does one job, and returns a result.","An algorithm is a precise recipe of steps; good ones are correct first and fast second.","Version control records every change, so a team can rewind mistakes instead of fearing them."],"setting":"a workshop where the tools wrote back","hero":"a young compiler named Ash","objects":["a brass keyboard","a notebook of small functions"],"motif":"small steps, honestly tested","images":["functions like lanterns along a path","loops humming in the rafters"],"joke":"Why do programmers prefer dark mode? Because light attracts bugs."},{"id":"space","keys":["space","star","stars","planet","rocket","astronaut","galaxy"],"facts":["Space begins, by convention, about 100 kilometres up, where the air is too thin for wings.","Stars are fusion furnaces; the Sun turns hydrogen into helium and light.","There are more stars in the observable universe than grains of sand on all Earth’s beaches."],"setting":"a meadow at the edge of the maze, under first stars","hero":"a skyboard rider named Ariel","objects":["AR glasses","a skyboard","a star chart"],"motif":"riding the light between worlds","images":["starlight arriving older than empires","a skyboard stitching the dark"],"joke":"Why did the astronaut break up with the rocket? She needed space."}],"book":["advertising","aerospace","agility","architecture","art","audio","biology","business","chemistry","economics","emotion","empathy","engineering","fiction","film","gaming","geology","law","math","meteorology","minerals","music","mythology","nature","nonfiction","philosophy","physiology","poetry","psychology","religion","science","sociology","technology","travel"],"code":["animation","apple","ar","architecture","art","audio","aviation","biology","blender","blog","cad","chemistry","compiler","database","decoders","desktop","discord","encoders","engineering","film","finance","gaming","geology","godot","journal","linux","logistics","mail","mapping","math","mobile","music","network","physics","psychology","robotics","science","sculpture","security","sensors","simulation","testing","tools","unity","unreal","video","web","windows"]}

"""#
        return (try? JSONDecoder().decode(PackData.self, from: Data(json.utf8)))
            ?? PackData(packs: [], book: [], code: [])
    }()
    public static var packCount: Int { packData.packs.count }

    // MARK: Library index (bundled + dynamically synced cache)
    struct LibRef: Codable {
        var tree: String?; var topic: String?; var title: String?
        var url: String?; var notes: String?; var source: String?
    }
    struct LibSample: Codable { var path: String?; var topic: String?; var text: String? }
    struct LibraryIndex: Codable {
        var format: String?; var version: Int?; var source: String?
        var refs: [LibRef]?; var samples: [LibSample]?
    }
    private static var libraryIndex: LibraryIndex?
    private static let lock = NSLock()
    public static var libraryRefCount: Int {
        lock.lock(); defer { lock.unlock() }
        return libraryIndex?.refs?.count ?? 0
    }
    private static var cacheURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("autumn-library-index.json")
    }
    /// Load freshest available index: synced cache first, bundled second.
    public static func loadLibraryIndex() {
        lock.lock(); defer { lock.unlock() }
        if libraryIndex != nil { return }
        if let url = cacheURL, let data = try? Data(contentsOf: url),
           let idx = try? JSONDecoder().decode(LibraryIndex.self, from: data),
           !(idx.refs?.isEmpty ?? true) {
            libraryIndex = idx; return
        }
        if let url = Bundle.main.url(forResource: "library-index", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let idx = try? JSONDecoder().decode(LibraryIndex.self, from: data) {
            libraryIndex = idx
        }
    }
    static func setLibraryIndex(_ idx: LibraryIndex?) {
        lock.lock(); libraryIndex = idx; lock.unlock()
    }
    static func currentIndex() -> LibraryIndex? {
        loadLibraryIndex()
        lock.lock(); defer { lock.unlock() }
        return libraryIndex
    }

    // MARK: Keywords / sentences (web parity)
    private static let stop: Set<String> = ["the","a","an","of","to","me","tell",
        "about","what","is","are","was","were","why","how","who","when","where",
        "please","story","poem","joke","write","give","does","do","mean",
        "definition","explain","describe","and","or","in","on","for","with",
        "your","you","it","that","this"]
    public static func keywords(_ text: String) -> [String] {
        var seen = Set<String>(); var out: [String] = []
        let cleaned = text.lowercased().replacingOccurrences(
            of: "[^a-z0-9 ]+", with: " ", options: .regularExpression)
        for w in cleaned.split(separator: " ").map(String.init) {
            if w.count < 3 || stop.contains(w) || seen.contains(w) { continue }
            seen.insert(w); out.append(w)
            if w.count > 4 && w.hasSuffix("s") { out.append(String(w.dropLast())) }
        }
        return out
    }
    private static func hash(_ s: String) -> Int {
        var h: Int32 = 0
        for u in s.unicodeScalars { h = (h << 5) &- h &+ Int32(u.value) }
        return abs(Int(h))
    }
    private static func sentences(_ text: String) -> [String] {
        let flat = text.replacingOccurrences(of: "\\s+", with: " ",
                                             options: .regularExpression)
        guard let re = try? NSRegularExpression(pattern: "[^.!?]+[.!?]+") else { return [] }
        return re.matches(in: flat, range: NSRange(flat.startIndex..., in: flat))
            .compactMap { Range($0.range, in: flat).map { String(flat[$0]) } }
    }
    private static func cleanSentence(_ s: String) -> String {
        s.replacingOccurrences(of: "\\[[^\\]]*\\]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
    private static func usableSentence(_ s: String, keys: [String]) -> Bool {
        let c = cleanSentence(s)
        if c.count < 25 || c.count > 320 { return false }
        if matches("may refer to:|disambiguation|stylized as|romantic crime film|directed, produced|stars .* in the title roles", c) { return false }
        if matches("^(see also|references|external links)\\b", c) { return false }
        let lc = c.lowercased()
        return keys.contains { lc.contains($0) }
    }
    private static func scoreSentence(_ s: String, keys: [String], weight: Int) -> Int {
        let lc = s.lowercased()
        var score = weight + keys.filter { lc.contains($0) }.count * 3
        if matches("\\b(is|are|was|were|means|because|when|so that)\\b", s) { score += 1 }
        if s.count > 200 { score -= 1 }
        return score
    }
    private static func packFor(keys: [String]) -> Pack? {
        var best: Pack?; var bestScore = 0
        for p in packData.packs {
            var s = 0
            for k in keys {
                if p.keys.contains(k) { s += 3 }
                if p.id == k { s += 4 }
            }
            if s > bestScore { bestScore = s; best = p }
        }
        return bestScore >= 3 ? best : nil
    }

    /// Research material handed in by the caller, by source.
    public struct Research {
        public var webTexts: [String] = []
        public var journalTexts: [String] = []
        public var nativeTexts: [String] = []
        public var ergoTexts: [String] = []
        public var libraryTexts: [String] = []
        public init() {}
    }

    public static func retrieve(prompt: String, intent: AutumnIntent,
                                research: Research = Research()) -> AssimilationMaterial {
        var topic = ""
        switch intent {
        case let .creative(_, t, _): topic = t ?? ""
        case let .definition(term): topic = term ?? ""
        default: break
        }
        let keys = keywords(topic + " " + prompt)
        let pack = packFor(keys: keys)
        var items: [(text: String, source: String, score: Int)] = []
        var seen = Set<String>()
        func add(_ text: String, _ source: String, _ weight: Int) {
            for raw in sentences(text) {
                let s = cleanSentence(raw); let norm = s.lowercased()
                if s.isEmpty || seen.contains(norm) { continue }
                if !usableSentence(s, keys: keys.isEmpty ? [""] : keys) { continue }
                seen.insert(norm)
                items.append((s, source, scoreSentence(s, keys: keys, weight: weight)))
            }
        }
        if let pack {
            for f in pack.facts {
                let norm = cleanSentence(f).lowercased()
                if !seen.contains(norm) {
                    seen.insert(norm)
                    items.append((cleanSentence(f), "static-pack",
                                  scoreSentence(f, keys: keys, weight: 4)))
                }
            }
        }
        research.webTexts.forEach { add($0, "web", 2) }
        research.journalTexts.forEach { add($0, "journal", 2) }
        research.nativeTexts.forEach { add($0, "native", 1) }
        research.ergoTexts.forEach { add($0, "ergo", 1) }
        research.libraryTexts.forEach { add($0, "library", 3) }

        var libRefs: [(title: String, topic: String, tree: String, score: Int)] = []
        if let idx = currentIndex() {
            for ref in idx.refs ?? [] {
                let hay = ((ref.topic ?? "") + " " + (ref.title ?? "") + " "
                    + (ref.notes ?? "")).lowercased()
                let s = keys.filter { hay.contains($0) }.count * 2
                if s >= 2 {
                    libRefs.append((ref.title ?? "", ref.topic ?? "",
                                    ref.tree ?? "", s))
                }
            }
            libRefs.sort { $0.score > $1.score }
            libRefs = Array(libRefs.prefix(6))
            for sm in idx.samples ?? [] {
                if let t = sm.topic?.lowercased(), keys.contains(t), let text = sm.text {
                    add(text, "library-sample", 3)
                }
            }
        }
        items.sort { $0.score > $1.score }
        var trees: [String] = []
        for k in keys {
            if packData.book.contains(k) { trees.append("books:" + k) }
            if packData.code.contains(k) { trees.append("code:" + k) }
        }
        return AssimilationMaterial(keys: keys, packID: pack?.id,
            items: Array(items.prefix(8)), libRefs: libRefs, trees: trees)
    }

    /// Compose FROM retrieved material. Nil when material is too thin,
    /// so callers fall back to existing compose paths. Also returns
    /// story metadata so recap derives from the actual story shown.
    public static func compose(prompt: String, intent: AutumnIntent,
                               research: Research = Research(),
                               seedHint: String = "")
        -> (text: String, material: AssimilationMaterial,
            hero: String?, gift: String?, place: String?, topic: String?)? {
        let got = retrieve(prompt: prompt, intent: intent, research: research)
        let seed = hash(prompt + "|" + seedHint + "|"
            + got.items.map { $0.source }.joined(separator: ","))
        func pick(_ arr: [String], _ off: Int = 0) -> String {
            arr[abs(seed + off) % arr.count]
        }
        let pack = got.packID.flatMap { id in packData.packs.first { $0.id == id } }

        switch intent {
        case let .creative(form, topic, bedtime):
            if form == "joke" {
                guard let pack else { return nil }
                return (pack.joke, got, nil, nil, nil, pack.id)
            }
            if ["poem", "haiku", "lullaby", "song"].contains(form) {
                let imgs = pack?.images ?? got.items.prefix(3).map {
                    $0.text.replacingOccurrences(of: "[.!?]$", with: "",
                        options: .regularExpression).lowercased()
                }
                guard !imgs.isEmpty else { return nil }
                let subj = topic ?? pack?.id ?? "the quiet moon"
                let lines = [
                    pick(["Soft light settles over ", "Evening leans over ",
                          "A hush comes down on "]) + subj + ",",
                    imgs[seed % imgs.count] + ",",
                    imgs[(seed + 1) % imgs.count] + ",",
                    pick(["and the night keeps what the heart lets go.",
                          "and every small worry folds its wings.",
                          "while the dark learns our names by heart."], 2),
                ]
                return (lines.joined(separator: "\n"), got, nil, nil, nil, topic ?? pack?.id)
            }
            if form == "riddle" { return nil }
            if let pack {
                let obj = pick(pack.objects)
                let fact = pick(pack.facts, 1)
                let lastName = pack.hero.split(separator: " ").last.map(String.init) ?? pack.hero
                let motifCap = pack.motif.prefix(1).uppercased() + pack.motif.dropFirst()
                let story = [
                    "Once upon a time, in \(pack.setting), there lived \(pack.hero).",
                    "Every evening \(lastName) carried \(obj) from door to door, thinking about \(pack.motif).",
                    fact,
                    "One night the wind asked, \u{201C}Why do you keep giving it away? You will have none left for yourself.\u{201D}",
                    "\u{201C}That is the secret,\u{201D} came the answer. \u{201C}\(motifCap) — what is shared is never truly spent.\u{201D}",
                    bedtime
                        ? "So the valley settled, and everyone drifted off to sleep. The end."
                        : "And from that day on, no one there was ever quite alone in the dark again. The end.",
                ].joined(separator: " ")
                return (story, got, pack.hero, obj, pack.setting, pack.id)
            }
            if let first = got.items.first, let topic, !topic.isEmpty {
                let second = got.items.count > 1 ? got.items[1].text : first.text
                let woven = [
                    "Once upon a time, in a place shaped by \(topic), there lived a small keeper of \(topic).",
                    first.text,
                    "Every evening the keeper walked the old paths, remembering what the place had taught.",
                    second,
                    "And that is how \(topic) kept its people, and how its people kept it. The end.",
                ].joined(separator: " ")
                return (woven, got, "a small keeper of \(topic)", nil, nil, topic)
            }
            return nil

        case .definition, .factual, .conversation:
            guard !got.items.isEmpty else { return nil }
            var chosen: [(text: String, source: String, score: Int)]
            if pack != nil {
                chosen = Array((got.items.filter { $0.source == "static-pack" }
                    + got.items).prefix(3))
            } else {
                chosen = Array(got.items.prefix(3))
            }
            if pack?.id == "sky" {
                chosen = Array((got.items.filter {
                    matches("rayleigh|scatter", $0.text) } + chosen).prefix(2))
            }
            var seenT = Set<String>(); var out: [String] = []
            for i in chosen where !seenT.contains(i.text) {
                seenT.insert(i.text); out.append(i.text)
            }
            return (out.joined(separator: " "), got, nil, nil, nil, pack?.id)

        case .followup, .greeting, .instruction:
            return nil
        }
    }

    // MARK: Dynamic sync of the two training trees
    // Guest: fetch leatr.xyz/data/library-index.json, cache, use now.
    // Admin (GitHub token in keychain): also check leatr-ash Training
    // tree catalog shas; changed catalogs are fetched, refs merged,
    // new material condensed into journal + native learned index.
    public struct SyncResult {
        public var ok: Bool; public var mode: String
        public var refs: Int; public var fresh: Int
        public var catalogs: Int = 0; public var changed: Int = 0
    }
    private static let shasKey = "autumn.librarySync.catalogShas.v1"
    private static let everKey = "autumn.librarySync.everSynced.v1"

    @discardableResult
    public static func syncLibrary(adminSync: Bool = true) async -> SyncResult {
        loadLibraryIndex()
        let knownURLs = Set((currentIndex()?.refs ?? []).compactMap { $0.url })
        var fresh = 0; var fetched = false
        if let url = URL(string: "https://leatr.xyz/data/library-index.json") {
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let idx = try? JSONDecoder().decode(LibraryIndex.self, from: data),
               !(idx.refs?.isEmpty ?? true) {
                fetched = true
                fresh = (idx.refs ?? []).filter {
                    $0.url.map { !knownURLs.contains($0) } ?? false
                }.count
                setLibraryIndex(idx)
                if let cacheURL {
                    try? FileManager.default.createDirectory(
                        at: cacheURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true)
                    try? data.write(to: cacheURL)
                }
                if fresh > 0 && UserDefaults.standard.bool(forKey: everKey) {
                    condenseNew(Array((idx.refs ?? []).filter {
                        $0.url.map { !knownURLs.contains($0) } ?? false
                    }.prefix(40)), source: "library-sync")
                }
                UserDefaults.standard.set(true, forKey: everKey)
            }
        }
        let baseRefs = libraryRefCount
        guard adminSync,
              let token = KeychainService.shared.load(key: "github_oauth_token")
                ?? KeychainService.shared.load(key: "github_pat"),
              !token.isEmpty else {
            return SyncResult(ok: fetched, mode: "shipped-index",
                              refs: baseRefs, fresh: fresh)
        }
        // Admin live-tree check.
        func gh(_ path: String) async -> Data? {
            guard let url = URL(string: "https://api.github.com" + path) else { return nil }
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("Autumn-iOS/1.1.0", forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return data
        }
        struct TreeResp: Decodable {
            struct Entry: Decodable { var path: String; var type: String; var sha: String }
            var tree: [Entry]
        }
        guard let treeData = await gh("/repos/DART-Skyboard/leatr-ash/git/trees/main?recursive=1"),
              let tree = try? JSONDecoder().decode(TreeResp.self, from: treeData) else {
            return SyncResult(ok: fetched, mode: "shipped-index",
                              refs: baseRefs, fresh: fresh)
        }
        let catalogs = tree.tree.filter {
            $0.type == "blob"
                && matches("^Training/(grammar-categories|script-reference-types|grammar)/", $0.path)
                && $0.path.hasSuffix("refs/catalog.json")
        }
        var shas = UserDefaults.standard.dictionary(forKey: shasKey) as? [String: String] ?? [:]
        let changed = catalogs.filter { shas[$0.path] != $0.sha }
        var newRefs: [LibRef] = []
        struct FileResp: Decodable { var content: String? }
        struct Catalog: Decodable {
            struct Meta: Decodable { var topic: String? }
            var _meta: Meta?; var refs: [LibRef]?
        }
        for entry in changed.prefix(12) {
            guard let data = await gh("/repos/DART-Skyboard/leatr-ash/contents/"
                    + entry.path + "?ref=main"),
                  let file = try? JSONDecoder().decode(FileResp.self, from: data),
                  let b64 = file.content?.replacingOccurrences(of: "\n", with: ""),
                  let raw = Data(base64Encoded: b64),
                  let cat = try? JSONDecoder().decode(Catalog.self, from: raw)
            else { continue }
            shas[entry.path] = entry.sha
            let parts = entry.path.split(separator: "/").map(String.init)
            let treeName = parts.count > 1 ? parts[1] : ""
            let topic = cat._meta?.topic ?? (parts.count > 2 ? parts[2] : "")
            for r in cat.refs ?? [] {
                newRefs.append(LibRef(tree: treeName, topic: topic,
                    title: r.title, url: r.url, notes: r.notes, source: r.source))
            }
        }
        if !newRefs.isEmpty, var idx = currentIndex() {
            var byURL: [String: LibRef] = [:]
            for r in idx.refs ?? [] { if let u = r.url { byURL[u] = r } }
            for r in newRefs { if let u = r.url { byURL[u] = r } }
            idx.refs = Array(byURL.values)
            setLibraryIndex(idx)
            if let cacheURL, let data = try? JSONEncoder().encode(idx) {
                try? data.write(to: cacheURL)
            }
            condenseNew(Array(newRefs.prefix(40)), source: "library-sync-live")
        }
        UserDefaults.standard.set(shas, forKey: shasKey)
        return SyncResult(ok: true, mode: "live-trees", refs: libraryRefCount,
                          fresh: newRefs.count, catalogs: catalogs.count,
                          changed: changed.count)
    }

    /// Condense newly synced references into journal + native learned.
    static func condenseNew(_ refs: [LibRef], source: String) {
        guard !refs.isEmpty else { return }
        for r in refs {
            let text = [r.topic ?? "", r.title ?? "", r.notes ?? ""]
                .joined(separator: " ")
            let alloc = Shell64Socket.shared.allocate(text, source: source)
            _ = Shell64Socket.shared.learn(alloc.states)
        }
        JournalCognition.shared.record(
            kind: "observation",
            text: "Library sync brought \(refs.count) reference(s) from the training trees.",
            topic: "library")
    }
}
