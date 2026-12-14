import SwiftUI
import AppKit
#if canImport(Translation)
import Translation
#endif

/// "Find Subtitles" panel: search the web for this video's subtitles in any language, pick one,
/// and it is downloaded next to the video and shown straight away. On macOS 26 it can also write subtitles
/// itself by listening to the audio with Apple's on-device speech recognition, translated on the Mac if needed.
@MainActor
final class SubtitleFinderModel: ObservableObject {
    enum Phase: Equatable { case idle, searching, results, empty, failed(String), loading(String) }

    let video: URL
    @Published var title: String
    @Published var year: String
    @Published var season: String
    @Published var episode: String
    @Published var language: String { didSet { UserDefaults.standard.set(language, forKey: "subtitleLanguage") } }
    @Published var results: [SubtitleResult] = []
    @Published var phase: Phase = .idle
    @Published var generating = false               // showing the "Generate from the audio" page
    @Published var spokenList: [(id: String, name: String)] = []
    @Published var spoken = "" { didSet { if !spoken.isEmpty { UserDefaults.standard.set(spoken, forKey: "spokenLanguage") } } }
    @Published var stage: SubtitleGenerator.Stage?
    @Published var genError: String?

    let onLoad: (URL) -> Void
    let onClose: () -> Void
    private var hash: (hash: String, size: Int64)?
    private var genTask: Task<Void, Never>?

    init(video: URL, onLoad: @escaping (URL) -> Void, onClose: @escaping () -> Void) {
        self.video = video
        self.onLoad = onLoad
        self.onClose = onClose
        let n = MediaName(video.deletingPathExtension().lastPathComponent)
        title = n.title
        year = n.year ?? ""
        season = n.season.map(String.init) ?? ""
        episode = n.episode.map(String.init) ?? ""
        language = UserDefaults.standard.string(forKey: "subtitleLanguage") ?? SubtitleLanguages.systemDefault
        generating = !SubtitleKeys.any && SubtitleGenerator.isAvailable
        if generating { loadSpoken() }
    }

    var isEpisode: Bool { !season.isEmpty || !episode.isEmpty }

    func search() {
        guard SubtitleKeys.any else { phase = .failed(SubtitleSearchError.noKeys.localizedDescription); return }
        phase = .searching
        results = []
        let video = video
        Task {
            if hash == nil { hash = await Task.detached { SubtitleSearch.fileHash(video) }.value }
            let q = SubtitleQuery(title: title.trimmingCharacters(in: .whitespaces),
                                  year: year.isEmpty ? nil : year,
                                  season: Int(season), episode: Int(episode),
                                  language: language, fileHash: hash?.hash, fileSize: hash?.size)
            do {
                let r = try await SubtitleSearch.search(q)
                results = r
                phase = r.isEmpty ? .empty : .results
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func use(_ r: SubtitleResult) {
        phase = .loading(r.id)
        let ep: (Int, Int)? = Int(season).flatMap { s in Int(episode).map { (s, $0) } }
        Task {
            do {
                let file = try await SubtitleSearch.download(r, for: video, episode: ep)
                onLoad(file)
                onClose()
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Generate from the audio

    func openGenerate() { generating = true; loadSpoken() }

    func closeGenerate() {
        cancelGenerate()
        generating = false
        if phase == .idle { search() }
    }

    private func loadSpoken() {
        guard spokenList.isEmpty else { return }
        Task {
            let list = await SubtitleGenerator.spokenLanguages()
            spokenList = list
            if spoken.isEmpty { spoken = SubtitleGenerator.defaultSpoken(in: list) ?? "" }
        }
    }

    var spokenName: String { spokenList.first { $0.id == spoken }?.name ?? spoken }
    private var spokenCode: String { Locale(identifier: spoken).languageCode ?? "en" }
    /// True when the chosen subtitle language differs from the spoken one, so the text gets translated.
    var needsTranslation: Bool { !spoken.isEmpty && String(language.prefix(2)) != spokenCode }

    func generate() {
        guard #available(macOS 26, *), !spoken.isEmpty, genTask == nil else { return }
        genError = nil
        stage = .reading(0)
        let video = video, spoken = spoken
        genTask = Task {
            do {
                let cues = try await SubtitleGenerator.transcribe(video, spoken: spoken) { s in
                    Task { @MainActor [weak self] in if self?.genTask != nil { self?.stage = s } }
                }
                if needsTranslation {
                    stage = .translating
                    await translate(cues, from: spoken)
                } else {
                    finish(cues, code: spokenCode)
                }
            } catch is CancellationError {
                stage = nil
            } catch {
                stage = nil
                genError = error.localizedDescription
                genTask = nil
            }
        }
    }

    func cancelGenerate() {
        genTask?.cancel()
        genTask = nil
        stage = nil
    }

    /// Translates on the Mac with Apple's Translation. Works when the language pair is downloaded
    /// (System Settings → General → Language & Region → Translation Languages); otherwise keeps the spoken language.
    @available(macOS 26, *)
    private func translate(_ cues: [SubtitleGenerator.Cue], from spoken: String) async {
        let source = Locale.Language(identifier: spoken), target = Self.translationLanguage(language)
        let name = SubtitleLanguages.name(language)
        switch await LanguageAvailability().status(from: source, to: target) {
        case .unsupported:
            return finish(cues, code: spokenCode, note: "Apple can't translate into \(name) yet, so these are in \(spokenName).")
        case .supported:
            return finish(cues, code: spokenCode, note: "To translate into \(name), add it in System Settings → General → Language & Region → Translation Languages, then generate again. For now these are in \(spokenName).")
        default: break
        }
        let session = TranslationSession(installedSource: source, target: target)
        let requests = cues.enumerated().map {
            TranslationSession.Request(sourceText: $0.element.text.replacingOccurrences(of: "\n", with: " "), clientIdentifier: String($0.offset))
        }
        do {
            var out = cues
            for r in try await session.translations(from: requests) {
                if let id = r.clientIdentifier, let i = Int(id), i < out.count { out[i].text = SubtitleGenerator.twoLines(r.targetText) }
            }
            finish(out, code: language)
        } catch {
            finish(cues, code: spokenCode, note: "Couldn't translate into \(name), so these are in \(spokenName).")
        }
    }

    private func finish(_ cues: [SubtitleGenerator.Cue], code: String, note: String? = nil) {
        genTask = nil
        do {
            let file = try SubtitleSearch.save(Data(SubtitleGenerator.srt(cues).utf8), for: video, language: code, ext: "srt")
            stage = nil
            onLoad(file)
            if let note { genError = note } else { onClose() }
        } catch {
            stage = nil
            genError = error.localizedDescription
        }
    }

    /// Our subtitle language codes as the Translation framework wants them.
    @available(macOS 13, *)
    static func translationLanguage(_ code: String) -> Locale.Language {
        switch code {
        case "zh-cn": return Locale.Language(identifier: "zh-Hans")
        case "zh-tw": return Locale.Language(identifier: "zh-Hant")
        case "pt-br": return Locale.Language(identifier: "pt-BR")
        default: return Locale.Language(identifier: code)
        }
    }
}

enum SubtitleLanguages {
    static let all: [(code: String, name: String)] = [
        ("en", "English"), ("fr", "French"), ("es", "Spanish"), ("pt", "Portuguese"), ("pt-br", "Portuguese (Brazil)"),
        ("de", "German"), ("it", "Italian"), ("nl", "Dutch"), ("sv", "Swedish"), ("no", "Norwegian"), ("da", "Danish"),
        ("fi", "Finnish"), ("pl", "Polish"), ("cs", "Czech"), ("ro", "Romanian"), ("hu", "Hungarian"), ("el", "Greek"),
        ("tr", "Turkish"), ("ru", "Russian"), ("uk", "Ukrainian"), ("ar", "Arabic"), ("he", "Hebrew"), ("fa", "Persian"),
        ("hi", "Hindi"), ("bn", "Bengali"), ("id", "Indonesian"), ("ms", "Malay"), ("vi", "Vietnamese"), ("th", "Thai"),
        ("zh-cn", "Chinese (Simplified)"), ("zh-tw", "Chinese (Traditional)"), ("ja", "Japanese"), ("ko", "Korean"),
        ("sw", "Swahili"), ("yo", "Yoruba"), ("ha", "Hausa"), ("ig", "Igbo"),
    ]
    static var systemDefault: String {
        let code = Locale.preferredLanguages.first.map { String($0.prefix(2)).lowercased() } ?? "en"
        return all.contains { $0.code == code } ? code : "en"
    }
    static func name(_ code: String) -> String { all.first { $0.code == code }?.name ?? code.uppercased() }
}

struct SubtitleFinderView: View {
    @ObservedObject var m: SubtitleFinderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(m.generating ? "Generate Subtitles" : "Find Subtitles").font(.system(size: 17, weight: .semibold))
                Spacer()
                if SubtitleGenerator.isAvailable && m.stage == nil {
                    Button(m.generating ? "Search online" : "Generate from audio") {
                        m.generating ? m.closeGenerate() : m.openGenerate()
                    }
                    .buttonStyle(.plain).foregroundColor(PB.amber).font(.system(size: 12, weight: .medium))
                }
            }
            if m.generating { generatePage } else { searchBar; resultsArea }
            HStack {
                Spacer()
                if m.stage != nil {
                    Button("Stop") { m.cancelGenerate() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("Close") { m.cancelGenerate(); m.onClose() }.keyboardShortcut(.cancelAction)
                }
                if m.generating && m.stage == nil {
                    Button("Generate") { m.generate() }.keyboardShortcut(.defaultAction).disabled(m.spoken.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 560, height: 460)
        .onAppear { if !m.generating { m.search() } }
    }

    // MARK: Generate

    private var generatePage: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Your Mac listens to the video and writes the subtitles, using Apple's built-in speech recognition. Nothing is uploaded. A two-hour film takes a few minutes.")
                .font(.system(size: 12)).foregroundColor(PB.dim).fixedSize(horizontal: false, vertical: true)
            labelled("Spoken in") {
                Picker("", selection: $m.spoken) {
                    ForEach(m.spokenList, id: \.id) { Text($0.name).tag($0.id) }
                }
                .labelsHidden().fixedSize().frame(width: 240, alignment: .leading).disabled(m.stage != nil || m.spokenList.isEmpty)
            }
            labelled("Subtitles in") {
                Picker("", selection: $m.language) {
                    ForEach(SubtitleLanguages.all, id: \.code) { Text($0.name).tag($0.code) }
                }
                .labelsHidden().fixedSize().frame(width: 240, alignment: .leading).disabled(m.stage != nil)
            }
            if m.needsTranslation {
                Text("Translated from \(m.spokenName) on your Mac. The first time, macOS may ask to download the language.")
                    .font(.system(size: 11)).foregroundColor(PB.faint).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let st = m.stage { progress(st) }
            if let e = m.genError {
                Text(e).font(.system(size: 12)).foregroundColor(PB.amber).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func labelled<V: View>(_ title: String, @ViewBuilder _ content: () -> V) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 12.5, weight: .medium)).frame(width: 90, alignment: .leading)
            content()
            Spacer()
        }
    }

    private func progress(_ st: SubtitleGenerator.Stage) -> some View {
        let (label, value): (String, Double?) = {
            switch st {
            case .preparing(let p): return ("Getting Apple's \(m.spokenName) speech files (one time only)…", p)
            case .reading(let p): return ("Reading the sound…", p)
            case .listening(let p): return ("Listening and writing…", p)
            case .translating: return ("Translating to \(SubtitleLanguages.name(m.language))…", nil)
            }
        }()
        return VStack(alignment: .leading, spacing: 6) {
            if let value { ProgressView(value: min(1, max(0, value))).tint(PB.amber) }
            else { ProgressView().progressViewStyle(.linear).tint(PB.amber) }
            Text(label).font(.system(size: 11.5)).foregroundColor(PB.dim)
        }
    }

    // MARK: Search

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Movie or show", text: $m.title).textFieldStyle(.roundedBorder)
                    .onSubmit { m.search() }
                if m.isEpisode {
                    small("S", $m.season); small("E", $m.episode)
                } else {
                    TextField("Year", text: $m.year).textFieldStyle(.roundedBorder).frame(width: 58).onSubmit { m.search() }
                }
            }
            HStack(spacing: 8) {
                Picker("", selection: $m.language) {
                    ForEach(SubtitleLanguages.all, id: \.code) { Text($0.name).tag($0.code) }
                }
                .labelsHidden().frame(width: 200)
                .onChange(of: m.language) { _ in m.search() }
                Spacer()
                Button("Search") { m.search() }.keyboardShortcut(.defaultAction)
                    .disabled(m.title.trimmingCharacters(in: .whitespaces).isEmpty || m.phase == .searching)
            }
        }
    }

    private func small(_ label: String, _ text: Binding<String>) -> some View {
        HStack(spacing: 3) {
            Text(label).font(.system(size: 11, weight: .semibold)).foregroundColor(PB.dim)
            TextField("", text: text).textFieldStyle(.roundedBorder).frame(width: 40).onSubmit { m.search() }
        }
    }

    @ViewBuilder private var resultsArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.04))
            switch m.phase {
            case .searching: VStack(spacing: 10) { ProgressView().controlSize(.small); note("Searching…") }
            case .empty: fallback("Nothing in \(SubtitleLanguages.name(m.language)) for this title.\nTry another spelling or language.")
            case .failed(let msg): fallback(msg)
            case .idle: note("")
            case .results, .loading:
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(m.results) { row($0) }
                    }.padding(6)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func fallback(_ s: String) -> some View {
        VStack(spacing: 4) {
            note(s)
            if SubtitleGenerator.isAvailable {
                Button("Generate them from the audio instead") { m.openGenerate() }
                    .buttonStyle(.plain).foregroundColor(PB.amber).font(.system(size: 12, weight: .medium))
            }
        }
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.system(size: 12)).foregroundColor(PB.dim).multilineTextAlignment(.center).padding(24)
    }

    private func row(_ r: SubtitleResult) -> some View {
        let loading = m.phase == .loading(r.id)
        return Button { m.use(r) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.release).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 6) {
                        if r.exactMatch { tag("Exact match", PB.amber) }
                        if r.hearingImpaired { tag("CC", PB.dim) }
                        Text(meta(r)).font(.system(size: 11)).foregroundColor(PB.faint)
                    }
                }
                Spacer(minLength: 8)
                if loading { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.down.circle").font(.system(size: 15)).foregroundColor(PB.dim) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowStyle())
        .disabled({ if case .loading = m.phase { return true }; return false }())
    }

    private func meta(_ r: SubtitleResult) -> String {
        var parts = [r.source.rawValue]
        if let d = r.downloads { parts.append("\(d.formatted()) downloads") }
        return parts.joined(separator: " · ")
    }

    private func tag(_ s: String, _ c: Color) -> some View {
        Text(s).font(.system(size: 9.5, weight: .bold)).foregroundColor(c)
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .overlay(Capsule().stroke(c.opacity(0.6), lineWidth: 1))
    }
}

private struct RowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(configuration.isPressed ? 0.10 : 0.0001)))
            .modifier(HoverFill())
    }
}

private struct HoverFill: ViewModifier {
    @State private var on = false
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(on ? 0.06 : 0)))
            .onHover { on = $0 }
    }
}
