import Foundation

/// Swift port of web `js/shell64-decoder.js` (.s64c exact condensed
/// profile): header parse, packed Tool Radian state unpack, rANS
/// dictionary decode. Bounded sample decoding for Ergo steering —
/// decoded-index lookup, not inference (same honest boundary as web).
public enum Shell64Decoder {
    public struct DecodedState: Equatable {
        public var state: UInt64
        public var tool: String
        public var field: Bool
        public var kind: String
        public var angleDegrees: Double
        public var sign: Int
        public var mag: Int
        public var illegal: Bool
        public var text: String
    }
    public enum DecodeError: Error { case badMagic, truncated, badHeader, badModel }

    private static let magic: [UInt8] = [0x53, 0x36, 0x34, 0x52, 0x56, 0x43, 0x00, 0x01]
    private static let tools = Array("mpehskr")
    private static let kindText = ["d", "d-", "d+", "db"]
    private static let totalFreq = 1 << 24

    public static func headerLength(_ bytes: [UInt8]) throws -> Int {
        guard bytes.count >= 16 else { throw DecodeError.truncated }
        guard Array(bytes[0..<8]) == magic else { throw DecodeError.badMagic }
        var h: UInt64 = 0
        for i in 0..<8 { h |= UInt64(bytes[8 + i]) << (8 * i) }
        guard h <= UInt64(Int.max) else { throw DecodeError.badHeader }
        return Int(h)
    }

    public static func parseHeader(_ bytes: [UInt8]) throws -> [String: Any] {
        let h = try headerLength(bytes)
        guard bytes.count >= 16 + h else { throw DecodeError.truncated }
        let json = Data(bytes[16..<(16 + h)])
        guard let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              obj["tensors"] != nil else { throw DecodeError.badHeader }
        return obj
    }

    public static func unpackStates(_ bytes: [UInt8], count n: Int, bits: Int) throws -> [UInt64] {
        let need = (n * bits + 7) / 8
        guard bytes.count >= need, bits > 0, bits <= 56 else { throw DecodeError.truncated }
        var out: [UInt64] = []
        out.reserveCapacity(n)
        for j in 0..<n {
            let bitPos = j * bits
            let bytePos = bitPos >> 3
            let shift = bitPos & 7
            var v: UInt64 = 0
            let span = (bits + shift + 7) / 8
            for k in stride(from: span - 1, through: 0, by: -1) {
                v = (v << 8) | UInt64(bytePos + k < bytes.count ? bytes[bytePos + k] : 0)
            }
            let mask: UInt64 = bits >= 64 ? .max : ((1 << bits) - 1)
            out.append((v >> shift) & mask)
        }
        return out
    }

    public static func decodeState(_ state: UInt64, rule: [String: Any],
                                   toolLetter: String) -> DecodedState {
        func intVal(_ k: String, _ d: Int) -> Int {
            (rule[k] as? NSNumber)?.intValue ?? d
        }
        let ab = intVal("angle_bits", 0)
        let prec = intVal("prec", 0)
        let lim = 45 * Int(pow(10.0, Double(prec)))
        let bands = max(1, intVal("bands", 1))
        let toolCode = Int((state >> (ab + 3)) % 8)
        let field = ((state >> (ab + 2)) % 2) == 1
        let kind = Int((state >> ab) % 4)
        let angleUnits = Int(state % UInt64(1 << max(ab, 0))) - lim
        let units = abs(angleUnits)
        let roleCode = tools.firstIndex(of: toolLetter.first ?? "m") ?? 0
        let zero = kind == 0 || (kind == 3 && angleUnits == 0)
        var illegal = units > lim
        var sign = 0, mag = 0
        if bands == 1 {
            if toolCode != roleCode || field { illegal = true }
            let step = max(1, intVal("step", 1))
            mag = units > 0 ? units / step + intVal("base", 1) - 1 : 0
            sign = (kind == 1 || kind == 3) ? 1 : 0
        } else {
            let ruleTools = (rule["tools"] as? [String]) ?? [toolLetter]
            let ti = ruleTools.firstIndex(of: String(tools[min(toolCode, 6)])) ?? -1
            if ti < 0 { illegal = true }
            let band = 4 * max(ti, 0) + (kind == 3 ? 1 : 0) + (field ? 2 : 0)
            mag = zero ? 0 : intVal("top", 0) - (band * lim + lim - units)
            sign = zero ? (kind == 3 ? 1 : 0) : (angleUnits < 0 ? 1 : 0)
        }
        let u = Int(pow(10.0, Double(prec)))
        var frac = String(units % max(u, 1))
        while frac.count < prec { frac = "0" + frac }
        let kindStr = kindText[kind] + (kind == 3 && angleUnits < 0 ? "-" : "")
        let text = "\(tools[min(toolCode, 6)])\(field ? "f" : "")\(kindStr)\(units / max(u, 1)).\(frac)"
        return DecodedState(state: state, tool: String(tools[min(toolCode, 6)]),
                            field: field, kind: kindStr,
                            angleDegrees: Double(angleUnits) / pow(10.0, Double(prec)),
                            sign: sign, mag: mag, illegal: illegal, text: text)
    }

    // MARK: rANS (constriction stream.stack.AnsCoder, PRECISION=24)
    public struct AnsModel { public var cum: [UInt32]; public var freq: [UInt32] }
    public static func buildModel(counts: [UInt64]) throws -> AnsModel {
        let k = counts.count
        guard k >= 2, k < totalFreq else { throw DecodeError.badModel }
        let total = counts.reduce(0.0) { $0 + Double($1) }
        guard total > 0 else { throw DecodeError.badModel }
        var normalization = 0.0
        let probs = counts.map { Double($0) / total }
        for p in probs { normalization += p }
        let scale = Double(totalFreq - k) / normalization
        var cum = [UInt32](repeating: 0, count: k + 1)
        var cumulative = 0.0
        for i in 0..<k {
            cum[i] = UInt32((cumulative * scale).rounded(.down)) + UInt32(i)
            cumulative += probs[i]
        }
        cum[k] = UInt32(totalFreq)
        var freq = [UInt32](repeating: 0, count: k)
        for i in 0..<k {
            freq[i] = cum[i + 1] - cum[i]
            guard freq[i] > 0 else { throw DecodeError.badModel }
        }
        return AnsModel(cum: cum, freq: freq)
    }

    public static func decodeAnsWords(_ words: [UInt32], model: AnsModel,
                                      count n: Int) -> (ids: [UInt32], empty: Bool) {
        let k = model.freq.count
        var ids: [UInt32] = []
        ids.reserveCapacity(n)
        var idx = words.count - 1
        var state: UInt64 = 0
        if idx >= 0 {
            state = UInt64(words[idx]); idx -= 1
            while state < 4_294_967_296 && idx >= 0 {
                state = (state << 32) | UInt64(words[idx]); idx -= 1
            }
        }
        for _ in 0..<n {
            let q = UInt32(state & 0xFFFFFF)
            var lo = 0, hi = k - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if model.cum[mid] <= q { lo = mid } else { hi = mid - 1 }
            }
            ids.append(UInt32(lo))
            state = (state >> 24) * UInt64(model.freq[lo]) + UInt64(q - model.cum[lo])
            if state < 4_294_967_296 && idx >= 0 {
                state = (state << 32) | UInt64(words[idx]); idx -= 1
            }
        }
        return (ids, state == 0 && idx < 0)
    }

    /// Bounded streaming sample: decode at most `maxSamples` states,
    /// in chunks, for compose steering. Never quotes sample text.
    public static func streamSamples(_ states: [DecodedState], chunkSize: Int = 8,
                                     maxSamples: Int = 64,
                                     onChunk: ([DecodedState]) -> Void) -> Int {
        var sent = 0
        var i = 0
        while i < states.count && sent < maxSamples {
            let end = min(i + chunkSize, states.count, sent + (maxSamples - sent) + i - sent)
            let chunk = Array(states[i..<min(end, i + chunkSize)])
            if chunk.isEmpty { break }
            onChunk(chunk)
            sent += chunk.count
            i += chunk.count
        }
        return sent
    }
}

/// Intuition concept record + adapter hook (web parity): attachment
/// analysis persists a concept record; generation stays with the
/// user's Intuition/FRAX tool — nothing here fakes generation.
public struct IntuitionConceptRecord: Codable, Identifiable {
    public var id: String
    public var ts: Double
    public var kind: String
    public var colors: [String]
    public var brightness: Double?
    public var edgeDensity: Double?
    public var width: Int
    public var height: Int
    public var concepts: [String]
    public var ocrText: String?
}
public enum IntuitionStore {
    private static let key = "autumn.intuition.conceptRecords.v1"
    public static func record(kind: String, colors: [String], brightness: Double?,
                              edgeDensity: Double?, width: Int, height: Int,
                              concepts: [String], ocrText: String?) -> IntuitionConceptRecord {
        let rec = IntuitionConceptRecord(
            id: UUID().uuidString, ts: Date().timeIntervalSince1970, kind: kind,
            colors: colors, brightness: brightness, edgeDensity: edgeDensity,
            width: width, height: height, concepts: concepts, ocrText: ocrText)
        var all = load()
        all.append(rec)
        if all.count > 100 { all = Array(all.suffix(100)) }
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: key)
        }
        return rec
    }
    public static func load() -> [IntuitionConceptRecord] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let all = try? JSONDecoder().decode([IntuitionConceptRecord].self, from: data)
        else { return [] }
        return all
    }
    /// Conditioning params for the Intuition adapter hook.
    public static func adapterParams(_ r: IntuitionConceptRecord) -> [String: Any] {
        ["palette": r.colors, "brightness": r.brightness ?? 0.5,
         "edgeDensity": r.edgeDensity ?? 0,
         "aspect": r.height > 0 ? Double(r.width) / Double(r.height) : 1,
         "concepts": r.concepts, "ocrText": r.ocrText ?? "",
         "generationAvailable": false]
    }
}

/// C1–C10 documentation conflicts awaiting user rulings (web parity,
/// docs/DOC_CONFLICTS_RULINGS.md). No ruling invented.
public enum DocConflicts {
    public static let all: [(id: String, title: String, operative: String)] = [
        ("C1", "Maritime vs Fluid naming", "Maritime (middle shell)"),
        ("C2", "Pendulum tool status", "Not in operative seven"),
        ("C3", "Shell order", "GEO / MAR / AERO"),
        ("C4", "Operative order", "Current code order"),
        ("C5", "Hammer vs Rock naming", "Hammer"),
        ("C6", "Seven-level angle", "±45° cap"),
        ("C7", "NPU/FRP mapping", "63 FRP checkpoints"),
        ("C8", "Kind notation d/db/f", "Current notation"),
        ("C9", "Example tagging", "Untagged examples operative"),
        ("C10", "Journal-only learning", "Journal + native index"),
    ]
}
