// Plays whole voice conversations against the real VoiceControl, with a pretend microphone, speaker and server.
import AppKit
import SwiftUI

enum Prefs { static let voiceControl = "voiceControl", voiceHistory = "voiceHistory", voiceTalk = "voiceTalk" }
@MainActor enum Dictation { static var busy = false }
@MainActor final class HotKey {
    static let talk = HotKey(), escape = HotKey(); var onPress: (() -> Void)?, onRelease: (() -> Void)?
    func register() -> Bool { true }; func unregister() {}
}
enum AvatarMood { case listen, think, talk, wait }
@MainActor final class AvatarPanel { static let shared = AvatarPanel(); var talk: AvatarMood? }
@MainActor final class VoicePanel { static let shared = VoicePanel(); var up = false; func show() { up = true }; func hide() { up = false } }
struct Session { var id = "", title = "", folder = "" }
@MainActor final class Store { var selected: String?; var sessions: [Session] = [], waitingQueue: [Session] = []; func refresh() {}; func openWhenListed(tty: String) {} }

/// Speaks for 0.3 s.
@MainActor final class Speaker {
    static let shared = Speaker(); private var n = 0; var said: [String] = []
    var speakingID: String? { didSet { if speakingID != oldValue { VoiceControl.shared.face(); if speakingID == nil { VoiceControl.shared.next() } } } }
    func speak(_ t: String, id: String) { if Mic.open { check(false, "it spoke while the microphone was open: \(t)") }; said.append(t); n += 1; let m = n; speakingID = id; Task { try? await Task.sleep(for: .seconds(0.3)); if m == self.n { self.speakingID = nil } } }
    func stop() { n += 1; speakingID = nil }
}
@MainActor protocol SpeechListener: AnyObject { func start(hints: [String], partial: @escaping (String) -> Void) async throws; func stop() async -> String; func cancel() }
enum SpeechProblem: LocalizedError { case noMicrophone }
@MainActor final class WhisperListener: SpeechListener { func start(hints: [String], partial: @escaping (String) -> Void) async throws {}; func stop() async -> String { "" }; func cancel() {} }
/// Each time it opens it hears the next line of `lines` ("" = silence), word by word.
@MainActor final class Mic: SpeechListener {
    static var lines: [String] = [], opened = 0, open = false, allowed = true
    private var heard = "", on = false
    func start(hints: [String], partial: @escaping (String) -> Void) async throws {
        if Speaker.shared.speakingID != nil { check(false, "the microphone opened while it was speaking") }
        Mic.opened += 1; Mic.open = true; on = true
        let line = Mic.lines.isEmpty ? "" : Mic.lines.removeFirst()
        Task { for w in line.split(separator: " ") { try? await Task.sleep(for: .milliseconds(60)); guard on else { return }; heard += (heard.isEmpty ? "" : " ") + w; partial(heard) } }
    }
    func stop() async -> String { on = false; Mic.open = false; return heard }
    func cancel() { on = false; Mic.open = false }
}
@MainActor enum LiveSpeech { static func make() async -> SpeechListener { Mic() }; static func microphoneAllowed() async -> Bool { Mic.allowed } }
@MainActor final class HailbackAPI {
    static let shared = HailbackAPI(); var asked: [[String: Any]] = [], did: [String] = []; var answers: [String: [String: Any]] = [:]
    func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        if path == "api/voice/decide" { asked.append(body); return answers[body["heard"] as? String ?? ""] ?? ["do": "answer", "say": "Answer."] }
        if path == "api/voice/warm" || path == "api/voice/outcome" { return ["ok": true] }
        did.append(path); try? await Task.sleep(for: .milliseconds(path.hasSuffix("many") ? 900 : 50))
        return path.hasSuffix("many") ? ["ok": true, "said": "Ended 2 chats."] : ["ok": true]
    }
}
@MainActor var bad = 0
@MainActor func check(_ ok: Bool, _ what: String) { if !ok { bad += 1 }; print(ok ? "ok  " : "FAIL", what) }

@main struct Talk {
    @MainActor static func until(_ sec: Double = 6, _ done: () -> Bool) async { let end = Date().addingTimeInterval(sec); while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) } }
    @MainActor static func main() async {
        UserDefaults.standard.register(defaults: [Prefs.voiceControl: true, Prefs.voiceTalk: true])
        let v = VoiceControl.shared, api = HailbackAPI.shared
        VoiceControl.silence = 0.8; VoiceControl.answerSilence = 1.2; VoiceControl.settle = 0.1
        func tap() async { v.press(); try? await Task.sleep(for: .milliseconds(60)); v.release() }
        func fresh(_ lines: [String]) { v.cancel(); Speaker.shared.stop(); Mic.lines = lines; Mic.opened = 0; api.asked = []; api.did = []; Speaker.shared.said = [] }
        func over() -> Bool { v.phase == .idle && !Mic.open }
        let send: [String: Any] = ["path": "api/voice/send", "body": ["text": "x"]]
        api.answers = ["that is all": ["do": "bye"], "tell it to go": ["do": "send", "say": "Sending.", "wait": 0.0, "post": send],
                       "deploy it": ["do": "send", "confirm": "Send deploy?", "post": send], "yes": ["do": "run", "post": send],
                       "close them": ["do": "run", "post": ["path": "api/voice/end-many", "body": [String: Any]()]], "tv talk": ["do": "none", "ignored": true],
                       "ask main": ["do": "main", "say": "Passed on", "post": ["path": "api/voice/main", "body": [String: Any]()]]]

        fresh(["what is new", "tell it to go", "that is all"]); await tap(); await until(15) { api.asked.count == 3 && over() }
        check(api.asked.count == 3 && api.did == ["api/voice/send"], "one tap, three turns, one message sent: \(api.asked.count) \(api.did)")
        check(over() && Mic.opened == 3, "\"that is all\" closes the microphone: opened \(Mic.opened)")
        check(api.asked.first?["open_mic"] as? Bool == true, "the server knows nobody held the key")

        let had = v.rounds.count; Mic.lines = [""]; await tap(); await until { Mic.open }
        check(had > 0 && v.rounds.isEmpty && v.heard.isEmpty && v.message.isEmpty, "opened again: it starts empty, had \(had) rounds")

        fresh(["what is new", ""]); await tap(); await until(9) { api.asked.count == 1 && over() }
        check(over() && Mic.opened == 2 && api.asked.count == 1, "silence after the answer closes it")

        fresh(["deploy it", "yes", ""]); await tap(); await until(9) { api.did.count == 1 }
        check(api.did.count == 1 && (api.asked.last?["asked"] as? [String: Any]) != nil, "a question is answered without the key")

        fresh(["deploy it", ""]); await tap(); await until { v.phase == .listening && v.free && v.canAnswer }
        check(v.canAnswer && v.message == "Send deploy?", "the question and its buttons stay while it listens")
        await until { v.phase == .question && !Mic.open }; try? await Task.sleep(for: .seconds(1.6))
        check(v.phase == .question && !Mic.open && api.did.isEmpty, "unanswered: the microphone closes, the question stays, nothing is done")
        v.click(yes: true); await until { api.did.count == 1 }; check(api.did.count == 1, "its Yes still works")

        fresh(["deploy it", "tv talk", "tv talk", "yes"]); await tap(); await until(12) { api.asked.count == 3 && !Mic.open && v.phase == .question }
        check(api.did.isEmpty && Mic.opened == 3 && v.message == "Send deploy?" && !Speaker.shared.said.contains("I didn't get that."), "other people talking twice: it closes, says nothing, does nothing")

        fresh(["close them", ""]); await tap(); await until(9) { Speaker.shared.said.contains("Ended 2 chats.") }
        check(Speaker.shared.said.contains("Ended 2 chats.") && Mic.opened == 1, "it waits for how a slow job went before listening")

        fresh(["ask main", "", ""]); await tap(); await until(9) { Mic.opened == 2 && Mic.open }
        check(v.mainSaid("It is done.") && !Mic.open, "the main chat's answer comes in while it only listens"); Speaker.shared.speak("It is done.", id: "main")
        await until { Mic.opened == 3 }; check(Mic.opened == 3, "and then you can reply")

        fresh(["what is new", "tell it to go"]); await tap(); await until { Speaker.shared.speakingID != nil }; v.toggleMute(); try? await Task.sleep(for: .seconds(1.2))
        check(v.muted && !Mic.open && Mic.opened == 1 && VoicePanel.shared.up, "muted: it finishes speaking and doesn't open the microphone")
        v.toggleMute(); await until { api.did.count == 1 }; check(api.did.count == 1, "unmuted: the conversation goes on")
        fresh(["what is new", "tell it to go"]); await tap(); await until { Speaker.shared.speakingID != nil }; await tap(); await until { api.did.count == 1 }
        check(api.did.count == 1, "a tap while it speaks cuts in")

        fresh([""]); await tap(); await until { Mic.open }; await tap(); await until { over() }; check(over(), "a second tap ends it")
        fresh(["tell it to go"]); v.press(); try? await Task.sleep(for: .seconds(0.7)); v.release(); await until { api.did.count == 1 }
        check(api.did.count == 1 && api.asked.first?["open_mic"] as? Bool == false, "holding the key still works")
        fresh([]); v.press(); v.cancel(); try? await Task.sleep(for: .seconds(0.4)); check(!Mic.open && over(), "stopped while opening: the microphone isn't left on")
        fresh([]); Mic.allowed = false; await tap(); try? await Task.sleep(for: .seconds(1.5)); check(Speaker.shared.said.count == 1, "no microphone: says so once, no loop"); Mic.allowed = true
        UserDefaults.standard.set(false, forKey: Prefs.voiceTalk)
        fresh(["what is new", "x"]); v.press(); try? await Task.sleep(for: .seconds(0.7)); v.release(); await until { api.asked.count == 1 }; try? await Task.sleep(for: .seconds(1.2))
        check(Mic.opened == 1, "switched off: one question at a time")
        UserDefaults.standard.removeObject(forKey: Prefs.voiceTalk)
        check(VoiceControl.pause("tell it to") > VoiceControl.pause("tell it to stop"), "an unfinished sentence gets more time")
        print(bad == 0 ? "voice talk: ok" : "voice talk: \(bad) failed"); exit(bad == 0 ? 0 : 1)
    }
}
