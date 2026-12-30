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
struct Session { var id = "", title = "", folder = "", working = false, main: Bool? = nil, tty: String? = nil, asksYou = false, needsApproval = false }
@MainActor final class Store { var selected: String?; var sessions: [Session] = [], waitingQueue: [Session] = []; func refresh() {}; var read: [String] = []; func readAnswer(_ s: Session) { read.append(s.id) }; func openWhenListed(tty: String) {} }

/// Echo cancellation: `ready` as a test wants it.
@MainActor final class LiveAudio {
    static let shared = LiveAudio(); static var works = false; var ready = false, paused = 0, resumed = 0
    var starts = 0; func start() { starts += 1; ready = LiveAudio.works }; func stopWhenQuiet() { ready = false }; func settled() async {}; func pause() { paused += 1 }; func resume() { resumed += 1 }
}
/// Speaks for 0.3 s.
@MainActor final class Speaker {
    static let shared = Speaker(); private var n = 0; var said: [String] = []; static var takes = 0.3, choice = "kokoro:x"
    var speakingID: String? { didSet { if speakingID != oldValue { VoiceControl.shared.face(); if speakingID == nil { VoiceControl.shared.next() } } } }
    func speak(_ t: String, id: String) { if Mic.open, !LiveAudio.shared.ready { check(false, "it spoke while the microphone was open: \(t)") }; said.append(t); n += 1; let m = n; speakingID = id; if LiveAudio.shared.ready { VoiceControl.shared.speaking(t) }; Task { try? await Task.sleep(for: .seconds(Speaker.takes)); if m == self.n { self.speakingID = nil } } }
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
        if Speaker.shared.speakingID != nil, !LiveAudio.shared.ready { check(false, "the microphone opened while it was speaking") }
        Mic.opened += 1; Mic.open = true; on = true
        let line = Mic.lines.isEmpty ? "" : Mic.lines.removeFirst()
        Task { for w in line.split(separator: " ") { try? await Task.sleep(for: .milliseconds(60)); guard on else { return }; heard += (heard.isEmpty ? "" : " ") + w; partial(heard) } }
    }
    func stop() async -> String { on = false; Mic.open = false; return heard }
    func cancel() { on = false; Mic.open = false }
}
@MainActor enum LiveSpeech { static func make() async -> SpeechListener { Mic() }; static func microphoneAllowed() async -> Bool { Mic.allowed } }
@MainActor final class HailbackAPI {
    static let shared = HailbackAPI(); var asked: [[String: Any]] = [], did: [String] = [], outcomes: [String] = []; var answers: [String: [String: Any]] = [:]
    func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        if path == "api/voice/decide" { asked.append(body); return answers[body["heard"] as? String ?? ""] ?? ["do": "answer", "say": "Answer."] }
        if path == "api/voice/outcome" { outcomes.append(body["what"] as? String ?? "") }
        if path == "api/voice/warm" || path == "api/voice/outcome" { return ["ok": true] }
        did.append(path); try? await Task.sleep(for: .milliseconds(path.hasSuffix("many") ? 900 : 50))
        return path.hasSuffix("many") ? ["ok": true, "said": "Ended 2 chats."] : ["ok": true]
    }
    func deliver(_ path: String, _ body: [String: Any]) async -> Delivery.End { .answered((try? await post(path, body)) ?? [:]) }
}
@MainActor var bad = 0
@MainActor func check(_ ok: Bool, _ what: String) { if !ok { bad += 1 }; print(ok ? "ok  " : "FAIL", what) }

@main struct Talk {
    @MainActor static func until(_ sec: Double = 6, _ done: () -> Bool) async { let end = Date().addingTimeInterval(sec); while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) } }
    @MainActor static func main() async {
        UserDefaults.standard.register(defaults: [Prefs.voiceControl: true, Prefs.voiceTalk: true, Prefs.voiceHistory: true])
        let v = VoiceControl.shared, api = HailbackAPI.shared
        VoiceControl.firstSilence = 0.8; VoiceControl.silence = 0.8; VoiceControl.lastSilence = 0.8; VoiceControl.answerSilence = 1.2; VoiceControl.settle = 0.1
        func tap() async { v.press(); try? await Task.sleep(for: .milliseconds(60)); v.release() }
        func fresh(_ lines: [String]) { v.cancel(); Speaker.shared.stop(); Mic.lines = lines; Mic.opened = 0; api.asked = []; api.did = []; Speaker.shared.said = [] }
        func over() -> Bool { v.phase == .idle && !Mic.open }
        let send: [String: Any] = ["path": "api/voice/send", "body": ["text": "x"]]
        api.answers = ["that is all": ["do": "bye"], "tell it to go": ["do": "send", "say": "Sending.", "wait": 0.0, "post": send],
                       "deploy it": ["do": "send", "confirm": "Send deploy?", "post": send], "yes": ["do": "run", "post": send],
                       "close them": ["do": "run", "post": ["path": "api/voice/end-many", "body": [String: Any]()]], "tv talk": ["do": "none", "ignored": true],
                       "ask main": ["do": "main", "say": "Passed on", "post": ["path": "api/voice/main", "body": [String: Any]()]]]

        let part = CommandLine.arguments.dropFirst().first.flatMap(Int.init)  // they run side by side: tools/test_voice_mac.sh
        if part == nil || part == 1 {
        fresh(["what is new", "tell it to go", "that is all"]); await tap(); await until(15) { api.asked.count == 3 && over() }
        check(api.asked.count == 3 && api.did == ["api/voice/send"], "one tap, three turns, one message sent: \(api.asked.count) \(api.did)")
        check(over() && Mic.opened == 3, "\"that is all\" closes the microphone: opened \(Mic.opened)")
        check(api.asked.first?["open_mic"] as? Bool == true, "the server knows nobody held the key")

        fresh(["what is new"]); v.tap(); await until { v.phase == .listening && v.free && Mic.open }
        check(v.talking && Mic.open, "the avatar's Talk button starts a conversation without holding anything")
        await until { Mic.opened == 2 && Mic.open }; v.tap(); check(over() && !v.talking && api.asked.count == 1, "and ends it")

        fresh(["what is new", "that is all"]); await tap(); await until(9) { api.asked.count == 2 && over() }
        let had = v.rounds.count; Mic.lines = [""]; await tap(); await until { Mic.open }
        check(had > 0 && v.rounds.isEmpty && v.heard.isEmpty && v.message.isEmpty, "opened again: it starts empty, had \(had) rounds")

        fresh(["what is new", ""]); await tap(); await until(9) { api.asked.count == 1 && over() }
        check(over() && Mic.opened == 3 && Speaker.shared.said.filter { $0 == "Anything else?" }.count == 1, "silence: it asks once if there is anything else, and only then closes")
        fresh(["what is new", "", "tell it to go", "that is all"]); await tap(); await until(12) { api.did.count == 1 && over() }
        check(api.did.count == 1, "and an answer to that goes on with the conversation")

        fresh(["deploy it", "yes", ""]); await tap(); await until(9) { api.did.count == 1 }
        check(api.did.count == 1 && (api.asked.last?["asked"] as? [String: Any]) != nil, "a question is answered without the key")

        fresh(["deploy it", ""]); await tap(); await until { v.phase == .listening && v.free && v.canAnswer }
        check(v.canAnswer && v.message == "Send deploy?", "the question and its buttons stay while it listens")
        await until { v.phase == .question && !Mic.open }; try? await Task.sleep(for: .seconds(1.6))
        check(v.phase == .question && !Mic.open && api.did.isEmpty, "unanswered: the microphone closes, the question stays, nothing is done")
        v.click(yes: true); await until { api.did.count == 1 }; check(api.did.count == 1, "its Yes still works")

        fresh(["deploy it", "tv talk", "tv talk", "tv talk", "yes"]); await tap(); await until(12) { api.asked.count == 4 && !Mic.open && v.phase == .question }
        check(api.did.isEmpty && Mic.opened == 4 && v.message == "Send deploy?" && !Speaker.shared.said.contains("I didn't get that."), "other people talking three times: it closes, says nothing, does nothing")

        fresh(["close them", ""]); await tap(); await until(9) { Speaker.shared.said.contains("Ended 2 chats.") }
        check(Speaker.shared.said.contains("Ended 2 chats.") && Mic.opened == 1, "it waits for how a slow job went before listening")

        }
        if part == nil || part == 2 {
        fresh(["ask main", "", ""]); await tap(); await until(9) { Mic.opened == 2 && Mic.open }
        check(v.mainSaid("It is done.") && !Mic.open, "the main chat's answer comes in while it only listens"); Speaker.shared.speak("It is done.", id: "main")
        await until { Mic.opened == 3 }; check(Mic.opened == 3, "and then you can reply")

        fresh(["what is new", "tell it to go"]); await tap(); await until { Speaker.shared.speakingID != nil }; v.toggleMute(); try? await Task.sleep(for: .seconds(1.2))
        check(v.muted && !Mic.open && Mic.opened == 1 && VoicePanel.shared.up, "muted: it finishes speaking and doesn't open the microphone")
        v.toggleMute(); await until { api.did.count == 1 }; check(api.did.count == 1, "unmuted: the conversation goes on")
        fresh(["what is new", "tell it to go"]); await tap(); await until { Speaker.shared.speakingID != nil }; await tap(); await until { api.did.count == 1 }
        check(api.did.count == 1, "a tap while it speaks cuts in")

        }
        if part == nil || part == 3 {
        // while a chat is still at what you asked, there is no time limit
        let st = Store(); v.store = st; VoiceControl.look = 0.1; VoiceControl.startWithin = 0.5
        st.sessions = [Session(id: "s1", title: "shop", working: true)]
        api.answers["tell shop"] = ["do": "send", "say": "Sending to shop.", "wait": 0.0, "post": ["path": "api/voice/send", "body": ["sid": "s1", "text": "x"]]]
        fresh(["tell shop", "", "that is all"]); await tap(); await until(9) { v.holding }; try? await Task.sleep(for: .seconds(2.5))
        check(v.holding && !Mic.open && VoicePanel.shared.up && v.waitingFor == "Waiting for shop" && !Speaker.shared.said.contains("Anything else?"), "it waits as long as the chat works, with the microphone closed")
        v.look(); check(v.jobs.count == 1 && v.jobs[0].name == "shop" && v.jobs[0].text == "X" && v.jobs[0].state == .running, "what you asked for is listed: \(v.jobs.map(\.state))")
        st.sessions[0].needsApproval = true; v.look(); check(v.jobs[0].state == .needsYou, "it shows that it needs you"); st.sessions[0].needsApproval = false; VoiceControl.doneFor = 0.4
        st.sessions[0].working = false
        check(v.finished(st.sessions[0]) && v.mainSaid("shop. The header is blue.", from: "s1"), "the answer comes into the conversation"); Speaker.shared.speak("shop. The header is blue.", id: "s1")
        check(v.jobs.first?.state == .done, "done, and then it goes"); await until(2) { v.jobs.isEmpty }; check(v.jobs.isEmpty, "gone")
        await until(9) { over() }; check(api.asked.count == 2 && over(), "and it listens again: \(api.asked.count)")

        check(((api.asked.last?["said"] as? [[String: String]])?.last)?["sid"] == "s1", "who said it goes along with your reply: \(api.asked.last?["said"] ?? "")")
        st.sessions[0].working = false; fresh(["tell shop", ""]); await tap(); await until(9) { !st.read.isEmpty }
        check(st.read == ["s1"], "a chat too quick to be seen working: its answer is still read")
        st.sessions[0].working = true; fresh(["tell shop", "tell shop", ""]); await tap(); await until(9) { v.holding }
        check(v.jobs.count == 2 && v.tally == "2 working", "two tasks for one chat are two lines: \(v.tally)")
        api.answers["tell me when"] = ["do": "wait", "sid": "s1", "say": "Okay, I'll tell you."]
        st.sessions[0].working = true; fresh(["tell shop", "tell me when", ""]); await tap(); await until(9) { v.holding }
        check(v.jobs.count == 1 && v.awaits(st.sessions[0]), "asking to be told about a task you gave adds no second line: \(v.jobs.map(\.text))")
        check((api.asked.last?["tasks"] as? [String])?.count == 1 && (api.asked.last?["earlier"] as? [Any])?.isEmpty == false, "the panel and what was said go along")
        st.sessions[0].working = true; fresh(["tell me when", ""]); await tap(); await until(9) { v.holding }
        check(v.jobs.count == 1, "for work you didn't give here there is one line")
        st.sessions[0].working = true; fresh(["tell shop", "", "that is all"]); await tap(); await until(9) { v.holding }; v.toggleMute(); await until(9) { over() }
        check(v.jobs.isEmpty, "the tasks are cleared when the conversation ends")
        check(api.asked.count == 2 && !v.awaits(st.sessions[0]), "you can go on talking while it waits; ending the conversation ends the waiting")
        v.store = nil

        fresh([""]); await tap(); await until { Mic.open }; await tap(); await until { over() }; check(over(), "a second tap ends it")
        fresh(["tell it to go"]); v.press(); try? await Task.sleep(for: .seconds(0.7)); v.release(); await until { api.did.count == 1 }
        check(api.did.count == 1 && api.asked.first?["open_mic"] as? Bool == false, "holding the key still works")
        fresh([]); v.press(); v.cancel(); try? await Task.sleep(for: .seconds(0.4)); check(!Mic.open && over(), "stopped while opening: the microphone isn't left on")
        fresh([]); Mic.allowed = false; await tap(); try? await Task.sleep(for: .seconds(1.5)); check(Speaker.shared.said.count == 1, "no microphone: says so once, no loop"); Mic.allowed = true
        }
        if part == nil || part == 5 {
            var front = true, card: [String: Any]? = ["sid": "a", "view": "v1", "print": "", "kind": "question"], own: [String] = [], done: [String?] = [], went = 0
            var said: [String] = [], thread: String?
            v.desk = .init(front: { front }, card: { card }, own: { own.append($0); return $0 == "later" ? "Okay, later." : nil }, done: { h, s, sid, job in done.append(sid) }, later: { went += 1 }, open: { thread }, round: { said.append($0 + " > " + $1) })
            func sent(_ i: Int) -> [String: Any]? { api.asked.count > i ? api.asked[i]["card"] as? [String: Any] : nil }
            fresh(["tell it to go"]); api.answers["tell it to go"] = ["do": "send", "say": "Sending.", "wait": 0.0, "post": ["path": "api/voice/send", "body": ["sid": "a", "text": "x"]]]
            await tap(); await until { !done.isEmpty }
            check(sent(0)?["view"] as? String == "v1" && api.asked[0]["open"] as? String == "", "at the Desk your words go with its card, not with the open chat")
            check(done == ["a"] && !VoicePanel.shared.up, "the Desk hears that it was done, and shows it itself: no panel")
            fresh(["one two three four"]); await tap(); await until { v.spoke }; card = ["sid": "b", "view": "v9", "print": "", "kind": "approval"]
            await until { !api.asked.isEmpty }
            check(sent(0)?["sid"] as? String == "a", "a card that came while you spoke doesn't get your words")
            api.answers["approve"] = ["do": "approve", "confirm": "Run ls?", "sid": "z", "post": ["path": "api/voice/answer", "body": ["sid": "z"]]]
            fresh(["approve", ""]); await tap(); await until { v.message.contains("isn't on the Desk") }
            check(!v.canAnswer && api.did.isEmpty, "a permission that isn't on the card can't be approved")
            let usual = api.answers["approve"]; thread = "a"; card = nil; api.answers["approve"] = ["do": "approve", "confirm": "", "say": "Allowing.", "trust": true, "wait": 0.0, "sid": "z", "post": ["path": "api/voice/answer", "body": ["sid": "z"]]]
            fresh(["approve", ""]); await tap(); await until { !api.asked.isEmpty && (v.message.contains("another chat") || v.message.contains("isn't on the Desk") || !api.did.isEmpty) }
            check(api.did.isEmpty && api.asked.first?["open"] as? String == "a", "in a thread another chat's permission is never answered: \(v.message)"); thread = nil; api.answers["approve"] = usual
            card = nil; fresh(["one two three four"]); await tap(); await until { v.spoke }; card = ["sid": "b", "view": "v9", "print": "", "kind": "approval"]; await until { !api.asked.isEmpty }
            check(!api.asked.isEmpty && sent(0) == nil, "nothing was there when you began: a card that comes later isn't what you meant")
            card = nil; fresh(["tell it to go", ""]); await tap(); await until { v.canAnswer }
            check(v.canAnswer && api.did.isEmpty && v.message.hasSuffix("Go ahead?"), "with no card it asks before it does anything: \(v.message)")
            v.click(yes: true); await until { api.did.count == 1 }; check(api.did == ["api/voice/send"], "and a yes does it")
        api.answers["just do it"] = ["do": "send", "say": "Sending.", "wait": 0.0, "trust": true, "post": ["path": "api/voice/send", "body": ["sid": "a", "text": "x"]]]
        card = nil; fresh(["just do it"]); await tap(); await until { api.did.count == 1 }; check(api.did == ["api/voice/send"] && !v.canAnswer, "when your word is enough it doesn't ask again")
            let shown: [String: Any] = ["sid": "z", "view": "v", "print": "p1", "kind": "approval"]
            card = shown; fresh(["approve", ""]); await tap(); await until { v.canAnswer }; check(v.permissionFor == "z", "a permission on the card can be approved")
            card?["print"] = "p2"; v.click(yes: true); try? await Task.sleep(for: .milliseconds(150))
            check(api.did.isEmpty && v.message.contains("has changed"), "not when the card changed after it asked")
            card = shown; fresh(["approve", ""]); await tap(); await until { v.canAnswer }; v.click(yes: true); await until { api.did.count == 1 }
            check(api.did == ["api/voice/answer"], "a click on Yes approves the card in view")
            card = ["sid": "a", "view": "v1", "print": "", "kind": "question"]; fresh(["who works"]); said = []; api.answers["who works"] = ["do": "answer", "say": "Two do."]; await tap(); await until { v.message == "Two do." }; let early = said; v.dismiss()
            check(early.isEmpty && said == ["who works > Two do."], "an answer stays among the Desk's messages when the conversation ends, once: \(said)")
            let s0 = LiveAudio.shared.starts; fresh(["who works"]); v.tap(); let early2 = LiveAudio.shared.starts; v.dismiss()
            check(early2 == s0 + 1, "noise reduction starts with the conversation, before your first word")
            card = nil; fresh(["later"]); await tap(); await until { v.message == "Okay, later." }
            check(api.asked.isEmpty && own.last == "later", "\"later\" is for the Desk, and costs no request")
            fresh(["what next"]); api.answers["what next"] = ["do": "next"]; await tap(); await until { went == 1 }
            check(went == 1 && VoicePanel.shared.up == false, "\"next\" moves the Desk on and opens no chat")
            card = shown; LiveAudio.works = true; fresh(["hello"]); await tap(); await until { Speaker.shared.said.count == 1 }
            check(!v.canCutIn, "a permission is read with the microphone closed"); LiveAudio.works = false
            fresh(["deploy it"]); await tap(); await until { v.canAnswer }
            check(v.canAnswer && !v.canHear, "while it waits for your yes, no other card is read"); v.click(yes: false)
            fresh([""]); await tap(); v.leaveDesk(); check(over() && !v.atDesk, "closing the Desk closes the microphone")
            front = false; fresh(["hello"]); await tap(); await until { !api.asked.isEmpty }
            check(sent(0) == nil && VoicePanel.shared.up, "elsewhere it is as before")
            v.desk = nil
        }
        if part == nil || part == 4 {
        // with echo cancellation: talking over it
        LiveAudio.works = true; Speaker.takes = 2; VoiceControl.cough = 0.3
        api.answers["what is new"] = ["do": "answer", "say": "Two chats are waiting for you."]
        fresh(["what is new", "stop tell it to go", "that is all"]); api.answers["stop tell it to go"] = api.answers["tell it to go"]
        let t0 = Date(); await tap(); await until(9) { api.did.count == 1 }
        check(api.did.count == 1 && Date().timeIntervalSince(t0) < 5.5, "talking over the answer stops it and is heard whole: \(api.asked.map { $0["heard"] ?? "" })")
        await until(9) { over() }; check(over() && !LiveAudio.shared.ready, "and at the end the microphone and the echo canceller are off")

        fresh(["what is new", "two chats are waiting", ""]); await tap(); await until { v.canCutIn }; try? await Task.sleep(for: .seconds(1))
        check(Speaker.shared.speakingID != nil, "a bit of its own voice doesn't stop it")

        fresh(["what is new", ""]); await tap(); await until { v.canCutIn }; let r0 = LiveAudio.shared.resumed; v.voiceHeard(); try? await Task.sleep(for: .seconds(0.5))
        check(LiveAudio.shared.paused > 0 && LiveAudio.shared.resumed > r0 && Speaker.shared.speakingID != nil, "a cough only makes it pause")

        api.answers["end it"] = ["do": "end", "say": "Ending shop.", "wait": 3.0, "post": ["path": "api/voice/end", "body": [String: Any]()]]
        fresh(["end it", "no wait", "that is all"]); await tap(); await until(9) { over() }
        check(api.did.isEmpty && api.asked.count == 3, "talking during the countdown stops what was about to happen: \(api.did)")

        check((api.asked[1]["asked"] as? [String: Any])?["confirm"] as? String == "Ending shop." && api.outcomes.contains("cancelled"), "what you talked over is asked again with your words, and a no is a no: \(api.outcomes)")
        api.answers["yes do it"] = ["do": "run", "say": "", "post": ["path": "api/voice/end", "body": [String: Any]()]]
        api.outcomes = []; fresh(["end it", "yes do it", "that is all"]); await tap(); await until(9) { over() }
        check(api.did.count == 1 && !api.outcomes.contains("cancelled"), "\"yes, do it\" during the countdown lets it go: \(api.did) \(api.outcomes)")

        api.answers["close it"] = ["do": "end", "say": "Ending shop.", "wait": 0.01, "post": ["path": "api/voice/end-many", "body": [String: Any]()]]
        api.outcomes = []; fresh(["close it", "that is all"]); await tap(); await until { api.did.count == 1 }; await until(9) { over() }
        check(api.did.count == 1 && !api.outcomes.contains("cancelled") && Speaker.shared.said.contains("Ended 2 chats."), "talking once it is happening doesn't call it cancelled, and you still hear how it went: \(api.did) \(api.outcomes) \(Speaker.shared.said)")

        api.answers["approve it"] = ["do": "approve", "confirm": "Say approve. Run: ls?", "post": ["path": "api/voice/answer", "body": [String: Any]()]]
        fresh(["approve it", ""]); await tap(); await until { Speaker.shared.speakingID != nil }; try? await Task.sleep(for: .seconds(0.6))
        check(!Mic.open && !v.canCutIn, "it never listens while it reads out an approval")

        fresh(["what is new", ""]); await tap(); await until { v.canCutIn && Mic.open }; v.toggleMute(); check(!Mic.open && !v.canCutIn, "mute works while it speaks"); v.cancel()
        LiveAudio.works = false; Speaker.takes = 0.3

        }
        if part == nil || part == 1 {
        UserDefaults.standard.set(false, forKey: Prefs.voiceTalk)
        fresh(["what is new", "x"]); v.press(); try? await Task.sleep(for: .seconds(0.7)); v.release(); await until { api.asked.count == 1 }; try? await Task.sleep(for: .seconds(1.2))
        check(Mic.opened == 1, "switched off: one question at a time")
        UserDefaults.standard.removeObject(forKey: Prefs.voiceTalk)
        check(VoiceControl.pause("tell it to") > VoiceControl.pause("tell it to stop"), "an unfinished sentence gets more time")
        }
        print(bad == 0 ? "voice talk \(part ?? 0): ok" : "voice talk \(part ?? 0): \(bad) failed"); exit(bad == 0 ? 0 : 1)
    }
}
