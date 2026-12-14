import Foundation
import AVFoundation
import Speech
import CThumb

/// "Generate from the audio": Apple's on-device speech recognition (macOS 26) listens to the video and
/// writes timed subtitles. Nothing is uploaded and no keys are needed. macOS downloads its speech files
/// for a language once (shared with other apps); after that it works offline.
enum SubtitleGenerator {
    struct Cue { var start: Double; var end: Double; var text: String }

    enum Stage: Equatable {
        case preparing(Double)      // downloading Apple's speech files for this language
        case reading(Double)        // pulling the sound out of the video
        case listening(Double)      // recognising speech
        case translating
    }

    enum GenError: LocalizedError {
        case language, noAudio, nothingHeard, failed
        var errorDescription: String? {
            switch self {
            case .language: return "Apple's speech recognition doesn't know that language yet."
            case .noAudio: return "This video has no sound to listen to."
            case .nothingHeard: return "No speech was heard in this video."
            case .failed: return "Couldn't read the sound in this video."
            }
        }
    }

    static var isAvailable: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    /// Spoken languages Apple can recognise on this Mac, as (identifier, display name), sorted by name.
    static func spokenLanguages() async -> [(id: String, name: String)] {
        guard #available(macOS 26, *) else { return [] }
        let names = Locale.current
        return await SpeechTranscriber.supportedLocales
            .map { ($0.identifier, names.localizedString(forIdentifier: $0.identifier) ?? $0.identifier) }
            .sorted { $0.1 < $1.1 }
    }

    /// Best spoken-language guess: last one used, else the Mac's own language, else US English.
    static func defaultSpoken(in list: [(id: String, name: String)]) -> String? {
        if let saved = UserDefaults.standard.string(forKey: "spokenLanguage"), list.contains(where: { $0.id == saved }) { return saved }
        let mine = Locale.current.identifier.replacingOccurrences(of: "-", with: "_")
        if list.contains(where: { $0.id == mine }) { return mine }
        return list.first { $0.id == "en_US" }?.id ?? list.first?.id
    }

    @available(macOS 26, *)
    static func transcribe(_ video: URL, spoken: String, stage: @escaping @Sendable (Stage) -> Void) async throws -> [Cue] {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: spoken)) else { throw GenError.language }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            let progress = request.progress
            let watcher = Task {
                while !Task.isCancelled {
                    stage(.preparing(progress.fractionCompleted))
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
            defer { watcher.cancel() }
            try await request.downloadAndInstall()
        }

        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("playback-audio-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        try await extractAudio(video, to: wav) { stage(.reading($0)) }
        try Task.checkCancellation()

        let file = try AVAudioFile(forReading: wav)
        let total = max(1, Double(file.length) / file.processingFormat.sampleRate)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        stage(.listening(0))
        let collector = Task { () throws -> [Cue] in
            var all: [Cue] = []
            for try await result in transcriber.results {
                all += cues(from: result.text)
                stage(.listening(min(1, CMTimeGetSeconds(CMTimeRangeGetEnd(result.range)) / total)))
            }
            return all
        }
        do {
            try await withTaskCancellationHandler {
                if let end = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } onCancel: {
                Task { await analyzer.cancelAndFinishNow() }
            }
        } catch {
            collector.cancel()
            throw error
        }
        try Task.checkCancellation()
        // Drop stray cues that are only punctuation ("?" on its own).
        let heard = try await collector.value.filter { $0.text.contains { $0.isLetter || $0.isNumber } }
        if heard.isEmpty { throw GenError.nothingHeard }
        return heard
    }

    // MARK: Audio

    private final class ExtractBox: @unchecked Sendable {
        let cancel = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        let report: (Double) -> Void
        init(_ report: @escaping (Double) -> Void) { self.report = report; cancel.pointee = 0 }
        deinit { cancel.deallocate() }
    }

    /// FFmpeg decodes any file's main audio track into a 16 kHz mono WAV (works for MKV too).
    private static func extractAudio(_ video: URL, to wav: URL, progress: @escaping (Double) -> Void) async throws {
        let box = ExtractBox(progress)
        let code: Int32 = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                let ctx = Unmanaged.passUnretained(box).toOpaque()
                return pb_extract_audio(video.path, wav.path, -1, 16_000, box.cancel, { fraction, ctx in
                    guard let ctx else { return }
                    Unmanaged<ExtractBox>.fromOpaque(ctx).takeUnretainedValue().report(fraction)
                }, ctx)
            }.value
        } onCancel: {
            box.cancel.pointee = 1
        }
        switch code {
        case 0: return
        case -2: throw GenError.noAudio
        case -3: throw CancellationError()
        default: throw GenError.failed
        }
    }

    // MARK: Cues

    /// Turns one recognised stretch of speech into subtitle-sized cues: at most two lines of about
    /// 42 characters and 6 seconds, split at sentence ends and pauses.
    @available(macOS 26, *)
    private static func cues(from text: AttributedString) -> [Cue] {
        var words: [(String, Double, Double)] = []
        for run in text.runs {
            guard let range = run.audioTimeRange else { continue }
            let w = String(text[run.range].characters)
            if w.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            words.append((w, CMTimeGetSeconds(range.start), CMTimeGetSeconds(CMTimeRangeGetEnd(range))))
        }
        var out: [Cue] = []
        var cur: [(String, Double, Double)] = []
        func joined(_ ws: ArraySlice<(String, Double, Double)>) -> String { ws.map(\.0).joined() }
        func emit(_ ws: ArraySlice<(String, Double, Double)>) {
            let t = joined(ws).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, let a = ws.first, let b = ws.last { out.append(Cue(start: a.1, end: b.2, text: twoLines(t))) }
        }
        func endsSentence(_ w: String) -> Bool { [".", "?", "!"].contains(w.trimmingCharacters(in: .whitespaces).last.map(String.init) ?? "") }
        for word in words {
            if let last = cur.last {
                let now = joined(cur[...])
                if word.1 - last.2 > 0.8 || (now.count > 24 && endsSentence(last.0)) {
                    emit(cur[...]); cur = []
                } else if (now + word.0).count > 84 || word.2 - cur[0].1 > 6 {
                    // Too long: break after the last comma if there is one, so a clause isn't cut in half.
                    if let c = cur.indices.dropFirst(2).last(where: { cur[$0].0.trimmingCharacters(in: .whitespaces).hasSuffix(",") }) {
                        emit(cur[...c]); cur = Array(cur[(c + 1)...])
                    } else {
                        emit(cur[...]); cur = []
                    }
                }
            }
            cur.append(word)
        }
        emit(cur[...])
        return out
    }

    static func twoLines(_ t: String) -> String {
        guard t.count > 42 else { return t }
        let mid = t.index(t.startIndex, offsetBy: t.count / 2)
        let before = t[..<mid].lastIndex(of: " ")
        let after = t[mid...].firstIndex(of: " ")
        let split: String.Index? = {
            switch (before, after) {
            case let (b?, a?): return t.distance(from: b, to: mid) <= t.distance(from: mid, to: a) ? b : a
            case let (b?, nil): return b
            case let (nil, a?): return a
            default: return nil
            }
        }()
        guard let split else { return t }
        return t[..<split].trimmingCharacters(in: .whitespaces) + "\n" + t[t.index(after: split)...].trimmingCharacters(in: .whitespaces)
    }

    /// Writes cues as SRT. Each cue stays up at least 1.2 s when there is room before the next one.
    static func srt(_ cues: [Cue]) -> String {
        func ts(_ x: Double) -> String {
            let ms = Int((max(0, x) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
        }
        var s = ""
        for (i, c) in cues.enumerated() {
            let next = i + 1 < cues.count ? cues[i + 1].start - 0.05 : .infinity
            let end = min(max(c.end + 0.3, c.start + 1.2), next)
            s += "\(i + 1)\n\(ts(c.start)) --> \(ts(max(end, c.start + 0.3)))\n\(c.text)\n\n"
        }
        return s
    }
}
