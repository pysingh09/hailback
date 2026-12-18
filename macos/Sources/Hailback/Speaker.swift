import AVFoundation
import SwiftUI

/// Reads Claude's replies aloud with the Mac's own voices (no service, no cost). The voice and speed are in
/// Settings → Voice; by default the most natural Australian female voice installed, else the best English one.
@MainActor
final class Speaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()

    /// What's being read now (a chat id or a search hit), so its button shows Stop.
    @Published private(set) var speakingID: String?
    private let synth = AVSpeechSynthesizer()

    override init() {
        super.init()
        synth.delegate = self
    }

    func toggle(_ text: String, id: String) {
        if speakingID == id { stop(); return }
        speak(text, id: id)
    }

    func speak(_ text: String, id: String) {
        synth.stopSpeaking(at: .immediate)
        let plain = Self.plain(text)
        guard !plain.isEmpty else { return }
        let u = AVSpeechUtterance(string: plain)
        u.voice = Self.voice()
        let r = UserDefaults.standard.double(forKey: Prefs.speechRate)
        u.rate = Float(r > 0 ? r : Double(AVSpeechUtteranceDefaultSpeechRate))  // 0...1, 0.5 = normal
        u.postUtteranceDelay = 0
        speakingID = id
        synth.speak(u)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        speakingID = nil
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in if !self.synth.isSpeaking { self.speakingID = nil } }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in if !self.synth.isSpeaking { self.speakingID = nil } }
    }

    // MARK: voices

    /// Siri voices are the most natural; then premium, then enhanced.
    static func rank(_ v: AVSpeechSynthesisVoice) -> Int {
        if v.identifier.contains(".siri.") { return 3 }
        switch v.quality { case .premium: return 2; case .enhanced: return 1; default: return 0 }
    }

    static func isNovelty(_ v: AVSpeechSynthesisVoice) -> Bool {
        v.identifier.contains("speech.synthesis.voice.") || v.voiceTraits.contains(.isNoveltyVoice)
    }

    /// English voices worth picking, most natural first (no novelty voices such as Bells or Zarvox).
    static func choices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && !isNovelty($0) }
            .sorted { (rank($0), $0.language == "en-AU" ? 1 : 0, $0.name) > (rank($1), $1.language == "en-AU" ? 1 : 0, $1.name) }
    }

    /// Your pick, or "automatic": the most natural Australian female voice, then any Australian, then the most
    /// natural English voice.
    static func voice() -> AVSpeechSynthesisVoice? {
        let id = UserDefaults.standard.string(forKey: Prefs.speechVoice) ?? ""
        if !id.isEmpty, let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        let all = choices()
        return all.first { $0.language == "en-AU" && $0.gender == .female && rank($0) > 0 }
            ?? all.first { $0.language == "en-AU" && $0.gender == .female }
            ?? all.first { rank($0) > 0 }
            ?? AVSpeechSynthesisVoice(language: "en-AU")
    }

    static func label(_ v: AVSpeechSynthesisVoice) -> String {
        let lang = Locale.current.localizedString(forIdentifier: v.language) ?? v.language
        let kind = v.identifier.contains(".siri.") ? "Siri, natural" : v.quality == .premium ? "premium" : v.quality == .enhanced ? "enhanced" : "basic"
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
