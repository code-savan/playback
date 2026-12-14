import Foundation

/// Finds and downloads subtitles from the web through official APIs:
/// OpenSubtitles.com (largest catalogue, exact matches by file fingerprint) and SubDL (old Subscene library).
/// Playback's own keys are added to the app when it is built (Support/Secrets.plist), so people never see them.

struct SubtitleResult: Identifiable, Hashable {
    enum Source: String { case openSubtitles = "OpenSubtitles", subdl = "SubDL" }
    let id: String
    let source: Source
    let release: String
    let language: String        // ISO 639-1, lower case
    let downloads: Int?
    let exactMatch: Bool        // matched this exact file's fingerprint: timing will line up
    let hearingImpaired: Bool
    let ref: String             // file id (OpenSubtitles) or download path (SubDL)
    var title: String? = nil    // the film or show the library filed it under
}

struct SubtitleQuery {
    var title: String
    var year: String?
    var season: Int?
    var episode: Int?
    var language: String        // ISO 639-1
    var fileHash: String?
    var fileSize: Int64?
}

enum SubtitleSearchError: LocalizedError {
    case noKeys, badKey(String), quota(String), message(String)
    var errorDescription: String? {
        switch self {
        case .noKeys: return "Online search isn't set up in this copy of Playback."
        case .badKey(let s): return "\(s) isn't answering right now. Try again later."
        case .quota(let s): return s
        case .message(let s): return s
        }
    }
}

enum SubtitleKeys {
    private static let d = UserDefaults.standard
    /// A key shipped inside the app (Info.plist) is used when the person hasn't added their own.
    static var openSubtitles: String {
        get { nonEmpty(d.string(forKey: "openSubtitlesKey")) ?? nonEmpty(Bundle.main.object(forInfoDictionaryKey: "PBOpenSubtitlesKey") as? String) ?? "" }
        set { d.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "openSubtitlesKey") }
    }
    static var subdl: String {
        get { nonEmpty(d.string(forKey: "subdlKey")) ?? nonEmpty(Bundle.main.object(forInfoDictionaryKey: "PBSubDLKey") as? String) ?? "" }
        set { d.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "subdlKey") }
    }
    static var any: Bool { !openSubtitles.isEmpty || !subdl.isEmpty }
    private static func nonEmpty(_ s: String?) -> String? { (s?.isEmpty ?? true) ? nil : s }
}

enum SubtitleSearch {
    static let userAgent = "Playback v1.0"

    /// Searches every source that has a key; exact matches first, then most downloaded.
    static func search(_ q: SubtitleQuery) async throws -> [SubtitleResult] {
        guard SubtitleKeys.any else { throw SubtitleSearchError.noKeys }
        var results: [SubtitleResult] = []
        var firstError: Error?
        await withTaskGroup(of: Result<[SubtitleResult], Error>.self) { g in
            if !SubtitleKeys.openSubtitles.isEmpty { g.addTask { await Result(catching: { try await OpenSubtitles.search(q) }) } }
            if !SubtitleKeys.subdl.isEmpty { g.addTask { await Result(catching: { try await SubDL.search(q) }) } }
            for await r in g {
                switch r {
                case .success(let list): results += list
                case .failure(let e): firstError = firstError ?? e
                }
            }
        }
        if results.isEmpty, let firstError { throw firstError }
        // "Carrie" also finds "The Carrie Diaries": when some results are filed under exactly the title
        // searched for, drop the ones filed under a different one.
        let want = normalize(q.title)
        if results.contains(where: { $0.title.map(normalize) == want }) {
            results.removeAll { r in r.title.map { normalize($0) != want } ?? false }
        }
        return results.sorted {
            if $0.exactMatch != $1.exactMatch { return $0.exactMatch }
            return ($0.downloads ?? 0) > ($1.downloads ?? 0)
        }
    }

    /// Downloads a result and saves it next to the video (or in Application Support if that folder is read-only).
    /// Returns the saved subtitle file.
    static func download(_ r: SubtitleResult, for video: URL, episode: (Int, Int)?) async throws -> URL {
        let (data, ext) = r.source == .openSubtitles
            ? (try await OpenSubtitles.download(fileID: r.ref), "srt")
            : try await SubDL.download(path: r.ref, episode: episode)
        return try save(data, for: video, language: r.language, ext: ext)
    }

    /// Saves subtitle text next to the video (or in Application Support if that folder is read-only).
    static func save(_ data: Data, for video: URL, language: String, ext: String) throws -> URL {
        let base = video.deletingPathExtension().lastPathComponent
        for dir in [video.deletingLastPathComponent(), fallbackFolder()] {
            var dest = dir.appendingPathComponent("\(base).\(language).\(ext)")
            var n = 2
            while FileManager.default.fileExists(atPath: dest.path) {
                dest = dir.appendingPathComponent("\(base).\(language).\(n).\(ext)"); n += 1
            }
            if (try? data.write(to: dest, options: .atomic)) != nil { return dest }
        }
        throw SubtitleSearchError.message("Couldn't save the subtitle file.")
    }

    static func normalize(_ s: String) -> String {
        var t = s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        t = String(t.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }.map(Character.init))
        if t.hasPrefix("the ") { t.removeFirst(4) }
        return t.split(separator: " ").joined(separator: " ")
    }

    private static func fallbackFolder() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Playback/Subtitles", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: Shared helpers

    static func get(_ url: URL, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        return try await send(req)
    }

    static func send(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw SubtitleSearchError.message("No answer from the server.") }
        return (data, http)
    }

    /// OpenSubtitles' fingerprint: file size plus the 64-bit sums of the first and last 64 KB.
    static func fileHash(_ url: URL) -> (hash: String, size: Int64)? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let chunk = 65536
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value,
              size >= Int64(chunk) * 2 else { return nil }
        func sum(_ d: Data) -> UInt64 {
            d.withUnsafeBytes { raw in
                var s: UInt64 = 0
                for i in stride(from: 0, to: raw.count - 7, by: 8) { s &+= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)) }
                return s
            }
        }
        let head = h.readData(ofLength: chunk)
        h.seek(toFileOffset: UInt64(size) - UInt64(chunk))
        let tail = h.readData(ofLength: chunk)
        let total = UInt64(size) &+ sum(head) &+ sum(tail)
        return (String(format: "%016llx", total), size)
    }

    /// Unzips an archive and returns the subtitle file inside it that fits best.
    static func pickFromZip(_ zip: Data, episode: (Int, Int)?) throws -> (Data, String) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pb-sub-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let zipURL = tmp.appendingPathComponent("s.zip")
        try zip.write(to: zipURL)
        let out = tmp.appendingPathComponent("x", isDirectory: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zipURL.path, out.path]
        try p.run(); p.waitUntilExit()
        let files = (FileManager.default.enumerator(at: out, includingPropertiesForKeys: [.fileSizeKey])?.allObjects as? [URL] ?? [])
            .filter { ["srt", "vtt", "ass", "ssa"].contains($0.pathExtension.lowercased()) }
        guard !files.isEmpty else { throw SubtitleSearchError.message("The download had no subtitle file in it.") }
        func size(_ u: URL) -> Int { (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        var pool = files
        if let (s, e) = episode {
            let tag = String(format: "s%02de%02d", s, e)
            let alt = "\(s)x\(String(format: "%02d", e))"
            let hit = files.filter { let n = $0.lastPathComponent.lowercased(); return n.contains(tag) || n.contains(alt) }
            if !hit.isEmpty { pool = hit }
        }
        // SRT plays on both engines; prefer it over styled formats.
        let srt = pool.filter { $0.pathExtension.lowercased() == "srt" }
        let best = (srt.isEmpty ? pool : srt).max { size($0) < size($1) }!
        return (try Data(contentsOf: best), best.pathExtension.lowercased())
    }
}

// MARK: - OpenSubtitles.com

enum OpenSubtitles {
    static let base = "https://api.opensubtitles.com/api/v1"

    static func search(_ q: SubtitleQuery) async throws -> [SubtitleResult] {
        // The API wants parameters sorted and lower-case; otherwise it redirects.
        var p: [(String, String)] = [("languages", q.language.lowercased()), ("query", q.title.lowercased())]
        if let s = q.season { p.append(("season_number", String(s))) }
        if let e = q.episode { p.append(("episode_number", String(e))) }
        if let h = q.fileHash { p.append(("moviehash", h)) }
        if let y = q.year, q.season == nil { p.append(("year", y)) }
        p.sort { $0.0 < $1.0 }
        var c = URLComponents(string: base + "/subtitles")!
        c.queryItems = p.map { URLQueryItem(name: $0.0, value: $0.1) }
        let (data, http) = try await SubtitleSearch.get(c.url!, headers: ["Api-Key": SubtitleKeys.openSubtitles, "Accept": "application/json"])
        try check(http, data)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let items = json?["data"] as? [[String: Any]] ?? []
        return items.compactMap { item in
            guard let a = item["attributes"] as? [String: Any],
                  let file = (a["files"] as? [[String: Any]])?.first,
                  let fid = file["file_id"] as? Int else { return nil }
            let release = (a["release"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (file["file_name"] as? String) ?? "Subtitle"
            let fd = a["feature_details"] as? [String: Any]
            let title = (fd?["parent_title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (fd?["title"] as? String)
            return SubtitleResult(id: "os-\(fid)", source: .openSubtitles, release: release,
                                  language: (a["language"] as? String ?? q.language).lowercased(),
                                  downloads: a["download_count"] as? Int,
                                  exactMatch: a["moviehash_match"] as? Bool ?? false,
                                  hearingImpaired: a["hearing_impaired"] as? Bool ?? false,
                                  ref: String(fid), title: title)
        }
    }

    static func download(fileID: String) async throws -> Data {
        var req = URLRequest(url: URL(string: base + "/download")!, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue(SubtitleSearch.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(SubtitleKeys.openSubtitles, forHTTPHeaderField: "Api-Key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["file_id": Int(fileID) ?? 0, "sub_format": "srt"])
        let (data, http) = try await SubtitleSearch.send(req)
        try check(http, data)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let link = (json["link"] as? String).flatMap(URL.init(string:)) else {
            throw SubtitleSearchError.message("OpenSubtitles didn't send a download link.")
        }
        let (file, fh) = try await SubtitleSearch.get(link)
        guard fh.statusCode == 200, !file.isEmpty else { throw SubtitleSearchError.message("The subtitle download failed.") }
        return file
    }

    private static func check(_ http: HTTPURLResponse, _ data: Data) throws {
        switch http.statusCode {
        case 200..<300: return
        case 401, 403: throw SubtitleSearchError.badKey("OpenSubtitles")
        case 406, 429:
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw SubtitleSearchError.quota(msg ?? "OpenSubtitles' free downloads for today are used up. They reset at midnight UTC.")
        default: throw SubtitleSearchError.message("OpenSubtitles had a problem (\(http.statusCode)). Try again in a moment.")
        }
    }
}

// MARK: - SubDL

enum SubDL {
    static func search(_ q: SubtitleQuery) async throws -> [SubtitleResult] {
        var c = URLComponents(string: "https://api.subdl.com/api/v1/subtitles")!
        var items = [
            URLQueryItem(name: "api_key", value: SubtitleKeys.subdl),
            URLQueryItem(name: "film_name", value: q.title),
            URLQueryItem(name: "languages", value: code(q.language)),
            URLQueryItem(name: "subs_per_page", value: "30"),
            URLQueryItem(name: "type", value: q.season == nil ? "movie" : "tv"),
        ]
        if let s = q.season { items.append(URLQueryItem(name: "season_number", value: String(s))) }
        if let e = q.episode { items.append(URLQueryItem(name: "episode_number", value: String(e))) }
        if let y = q.year, q.season == nil { items.append(URLQueryItem(name: "year", value: y)) }
        c.queryItems = items
        let (data, http) = try await SubtitleSearch.get(c.url!)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if http.statusCode == 401 || http.statusCode == 403 { throw SubtitleSearchError.badKey("SubDL") }
        guard http.statusCode == 200, let json else { throw SubtitleSearchError.message("SubDL had a problem (\(http.statusCode)).") }
        if json["status"] as? Bool == false {
            let msg = (json["error"] as? String) ?? ""
            if msg.lowercased().contains("key") { throw SubtitleSearchError.badKey("SubDL") }
            return []   // "can't find movie or tv"
        }
        let subs = json["subtitles"] as? [[String: Any]] ?? []
        let title = (json["results"] as? [[String: Any]])?.first?["name"] as? String
        return subs.compactMap { s in
            guard let path = s["url"] as? String else { return nil }
            let release = (s["release_name"] as? String) ?? (s["name"] as? String) ?? "Subtitle"
            return SubtitleResult(id: "sd-\(path)", source: .subdl, release: release, language: q.language,
                                  downloads: nil, exactMatch: false,
                                  hearingImpaired: (s["hi"] as? Bool) ?? ((s["hi"] as? Int) == 1),
                                  ref: path, title: title)
        }
    }

    static func download(path: String, episode: (Int, Int)?) async throws -> (Data, String) {
        let full = path.hasPrefix("http") ? path : "https://dl.subdl.com" + (path.hasPrefix("/") ? path : "/" + path)
        guard let url = URL(string: full) else { throw SubtitleSearchError.message("Bad download link.") }
        let (data, http) = try await SubtitleSearch.get(url)
        guard http.statusCode == 200, !data.isEmpty else { throw SubtitleSearchError.message("The SubDL download failed (\(http.statusCode)).") }
        return try SubtitleSearch.pickFromZip(data, episode: episode)
    }

    /// SubDL's language codes are upper case, with a few of its own.
    private static func code(_ iso: String) -> String {
        switch iso.lowercased() {
        case "pt-br": return "BR_PT"
        case "zh-cn", "zh": return "ZH"
        case "zh-tw": return "ZH_BG"
        default: return iso.prefix(2).uppercased()
        }
    }
}

extension Result where Failure == Error {
    init(catching body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}
