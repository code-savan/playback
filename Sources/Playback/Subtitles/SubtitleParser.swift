import Foundation

struct SubtitleCue {
    let start: Double
    let end: Double
    let text: String
}

/// SRT and WebVTT reader for files Apple's player is showing.
/// (mpv files use mpv's own subtitle renderer, which also handles ASS styling and image subtitles.)
enum SubtitleParser {
    static func parse(url: URL) -> [SubtitleCue]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1)
        guard let text else { return nil }
        return parse(text)
    }

    static func parse(_ raw: String) -> [SubtitleCue] {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var cues: [SubtitleCue] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[ti].components(separatedBy: "-->")
            guard parts.count == 2, let s = time(parts[0]), let e = time(parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? "") else { continue }
            let body = lines[(ti + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            cues.append(SubtitleCue(start: s, end: e, text: clean(body)))
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// "00:01:02,345", "01:02.345", "1:02:03.4"
    static func time(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let comps = t.split(separator: ":").map(String.init)
        guard (2...3).contains(comps.count) else { return nil }
        var total = 0.0
        for c in comps {
            guard let v = Double(c) else { return nil }
            total = total * 60 + v
        }
        return total
    }

    /// Strips tags we don't style (<font>, {\an8}, VTT voice tags) but keeps line breaks.
    static func clean(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&nbsp;", with: " ")
        return out
    }

    /// Text visible at time t. `hint` speeds up sequential lookups during playback.
    static func text(in cues: [SubtitleCue], at t: Double, hint: inout Int) -> String {
        guard !cues.isEmpty else { return "" }
        if hint >= cues.count || hint < 0 || cues[hint].start > t { hint = 0 }
        // Binary search for the last cue starting at or before t.
        var lo = 0, hi = cues.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= t { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard found >= 0 else { return "" }
        hint = found
        var lines: [String] = []
        var i = found
        // Overlapping cues: collect any still showing.
        while i >= 0, i >= found - 4 {
            if cues[i].start <= t, t < cues[i].end { lines.insert(cues[i].text, at: 0) }
            i -= 1
        }
        return lines.joined(separator: "\n")
    }
}
