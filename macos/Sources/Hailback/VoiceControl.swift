import AppKit
import SwiftUI

/// Hold ⌥` (or ⌥ and press the avatar), say what you want, let go. The server's Claude decides which chat and what to
/// do; anything that approves or sends is read out first, and happens only after you hold the key again and say yes.
@MainActor
final class VoiceControl: ObservableObject {
    static let shared = VoiceControl()
    enum Phase: Equatable { case idle, listening, thinking, question, sending, note }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var heard = ""
    @Published private(set) var message = ""
    /// The rounds before this one, oldest first, so you see the conversation you're in. It starts over after 3 quiet minutes.
    struct Round: Identifiable { let id = UUID(); let me, it: String }
    @Published private(set) var rounds: [Round] = []
    private var answer = ""  // what it first said in this round; `message` goes on to how it ended
    private var lastTalk = Date.distantPast
    weak var store: Store?

    private var listener: SpeechListener?
    private var pending: (decision: [String: Any], at: Date)?  // what was read out and waits for your answer
    private var turn = 0            // each press starts a new one; anything still running for an older one is dropped
    private var held = false
    private var visited: Set<String>?             // chats gone through since "what needs me?"; nil when not going through them
    private var ready: [String: Task<[String: Any]?, Never>] = [:]  // the next chat's question, prepared while this one is read
    private static let answerWithin = 90.0

    static var on: Bool { UserDefaults.standard.bool(forKey: Prefs.voiceControl) }

    /// Turns the key on or off, per the setting. False: another app or macOS has the key.
    @discardableResult
    func sync() -> Bool {
        HotKey.talk.onPress = { [weak self] in self?.press() }
        HotKey.talk.onRelease = { [weak self] in self?.release() }
        guard Self.on else { HotKey.talk.unregister(); cancel(); return true }
        return HotKey.talk.register()
    }

    func press() {
        guard Self.on, !held else { return }
        if phase == .sending { outcome("cancelled") }  // talking again stops what was about to go
        held = true; turn += 1
        let me = turn
        Speaker.shared.stop()  // before the microphone opens, so its voice is never taken for yours
        HotKey.escape.unregister()
        listener?.cancel(); listener = nil
        keepRound(); phase = .listening
        Dictation.busy = true
        VoicePanel.shared.show()
        Task {
            _ = try? await HailbackAPI.shared.post("api/voice/warm", [:])
        }
        Task {
            guard await LiveSpeech.microphoneAllowed() else { if me == turn { say(SpeechProblem.noMicrophone.localizedDescription) }; return }
            let l = await LiveSpeech.make()
            guard me == turn, held else { return }
            listener = l
            do { try await l.start(hints: hints()) { t in if self.turn == me { self.heard = t } } }
            catch { if me == turn { l.cancel(); listener = nil; say(error.localizedDescription) }; return }
            if me != turn || !held { finish(me) }  // let go while the microphone was still opening
        }
    }

    func release() {
        guard held else { return }
        held = false
        if listener != nil { finish(turn) }
        else { Task { try? await Task.sleep(for: .milliseconds(400)); if phase == .listening, !held, listener == nil { note("Hold the key while you speak") } } }
    }

    /// Dragging the avatar, Escape, or turning it off: nothing is sent.
    func cancel() {
        if pending != nil || phase == .sending { outcome("cancelled") }
        turn += 1; held = false; pending = nil; endWalk()
        listener?.cancel(); listener = nil
        Dictation.busy = false
        HotKey.escape.unregister()
        phase = .idle; VoicePanel.shared.hide()
    }

    private func finish(_ me: Int) {
        guard me == turn, let l = listener else { return }
        listener = nil; phase = .thinking
        Task {
            let text = await l.stop()
            Dictation.busy = held
            guard me == turn else { return }
            heard = text
            guard !text.isEmpty else { note("I didn't hear anything"); return }
            var asked: [String: Any]?
            if let p = pending, Date().timeIntervalSince(p.at) < Self.answerWithin { asked = p.decision }
            pending = nil
            var body: [String: Any] = ["heard": text, "open": store?.selected ?? "", "keep": Self.keep]
            if let asked { body["asked"] = asked }
            guard let d = try? await HailbackAPI.shared.post("api/voice/decide", body) else {
                if me == turn { say("Hailback's server didn't answer. Nothing was done.") }
                return
            }
            if me == turn { carryOut(d, me) }
        }
    }

    private func carryOut(_ d: [String: Any], _ me: Int) {
        lastTalk = Date()
        let act = d["do"] as? String ?? "none", sid = d["sid"] as? String
        let confirm = d["confirm"] as? String ?? "", text = d["say"] as? String ?? ""
        answer = confirm.isEmpty ? text : confirm; message = answer
        if !confirm.isEmpty { ask(confirm, d, open: sid); return }
        if let wait = d["wait"] as? Double, wait == 0 {  // plain and clear: it happens now, and you hear what
            Speaker.shared.speak(text, id: "voice")
            Task { await run(d, me) }
            return
        }
        if let wait = d["wait"] as? Double {  // it goes ahead by itself: this long to stop it
            let words = d["text"] as? String ?? ""  // the exact message, on the panel
            phase = .sending; message = text + (words.isEmpty ? "" : "\n“\(words)”"); VoicePanel.shared.show()
            Speaker.shared.speak(text, id: "voice")
            HotKey.escape.onPress = { [weak self] in Speaker.shared.stop(); self?.cancel() }
            HotKey.escape.register()
            Task {
                try? await Task.sleep(for: .seconds(wait))
                guard me == turn, phase == .sending else { return }
                HotKey.escape.unregister(); await run(d, me)
            }
            return
        }
        switch act {
        case "open":
            if let sid { show(sid) }
            text.isEmpty ? note("Opened \(name(sid))") : say(text)
        case "next":
            walk(me)
        case "stop": endWalk(); note("Okay")
        case "no": if visited != nil { walk(me) } else { note("Okay, I won't") }
        case "ask": ask(text, d, open: nil)
        case "run", "interrupt", "main": Task { await run(d, me) }
        default: say(text.isEmpty ? "I didn't get that." : text)
        }
    }

    /// Does what was agreed. The server refuses if the chat asks or says something else by now.
    private func run(_ d: [String: Any], _ me: Int) async {
        guard let p = d["post"] as? [String: Any], let path = p["path"] as? String, var body = p["body"] as? [String: Any] else { note("Nothing to do"); return }
        if path == "api/voice/end-many" { note("Ending them…") }
        if path.hasPrefix("api/voice/") { body["keep"] = Self.keep }
        let r = try? await HailbackAPI.shared.post(path, body)
        if !path.hasPrefix("api/voice/") {  // the server notes its own
            outcome(r?["ok"] as? Bool != true ? "failed" : path == "api/new" ? "started" : "done")
        }
        store?.refresh()
        guard me == turn else { return }
        if let said = r?["said"] as? String { say(said) }
        else if r?["ok"] as? Bool == true {
            if path == "api/new", let tty = r?["tty"] as? String { store?.openWhenListed(tty: tty) }
            note(path == "api/voice/main" ? "The main chat is on it" : path == "api/new" ? "Starting the new chat…" : path == "api/voice/end" ? "Chat ended" : r?["queued"] as? Bool == true ? "Queued: it's still working" : "Done")
            if visited != nil { try? await Task.sleep(for: .milliseconds(700)); if me == turn { walk(me) } }
        }
        else if r?["error"] as? String == "changed" { say("That chat has moved on since I asked, so I did nothing. Take another look.") }
        else { say("That didn't work: \(r?["error"] as? String ?? "no answer from the server").") }
    }

    /// "What needs me?": opens the next waiting chat, reads out what it wants, and waits for your answer.
    private static var keep: Bool { UserDefaults.standard.bool(forKey: Prefs.voiceHistory) }
    private func walk(_ me: Int) {
        let start = visited == nil
        let left = (store?.waitingQueue ?? []).filter { !(visited ?? []).contains($0.id) }
        guard let n = left.first else { endWalk(); say(start ? "Nothing needs you." : "That's all of them."); return }
        visited = (visited ?? []).union([n.id])
        show(n.id); message = "Looking at \(n.title)…"; phase = .thinking; VoicePanel.shared.show()
        let job = ready.removeValue(forKey: n.id) ?? prepare(n.id)
        if left.count > 1, ready[left[1].id] == nil { ready[left[1].id] = prepare(left[1].id, after: job) }
        Task {
            let d = await job.value
            guard me == turn else { return }
            guard let d else { say("Hailback's server didn't answer."); return }
            let q = [d["confirm"] as? String, d["say"] as? String].compactMap { $0 }.first { !$0.isEmpty } ?? "\(n.title) is waiting for you."
            ask((start && left.count > 1 ? "\(left.count) chats need you. " : "") + q, d, open: n.id)
        }
    }
    private func prepare(_ sid: String, after: Task<[String: Any]?, Never>? = nil) -> Task<[String: Any]?, Never> {
        Task { _ = await after?.value; return try? await HailbackAPI.shared.post("api/voice/brief", ["sid": sid, "keep": Self.keep]) }
    }
    /// For the voice history: how it ended, when the server can't know.
    private func outcome(_ what: String) {
        guard Self.keep else { return }
        Task { _ = try? await HailbackAPI.shared.post("api/voice/outcome", ["what": what, "keep": true]) }
    }
    /// The pointer is on the panel, or it's pinned: it stays.
    var hovering = false { didSet { if !hovering, phase == .note { hideLater(3) } } }
    @Published var pinned = false { didSet { if !pinned, phase == .note || phase == .idle { hideLater(3) } } }
    /// A yes or no can be clicked, when it waits for one and knows what a yes does.
    var canAnswer: Bool { phase == .question && pending?.decision["post"] is [String: Any] && !(pending?.decision["confirm"] as? String ?? "").isEmpty }
    func click(yes: Bool) {
        guard canAnswer, let d = pending?.decision else { return }
        pending = nil; turn += 1; Speaker.shared.stop()
        let me = turn
        if yes { phase = .thinking; Task { await run(d, me) } }
        else { outcome("cancelled"); if visited != nil { walk(me) } else { note("Okay, I won't") } }
    }
    /// The conversation on the panel, or one round of it, as text to paste into a chat.
    func copy(_ one: Round? = nil) {
        let now = Round(me: heard, it: answer.isEmpty || answer == message ? message : "\(answer)\n\(message)")
        let text = (one.map { [$0] } ?? rounds + [now]).map { r in
            [r.me.isEmpty ? "" : "Me (as heard): \(r.me)", r.it.isEmpty ? "" : "Hailback: \(r.it)"].filter { !$0.isEmpty }.joined(separator: "\n")
        }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    /// The × on the panel. A question on it counts as not answered.
    func dismiss() { hovering = false; pinned = false; Speaker.shared.stop(); cancel() }
    private func keepRound() {
        if Date().timeIntervalSince(lastTalk) > 180 { rounds = [] }
        let it = answer.isEmpty || answer == message ? message : message.isEmpty ? answer : "\(answer)\n\(message)"
        if !heard.isEmpty || !it.isEmpty, Date().timeIntervalSince(lastTalk) <= 180 { rounds = (rounds + [Round(me: heard, it: it)]).suffix(4) }
        heard = ""; message = ""; answer = ""; lastTalk = Date()
    }
    /// The main chat finished: its spoken line joins the conversation, unless you're talking right now.
    func mainSaid(_ text: String) {
        guard phase == .idle || phase == .note else { return }
        if message != text { keepRound() }
        answer = text; note(text, 12)
    }
    private func endWalk() { visited = nil; ready.values.forEach { $0.cancel() }; ready = [:] }

    private func ask(_ q: String, _ d: [String: Any], open sid: String?) {
        if let sid { store?.selected = sid }  // so you can see what you're agreeing to
        pending = (d, Date()); message = q; phase = .question
        VoicePanel.shared.show()
        Speaker.shared.speak(q, id: "voice")
        hideLater(Self.answerWithin)
    }
    private func say(_ s: String) { note(s, 9); Speaker.shared.speak(s, id: "voice") }
    private func note(_ s: String, _ sec: Double = 5) {
        Dictation.busy = false
        message = s; phase = .note; VoicePanel.shared.show(); hideLater(sec)
    }
    private func hideLater(_ sec: Double) {
        let me = turn, p = phase
        Task { try? await Task.sleep(for: .seconds(sec)); if me == turn, phase == p { if hovering || pinned { if p == .question || pinned { hideLater(3) }; return }; if p == .question { outcome("unanswered") }; pending = nil; phase = .idle; endWalk(); VoicePanel.shared.hide() } }
    }
    private func show(_ sid: String) { store?.selected = sid; NSApp.activate(ignoringOtherApps: true) }
    private func name(_ sid: String?) -> String { store?.sessions.first { $0.id == sid }?.title ?? "the chat" }
    /// Names the recogniser can't know: your chats and their folders.
    private func hints() -> [String] {
        ["Hailback", "terminate", "except", "end all finished chats", "what needs me"] + Array(Set((store?.sessions ?? []).flatMap { [$0.title, ($0.folder as NSString).lastPathComponent] })).filter { $0.count > 2 }
    }
}
