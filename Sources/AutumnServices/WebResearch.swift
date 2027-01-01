import Foundation

/// iOS web-research layer (web parity): Wikipedia REST search +
/// summary, public/no key, timeout-bounded, silent fallback to
/// local material. News prompts get a dated headlines query.
public enum WebResearch {
    public static func query(for prompt: String) -> String {
        let lc = prompt.lowercased()
        if lc.range(of: #"\b(news|headlines?|current events|latest)\b"#,
                    options: .regularExpression) != nil {
            var topic = prompt
            if let r = topic.range(of: #".*\b(?:news|headlines?)\b\s*(?:about|on|for)?\s*"#,
                                   options: [.regularExpression, .caseInsensitive]) {
                topic = String(topic[r.upperBound...])
            }
            topic = topic.trimmingCharacters(in: CharacterSet(charactersIn: " ?!."))
            let f = DateFormatter()
            f.dateFormat = "MMMM d yyyy"
            let date = f.string(from: Date())
            if topic.isEmpty || topic.lowercased() == "today" || topic.lowercased() == "tonight" {
                return "\(date) news headlines"
            }
            return "\(topic) news \(date)"
        }
        return prompt
    }

    /// Real dated headlines from the Wikipedia Current Events
    /// portal (today, falling back to yesterday), parsed from
    /// wikitext bullets. Public, no key, timeout-bounded.
    public static func fetchHeadlines() async -> [String] {
        for offset in [0, 1] {
            let d = Date().addingTimeInterval(-Double(offset) * 86400)
            let f = DateFormatter()
            f.dateFormat = "yyyy_MMMM_d"
            f.locale = Locale(identifier: "en_US_POSIX")
            let page = "Portal:Current_events/\(f.string(from: d))"
            guard let enc = page.addingPercentEncoding(
                    withAllowedCharacters: .urlQueryAllowed),
                  let url = URL(string:
                    "https://en.wikipedia.org/w/api.php?action=parse&prop=wikitext&format=json&origin=*&page=\(enc)")
            else { continue }
            var req = URLRequest(url: url, timeoutInterval: 8)
            req.setValue("Autumn-iOS/1.1 (LEATR)", forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let parse = obj["parse"] as? [String: Any],
                  let wikitext = parse["wikitext"] as? [String: Any],
                  let text = wikitext["*"] as? String
            else { continue }
            var out: [String] = []
            for line in text.split(separator: "\n") {
                if out.count >= 6 { break }
                var t = String(line)
                guard t.hasPrefix("*") else { continue }
                t = t.trimmingCharacters(in: CharacterSet(charactersIn: "* "))
                t = t.replacingOccurrences(
                    of: #"\[\[(?:[^\]|]*\|)?([^\]]+)\]\]"#,
                    with: "$1", options: .regularExpression)
                t = t.replacingOccurrences(
                    of: #"\[https?://[^\s\]]+\s*([^\]]*)\]"#,
                    with: "$1", options: .regularExpression)
                t = t.replacingOccurrences(of: "'''", with: "")
                    .replacingOccurrences(of: "''", with: "")
                    .replacingOccurrences(
                        of: "<[^>]+>", with: "",
                        options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                // Bullets end with a source link: "... routes. (Reuters)"
                t = t.replacingOccurrences(
                    of: #"\s*\([^()]*\)\s*$"#,
                    with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                if t.count >= 40,
                   t.contains(".") || t.contains("!") || t.contains("?") {
                    out.append(t)
                }
            }
            if !out.isEmpty { return out }
        }
        return []
    }

    public static func fetch(prompt: String) async -> [String] {
        let q = query(for: prompt)
        guard let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let searchURL = URL(string:
                "https://en.wikipedia.org/w/api.php?action=query&list=search&format=json&srlimit=3&srsearch=\(enc)")
        else { return [] }
        var req = URLRequest(url: searchURL, timeoutInterval: 8)
        req.setValue("Autumn-iOS/1.1 (LEATR)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = obj["query"] as? [String: Any],
              let results = query["search"] as? [[String: Any]]
        else { return [] }
        var texts: [String] = []
        for r in results.prefix(2) {
            guard let title = r["title"] as? String,
                  let tEnc = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let sumURL = URL(string:
                    "https://en.wikipedia.org/api/rest_v1/page/summary/\(tEnc)")
            else { continue }
            var sReq = URLRequest(url: sumURL, timeoutInterval: 8)
            sReq.setValue("Autumn-iOS/1.1 (LEATR)", forHTTPHeaderField: "User-Agent")
            if let (sData, sResp) = try? await URLSession.shared.data(for: sReq),
               (sResp as? HTTPURLResponse)?.statusCode == 200,
               let sObj = try? JSONSerialization.jsonObject(with: sData) as? [String: Any],
               let extract = sObj["extract"] as? String, !extract.isEmpty {
                texts.append(extract)
            }
        }
        return texts
    }
}
