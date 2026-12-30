import AVFoundation
import SwiftUI

/// Reads Claude's replies aloud, free and on this computer. The voice and speed are in Settings → Voice:
/// - a natural Kokoro voice ("kokoro:bf_emma", the default) from the local voice service (tools/kokoro_setup.sh),
///   fetched a few sentences at a time so the first ones play while the next are made;
/// - the Mac's System Voice ("system", can be Siri) through `say`: macOS keeps Siri voices to its own speech
///   service, so that's the only way an app can use one;
/// - any other Mac voice, played in the app.
/// When the Kokoro service doesn't answer, it falls back to the System Voice.
@MainActor
final class Speaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let shared = Speaker()

    /// What's being read now (a chat id or a search hit), so its button shows Stop.
    @Published private(set) var speakingID: String? { didSet { if speakingID != oldValue { VoiceControl.shared.face(); if speakingID == nil { VoiceControl.shared.next() } } } }
    private let synth = AVSpeechSynthesizer()
    private var sayProc: Process?
    private var kokoroTask: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var playDone: CheckedContinuation<Void, Never>?
    /// How loud its voice is right now, 0...1; nil when it can't be measured (the Mac's own voices).
    var level: Double? {
        if LiveAudio.shared.playing { return LiveAudio.shared.level }
        guard let p = player, p.isPlaying else { return nil }
        p.updateMeters()
        return max(0, min(1, (Double(p.averagePower(forChannel: 0)) + 45) / 38))
    }
    /// Last status of the natural voices, shown in Settings: "" when fine.
    @Published var note = ""

    static let defaultVoice = "kokoro:bf_emma"
    /// "kokoro:<voice>", "system" or a Mac voice identifier.
    static var choice: String {
        let v = UserDefaults.standard.string(forKey: Prefs.speechVoice) ?? ""
        return v.isEmpty ? defaultVoice : v
    }

    override init() {
        super.init()
        synth.delegate = self
    }

    /// Replies read automatically: each waits for the one being read to finish.
    private var queue: [(text: String, id: String)] = []

    func enqueue(_ text: String, id: String) {
        if speakingID == nil { speak(text, id: id) } else { queue.append((text, id)) }
    }

    /// Something finished playing by itself (not stopped): go on with the next queued reply.
    private func finished() {
        speakingID = nil
        if !queue.isEmpty { let n = queue.removeFirst(); speak(n.text, id: n.id) }
    }

    func toggle(_ text: String, id: String) {
        if speakingID == id { stop(); return }
        speak(text, id: id)
    }

    func speak(_ text: String, id: String) {
        halt()
        let plain = Self.plain(text)
        guard !plain.isEmpty else { return }
        let r = UserDefaults.standard.double(forKey: Prefs.speechRate)
        if Self.choice.hasPrefix("kokoro:") {
            speakKokoro(plain, voice: String(Self.choice.dropFirst(7)), rate: r > 0 ? r : 0.5, id: id)
            return
        }
        if Self.choice == "system" || Self.voice() == nil {
            speakWithSay(plain, rate: r > 0 ? r : 0.5, id: id)
            return
        }
        let u = AVSpeechUtterance(string: plain)
        u.voice = Self.voice()
        u.rate = Float(r > 0 ? r : Double(AVSpeechUtteranceDefaultSpeechRate))  // 0...1, 0.5 = normal
        u.postUtteranceDelay = 0
        speakingID = id
        synth.speak(u)
    }

    func stop() {
        queue.removeAll()
        halt()
        speakingID = nil
    }

    private func halt() {
        kokoroTask?.cancel(); kokoroTask = nil
        player?.stop(); player = nil
        LiveAudio.shared.stopPlaying()
        playDone?.resume(); playDone = nil
        synth.stopSpeaking(at: .immediate)
        if let p = sayProc { sayProc = nil; if p.isRunning { p.terminate() } }
    }

    /// Kokoro: a few sentences per request; the next part is made while this one plays. 0.5 speed = normal.
    private func speakKokoro(_ text: String, voice: String, rate: Double, id: String) {
        let parts = Self.chunks(text)
        guard !parts.isEmpty else { return }
        let speed = rate * 2
        speakingID = id
        kokoroTask = Task { @MainActor in
            func fetch(_ i: Int) -> Task<Data?, Never> {
                Task { try? await HailbackAPI.shared.tts(parts[i], voice: voice, speed: speed) }
            }
            var next: Task<Data?, Never>? = fetch(0)
            for i in parts.indices {
                guard let data = await next?.value, !Task.isCancelled else {
                    if !Task.isCancelled {
                        if i == 0 {  // the service isn't there: say it with the System Voice instead
                            note = "The natural voice service isn't running, so the Mac's System Voice was used. Run tools/kokoro_setup.sh."
                            speakWithSay(parts.joined(separator: " "), rate: rate, id: id)
                        } else { finished() }
                    }
                    return
                }
                if i == 0 { note = "" }
                next = i + 1 < parts.count ? fetch(i + 1) : nil
                if LiveAudio.shared.ready { VoiceControl.shared.speaking(text) }  // you can talk over this
                if await LiveAudio.shared.play(data) { if Task.isCancelled { return }; continue }
                VoiceControl.shared.deaf()
                guard let p = try? AVAudioPlayer(data: data) else { continue }
                p.delegate = self; p.isMeteringEnabled = true
                player = p
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    playDone = c
                    if !p.play() { playDone = nil; c.resume() }
                }
                if Task.isCancelled { return }
            }
            player = nil
            if speakingID == id { finished() }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully ok: Bool) {
        Task { @MainActor in
            guard p === self.player else { return }
            self.playDone?.resume(); self.playDone = nil
        }
    }

    private static let voiceRE = try! NSRegularExpression(pattern: "^[ \\t>*_-]*\\**Voice:\\**[ \\t]*(.+?)[ \\t*_]*$", options: [.anchorsMatchLines, .caseInsensitive])

    /// The `Voice: …` line Claude ends a reply with while replies are read aloud (tools/voice_hook.py), if any.
    static func voiceLine(_ md: String) -> String? {
        let ns = md as NSString
        guard let m = voiceRE.matches(in: md, range: NSRange(location: 0, length: ns.length)).last else { return nil }
        let t = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    /// The reply without its `Voice:` line (so reading the whole reply doesn't say it twice).
    static func withoutVoiceLine(_ md: String) -> String {
        voiceRE.stringByReplacingMatches(in: md, range: NSRange(location: 0, length: (md as NSString).length), withTemplate: "")
    }

    /// The part of a reply worth hearing when it's read automatically: its opening (Claude leads with the outcome)
    /// and, when it ends by asking something, that question.
    static func brief(_ md: String) -> String {
        // tables and section headings are noise in a short summary
        let body = md.split(separator: "\n", omittingEmptySubsequences: false).filter { l in
            let t = l.trimmingCharacters(in: .whitespaces)
            return !t.hasPrefix("|") && !t.hasPrefix("#") && !t.hasPrefix(">")  // nor quoted notes above the answer
                && !(t.hasPrefix("**") && (t.hasSuffix("**") || t.hasSuffix("**:")) && t.count < 60)
        }.joined(separator: "\n")
        let sentences = chunks(plain(body)).joined(separator: " ").sentences()
        guard !sentences.isEmpty else { return "" }
        var lead: [String] = [], n = 0
        for s in sentences where lead.count < 3 && (n < 140 || lead.count < 1) {
            if n + s.count > 380 && !lead.isEmpty { break }
            lead.append(s); n += s.count
        }
        var out = lead.joined(separator: " ")
        if let q = sentences.last(where: { $0.hasSuffix("?") }), !lead.contains(q), sentences.suffix(3).contains(q) {
            out += " " + q
        }
        return out
    }

    /// Text -> parts of whole sentences: the first sentence alone (so speech starts fast; two when it's as short as
    /// "Done."), then bigger ones, each short enough to be ready before the one playing ends.
    static func chunks(_ text: String) -> [String] {
        var sentences = text.sentences()
        if sentences.isEmpty { sentences = [text] }
        var out: [String] = [], cur = ""
        for s in sentences {
            let full = out.isEmpty ? cur.count >= 40 : cur.count + s.count + 1 > [160, 320, 600][min(out.count, 3) - 1]
            if !cur.isEmpty && full { out.append(cur); cur = "" }
            cur += (cur.isEmpty ? "" : " ") + s
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// `say` reads a temp file (no length limit on arguments) with the System Voice; 0.5 speed = 180 words a minute.
    private func speakWithSay(_ text: String, rate: Double, id: String) {
        VoiceControl.shared.deaf()
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("hailback-listen.txt")
        do { try text.write(to: f, atomically: true, encoding: .utf8) } catch { NSSound.beep(); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-r", String(Int(rate * 360)), "-f", f.path]
        p.terminationHandler = { [weak self] done in
            Task { @MainActor in
                guard let self, self.sayProc === done else { return }
                self.sayProc = nil
                self.finished()
            }
        }
        do { try p.run() } catch { NSSound.beep(); return }
        sayProc = p
        speakingID = id
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in if !self.synth.isSpeaking && self.speakingID != nil { self.finished() } }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in if !self.synth.isSpeaking { self.speakingID = nil } }
    }

    // MARK: voices

    /// Premium voices are the most natural an app can play itself; then enhanced.
    static func rank(_ v: AVSpeechSynthesisVoice) -> Int {
        switch v.quality { case .premium: return 2; case .enhanced: return 1; default: return 0 }
    }

    static func isNovelty(_ v: AVSpeechSynthesisVoice) -> Bool {
        v.identifier.contains("speech.synthesis.voice.") || v.voiceTraits.contains(.isNoveltyVoice)
    }

    /// English voices worth picking, most natural first (no novelty voices such as Bells or Zarvox).
    static func choices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && !isNovelty($0) && !$0.identifier.contains(".siri.") }
            .sorted { (rank($0), $0.language == "en-AU" ? 1 : 0, $0.name) > (rank($1), $1.language == "en-AU" ? 1 : 0, $1.name) }
    }

    /// The Mac voice you picked in Settings → Voice; nil for the System Voice, a Kokoro voice or a voice that's gone.
    static func voice() -> AVSpeechSynthesisVoice? {
        choice == "system" || choice.hasPrefix("kokoro:") ? nil : AVSpeechSynthesisVoice(identifier: choice)
    }

    /// "bf_emma" -> "Emma · British, female"
    static func kokoroLabel(_ v: String) -> String {
        let parts = v.split(separator: "_", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 2 else { return v }
        let accent = parts[0].first == "b" ? "British" : "American"
        let g = parts[0].last == "f" ? "female" : "male"
        return "\(parts[1].prefix(1).uppercased() + parts[1].dropFirst()) · \(accent), \(g)"
    }

    static func label(_ v: AVSpeechSynthesisVoice) -> String {
        let lang = Locale.current.localizedString(forIdentifier: v.language) ?? v.language
        let kind = v.quality == .premium ? "premium" : v.quality == .enhanced ? "enhanced" : "basic"
        let g = v.gender == .female ? "female" : v.gender == .male ? "male" : ""
        return "\(v.name) · \(lang) · \([kind, g].filter { !$0.isEmpty }.joined(separator: ", "))"
    }

    // MARK: text

    /// Markdown reply -> text that reads well aloud: code blocks, tables' pipes, links' addresses, markup and
    /// file paths' noise left out.
    static func plain(_ md: String) -> String {
        var s = md
        func re(_ p: String, _ t: String, _ o: NSRegularExpression.Options = []) {
            s = (try? NSRegularExpression(pattern: p, options: o))?
                .stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: t) ?? s
        }
        re("```[\\s\\S]*?```", "\n(code)\n")                       // fenced code
        re("<[^>\\n]+>", "")                                       // html-ish tags
        re("!\\[([^\\]]*)\\]\\([^)]*\\)", "$1")                     // images
        re("\\[([^\\]]+)\\]\\([^)]*\\)", "$1")                      // links: just their text
        re("https?://\\S+", "link")                                 // bare addresses
        re("^\\s*\\|?\\s*:?-{2,}.*$", "", .anchorsMatchLines)       // table separator rows
        re("^[ \\t]*\\|(.*?)\\|?[ \\t]*$", "$1", .anchorsMatchLines)     // table rows: outer pipes
        re("[ \\t]*\\|[ \\t]*", ", ")                                // table cells
        re("^\\s{0,3}#{1,6}\\s*", "", .anchorsMatchLines)           // headings
        re("^\\s*>\\s?", "", .anchorsMatchLines)                    // quotes
        re("^\\s*([-*+]|\\d+[.)])\\s+", "", .anchorsMatchLines)     // list markers
        re("`([^`]*)`", "$1")                                       // inline code
        re("(\\*\\*|__|\\*|~~)", "")                                // emphasis
        re("(\\.[A-Za-z]{1,5}):(\\d+)\\b", "$1 line $2")                // file.swift:42
        re("^\\s*[-*_]{3,}\\s*$", "", .anchorsMatchLines)           // rules
        // a line without its own full stop still gets a pause
        re("([^.!?:;,\\s])\\s*\\n", "$1.\n")
        re("\\n{2,}", "\n")
        re("[ \\t]{2,}", " ")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The listen / stop button for one piece of text.
struct ListenButton: View {
    let id: String
    var label = true
    let text: () async -> String?
    @ObservedObject private var speaker = Speaker.shared
    @State private var loading = false

    var body: some View {
        let on = speaker.speakingID == id
        Button {
            if on { speaker.stop(); return }
            loading = true
            Task {
                let t = await text()
                loading = false
                if let t, !t.isEmpty { speaker.speak(t, id: id) } else { NSSound.beep() }
            }
        } label: {
            if label { Label(on ? "Stop" : "Listen", systemImage: on ? "stop.fill" : "speaker.wave.2") }
            else { Image(systemName: on ? "stop.fill" : "speaker.wave.2") }
        }
        .disabled(loading)
        .help(on ? "Stop reading" : "Read aloud")
    }
}

extension String {
    func sentences() -> [String] {
        var out: [String] = []
        enumerateSubstrings(in: startIndex..., options: [.bySentences, .localized]) { s, _, _, _ in
            if let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { out.append(s) }
        }
        return out
    }
}
