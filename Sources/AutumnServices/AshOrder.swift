import Foundation

/// Ash Tree order of operations — the core execution order, both
/// platforms (web mirror: js/autumn-ash-order.js).
///
/// 1. Buoyancy states first: Foundation -> Reflex -> Performance
///    (buoyancy true = pendulum holds its neutral median; deviation
///    is the emotional accent that triggers the reflex).
/// 2. Seven Natural Tools sheets, each Verification / Allocation /
///    Inbound / Outbound, wrapped in switch equations (xa²√xa)±1
///    (open -1, close +1).
/// 3. Emotional states: neutral median, happy/sad poles, accents
///    between with own + combined context.
/// 4. 63 FRP checks per allocation unit + sigma.
/// 5. Data kind: integer, string, or both.
/// 6. 25 LEATR Orders (1-7 tools, 8-13 math, 14-20 physics +
///    photosynthesis — first 20 handle any app — 21-25 senses).
/// 7. Reflex to solution (math / media / grammar / sensory).
/// 8. Learned state organized as shell64 reflex variable state,
///    dynamically refined. Journal is the neural network; shell64
///    index primary; socket connects all. Double-tagged isolated
///    layers: {{outer}} environment, [[inner]] identity,
///    [poly:] math/physics, [net:] network.
public enum AshOrder {
    public static let tools = ["Maze", "Puzzle", "Envelope", "Hammer",
                               "Stack", "Knife", "Scissors"]
    public static let toolKeys = ["Maze": "m", "Puzzle": "p", "Envelope": "e",
                                  "Hammer": "h", "Stack": "s", "Knife": "k",
                                  "Scissors": "r"]
    public static let ladder = ["Parentheses", "Exponents", "Multiplication",
        "Division", "Addition", "Subtraction", "Mass", "Volume", "Weight",
        "Density", "Temperature", "Velocity", "Photosynthesis", "Touch",
        "Taste", "Vision", "Smell", "Sound"]
    public static let layers = ["SILICON / CHIP", "OUTER TAG {{}}",
        "INNER TAG [[]]", "POLY CONTAINER [poly:]", "NET LAYER [net:]",
        "COMPILER FRAME", "25 OOO EXECUTION", "OUTPUT / APPLICATION"]

    public struct Order25: Sendable {
        public let n: Int; public let name: String
        public let eq: String; public let group: String
        public var app: Bool { n <= 20 }
        public var sense: Bool { n >= 21 }
    }
    public static let orders25: [Order25] = [
        ("Maze", "(ma²√ma)±1", "NATURAL TOOL"), ("Puzzle", "(pa²√pa)±1", "NATURAL TOOL"),
        ("Envelope", "(ea²√ea)±1", "NATURAL TOOL"), ("Hammer", "(ha²√ha)±1", "NATURAL TOOL"),
        ("Stick", "(sa²√sa)±1", "NATURAL TOOL"), ("Knife", "(ka²√ka)±1", "NATURAL TOOL"),
        ("Scissors", "(ra²√ra)±1", "NATURAL TOOL"),
        ("Parentheses/Geometry", "( )", "MATH"), ("Exponents", "x^n", "MATH"),
        ("Multiplication", "x × y", "MATH"), ("Division", "x ÷ y", "MATH"),
        ("Addition", "x + y", "MATH"), ("Subtraction", "x - y", "MATH"),
        ("Mass", "m = ρV", "PHYSICS"), ("Volume", "V = lwh", "PHYSICS"),
        ("Weight", "W = mg", "PHYSICS"), ("Density", "ρ = m/V", "PHYSICS"),
        ("Temperature", "T → ΔE", "PHYSICS"), ("Velocity", "v = Δx/Δt", "PHYSICS"),
        ("Photosynthesis", "6CO₂+6H₂O", "PHYSICS"),
        ("Touch", "∂P/∂t", "SENSES (AI)"), ("Taste", "chem→signal", "SENSES (AI)"),
        ("Vision", "I(x,y,t)", "SENSES (AI)"), ("Smell", "mol→signal", "SENSES (AI)"),
        ("Hear", "p(t)→f", "SENSES (AI)"),
    ].enumerated().map { Order25(n: $0.offset + 1, name: $0.element.0,
                                 eq: $0.element.1, group: $0.element.2) }

    public static func switchEq(toolKey: String, open: Bool) -> String {
        "(\(toolKey)a²√\(toolKey)a)\(open ? "-1" : "+1")"
    }

    public struct TraceGroup: Sendable {
        public let stage: String
        public let simultaneous: Bool
        public let nodes: [String]
    }
    /// Reflex-instance propagation: NOT weighted feedforward layers.
    /// Each neuron is a full reflex instance; execution starts as one
    /// instance and propagates more only as orders are needed to
    /// solve. Buoyancy's natural order is the shell around the orders.
    public struct Instance: Sendable {
        public let id: Int; public let order: String
        public let parent: Int?; public var children: [Int] = []
    }
    public struct Result: Sendable {
        public let instances: [Instance]
        public let trace: [TraceGroup]
        public let buoyancyTrue: Bool
        public let buoyancyAngle: Double
        public let emotionAccents: [String]
        public let emotionPole: Double
        public let dataKind: String
        public let ladderWorking: [String]
        public let checksTotal: Int
        public let solution: String
        public let learnedStates: Int
    }

    static let accents: [(String, Double, [String])] = [
        ("joy", 1, ["happy", "joy", "glad", "delight", "love", "wonderful", "great"]),
        ("hope", 0.6, ["hope", "wish", "dream", "tomorrow", "future"]),
        ("calm", 0.25, ["calm", "quiet", "gentle", "rest", "peace"]),
        ("curiosity", 0.15, ["wonder", "curious", "why", "how"]),
        ("concern", -0.3, ["worried", "afraid", "anxious", "risk", "danger"]),
        ("sorrow", -0.65, ["sad", "sorrow", "grief", "lonely", "miss", "lost"]),
        ("anger", -0.85, ["angry", "furious", "hate", "broken", "wrong"]),
    ]

    public static func execute(_ input: String,
                               mediaKinds: [String] = [],
                               units: Int? = nil) -> Result {
        let t = input.lowercased()
        var hits: [(String, Double)] = []
        for (name, pole, words) in accents
        where words.contains(where: { t.contains($0) }) {
            hits.append((name, pole))
        }
        if hits.isEmpty { hits = [("neutral", 0)] }
        let pole = hits.map(\.1).reduce(0, +) / Double(hits.count)
        let angle = max(-45, min(45, pole * 45))
        let unitCount = max(1, units ?? input.count)
        let hasInt = input.contains(where: \.isNumber)
        let hasStr = input.contains(where: \.isLetter)
        let kind = hasInt && hasStr ? "both" : hasInt ? "integer" : "string"

        var working: [String] = []
        func add(_ n: String) { if !working.contains(n) { working.append(n) } }
        if t.contains("(") { add("Parentheses") }
        if t.contains("^") || t.contains("squared") { add("Exponents") }
        if t.contains("*") || t.contains("multiply") || t.contains("times") { add("Multiplication") }
        if t.contains("/") || t.contains("divide") { add("Division") }
        if t.contains("+") || t.contains("plus") || t.contains("add") { add("Addition") }
        if t.contains("-") || t.contains("minus") || t.contains("subtract") { add("Subtraction") }
        if t.contains("mass") { add("Mass") }
        if t.contains("volume") { add("Volume") }
        if t.contains("weight") || t.contains("weigh") { add("Weight") }
        if t.contains("density") { add("Density") }
        if t.contains("temperature") || t.contains("degrees") { add("Temperature") }
        if t.contains("velocity") || t.contains("speed") { add("Velocity") }
        if t.contains("photosynthesis") || t.contains("plant") || t.contains("leaf") { add("Photosynthesis") }
        if t.contains("touch") || t.contains("feel") { add("Touch") }
        if t.contains("taste") || t.contains("flavor") || t.contains("flavour") { add("Taste") }
        if t.contains("see") || t.contains("image") || t.contains("picture")
            || mediaKinds.contains("image") { add("Vision") }
        if t.contains("smell") || t.contains("scent") { add("Smell") }
        if t.contains("sound") || t.contains("hear") || t.contains("music")
            || mediaKinds.contains("audio") { add("Sound") }
        if working.isEmpty { add("Vision"); add("Sound") }
        let ordered = ladder.filter { working.contains($0) }
        let mathNames = Set(ladder.prefix(6))
        let solution = ordered.contains(where: { mathNames.contains($0) }) ? "math"
            : !mediaKinds.isEmpty ? "media"
            : ordered.contains(where: { ["Touch", "Taste", "Vision", "Smell", "Sound"].contains($0) })
                ? "sensory" : "grammar"

        let trace: [TraceGroup] = [
            TraceGroup(stage: "buoyancy", simultaneous: false,
                nodes: ["Master Buoyancy Reflex Pendulum Logic Sentience Journal Node"]),
            TraceGroup(stage: "foundation-reflex-performance", simultaneous: true,
                nodes: ["Verification", "Allocation", "Outbound"]),
            TraceGroup(stage: "natural-tools", simultaneous: true, nodes: tools),
            TraceGroup(stage: "emotional-states", simultaneous: true,
                nodes: hits.map(\.0)),
            TraceGroup(stage: "frp-63-checks", simultaneous: false,
                nodes: ["Verification"]),
            TraceGroup(stage: "data-kind", simultaneous: true,
                nodes: ["Inbound Integer, String or Both",
                        "Outbound Integer, String or Both"]),
            TraceGroup(stage: "natural-order", simultaneous: true, nodes: ordered),
            TraceGroup(stage: "reflex-solution", simultaneous: false,
                nodes: ["AI Output Prompt"]),
            TraceGroup(stage: "learned-shell64", simultaneous: false,
                nodes: ["Sentience Journal"]),
        ]
        var instances: [Instance] = []
        func spawn(_ order: String, _ parent: Int?) -> Int {
            let id = instances.count
            instances.append(Instance(id: id, order: order, parent: parent))
            if let parent { instances[parent].children.append(id) }
            return id
        }
        let root = spawn("buoyancy-shell", nil)
        for phase in ["Foundation", "Reflex", "Performance"] {
            _ = spawn(phase, root)
        }
        for tool in tools {
            let ti = spawn("tool:\(tool)", root)
            for ph in ["Verification", "Allocation", "Inbound", "Outbound"] {
                _ = spawn(ph, ti)
            }
        }
        for hit in hits { _ = spawn("emotion:\(hit.0)", root) }
        _ = spawn("frp-63-checks", root)
        _ = spawn("data-kind:\(kind)", root)
        var prev = root
        for name in ordered { prev = spawn("order:\(name)", prev) }
        _ = spawn("solution:\(solution)", prev)
        _ = spawn("learned-shell64-state", root)
        return Result(instances: instances, trace: trace,
                      buoyancyTrue: abs(pole) < 0.2,
                      buoyancyAngle: angle,
                      emotionAccents: hits.map(\.0), emotionPole: pole,
                      dataKind: kind, ladderWorking: ordered,
                      checksTotal: 63 * unitCount, solution: solution,
                      learnedStates: tools.count + ordered.count)
    }

    /// Ash Canvas data mapping (web mirror mapCanvas): sculpted nodes
    /// -> tool loads, shell links -> buoyancy weights, emo socket ->
    /// emotional accent; executes through the same order, session-
    /// scoped, mingles via socket research, condenses journal/native.
    public static func mapCanvas(toolLoad: [String: Int],
                                 shell: (geo: Double, mar: Double, aero: Double),
                                 sockets: [String],
                                 nodeCount: Int, linkCount: Int) -> Result {
        let toolsText = toolLoad.map { "\($0.value)x\($0.key)" }
            .joined(separator: " ")
        let prompt = "Ash Canvas map: \(nodeCount) nodes, \(linkCount) links, tools \(toolsText)"
            + (sockets.contains("emo") ? " feel happy wonder" : "")
        return execute(prompt, units: max(1, nodeCount))
    }

    /// Double-tagged isolated layers + Ash node-block parse
    /// (dartide / leatr-tutorial structure).
    public struct AshParse: Sendable {
        public let outer: [String]; public let inner: [String]
        public let poly: [String]; public let net: [String]
        public let nodeNames: [String]
        public var isolated: Bool { !outer.isEmpty && !inner.isEmpty }
    }
    public static func parseAsh(_ src: String) -> AshParse {
        func grab(_ pattern: String) -> [String] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            let ns = src as NSString
            return re.matches(in: src, range: NSRange(location: 0, length: ns.length))
                .compactMap { $0.numberOfRanges > 1
                    ? ns.substring(with: $0.range(at: 1))
                        .trimmingCharacters(in: .whitespaces) : nil }
        }
        return AshParse(
            outer: grab(#"\{\{([^}]+)\}\}"#),
            inner: grab(#"\[\[([^\]]+)\]\]"#),
            poly: grab(#"\[poly:\s*([^\]]+)\]"#),
            net: grab(#"\[net:\s*([^\]]+)\]"#),
            nodeNames: grab(#"\(([A-Za-z][A-Za-z0-9_]*)\)\s*:-:\s*\{"#))
    }
}

public extension Notification.Name {
    /// userInfo["trace"]: [AshOrder.TraceGroup] — 3D tree executes it.
    static let ashOrderExecution = Notification.Name("autumn.ashOrderExecution")
}
