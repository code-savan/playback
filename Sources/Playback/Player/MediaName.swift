import Foundation

/// Turns release file names into something a person would write:
/// "Carrie.S01E03.720p.10bit.WEBRip.x265-PSA" → title "Carrie", season 1, episode 3.
/// "@CC_x265.Pacific.Rim.2013.1080p.BrRip" → "Pacific Rim", 2013.
struct MediaName {
    let title: String
    var season: Int?
    var episode: Int?
    var year: String?

    init(_ raw: String) {
        var s = raw.replacingOccurrences(of: #"@[A-Za-z0-9_]+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[._\[\]\(\)]+"#, with: " ", options: .regularExpression)
        var cut = s.endIndex
        if let r = s.range(of: #"\b[Ss](\d{1,2}) ?[Ee](\d{1,3})\b"#, options: .regularExpression) {
            let digits = s[r].uppercased().dropFirst().split(separator: "E").map { Int($0.filter(\.isNumber)) }
            if digits.count == 2 { season = digits[0]; episode = digits[1] }
            cut = min(cut, r.lowerBound)
        }
        if let r = s.range(of: #"(?<=\S )(19|20)\d{2}\b"#, options: .regularExpression) {
            year = String(s[r])
            cut = min(cut, r.lowerBound)
        }
        let tags = #"\b(2160p|1080p|720p|576p|480p|4k|uhd|bluray|blu-ray|brrip|bdrip|webrip|web-dl|webdl|hdrip|hdtv|dvdrip|x264|x265|h264|h265|hevc|avc|10bit|hdr|hdr10|dv|aac|ac3|dts|yify|yts|rarbg|amzn|nf|dsnp|hmax|proper|repack|extended|remastered)\b"#
        if let r = s.range(of: tags, options: [.regularExpression, .caseInsensitive]) { cut = min(cut, r.lowerBound) }
        let t = s[..<cut].replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        title = t.isEmpty ? raw : t
    }
}
