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
