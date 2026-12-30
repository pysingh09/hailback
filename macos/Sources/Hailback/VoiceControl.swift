import AppKit
import SwiftUI

/// Tap ⌥` and talk, or hold it (or the avatar) while you speak. The server's Claude decides which chat and what to do.
/// It is a conversation: after each answer the microphone opens again by itself, a pause ends what you say, and it closes
/// when you say you're done, stay silent, or tap the key. While Hailback speaks you can talk over it, but only when its own voice is taken out of what
/// the microphone hears (LiveAudio); otherwise it stays closed until the answer is out, so it never hears itself.
@MainActor
final class VoiceControl: ObservableObject {
    static let shared = VoiceControl()
    enum Phase: Equatable { case idle, listening, thinking, question, sending, note }
    @Published private(set) var phase = Phase.idle { didSet { if phase == .idle, oldValue != .idle { leaveRound() }; face() } }
    @Published private(set) var heard = ""
    @Published private(set) var message = ""
    /// The rounds before this one, oldest first, so you see the conversation you're in. Opening the panel again starts an empty one; old ones are in the voice history.
    struct Round: Identifiable { let id = UUID(); let me, it: String }
    @Published private(set) var rounds: [Round] = []
    private var answer = ""  // what it first said in this round; `message` goes on to how it ended
    private var lastTalk = Date.distantPast
    weak var store: Store?

    /// The Desk's part in a conversation that is held there: your words belong to its card, and it shows the conversation itself.
    struct DeskLink {
        struct Job { let task: String?, sid: String?, tty: String?; var thread: Int? = nil; var path = "", queued = false, started = false, why = "" }  // your words gave a chat something to do; task: its name, "" when it's no new one
        var front: () -> Bool
        var card: () -> [String: Any]?               // sid, view, print, say, kind of the card you see
        var own: (String) -> String?                 // "later", "got it": the Desk does those itself, and says this
        var done: (_ heard: String, _ said: String, _ sid: String?, _ job: Job?) -> Void
        var later: () -> Void
        var open: () -> String? = { nil }            // in a thread: its chat ("" while that starts). A permission of another chat can't be answered there
        var threads: () -> [[String: Any]] = { [] }  // those on it: your words may go on with one
        var round: (_ heard: String, _ said: String) -> Void = { _, _ in }  // an exchange is over: it stays as messages
    }
    var desk: DeskLink?
    @Published private(set) var atDesk = false
    private var deskCard: [String: Any]?  // the card that was there when you began to speak
    private func panel() { if atDesk, desk?.front() == true { VoicePanel.shared.hide() } else { VoicePanel.shared.show() } }
    /// Nothing is being said, done or waited for: a card can be read out.
    var canHear: Bool { doing == 0 && !held && pending == nil && (phase == .note || (phase == .listening && !spoke)) }
    func leaveDesk() { if atDesk, phase != .idle { dismiss() }; atDesk = false }

    private var listener: SpeechListener?
    private var pending: (decision: [String: Any], at: Date)?  // what was read out and waits for your answer
    private var turn = 0            // each press starts a new one; anything still running for an older one is dropped
    private var held = false
    private var heldAt = Date.distantPast
    @Published private(set) var talking = false { didSet { if !talking { awaited = [:]; jobs = []; holding = false; deaf(); LiveAudio.shared.stopWhenQuiet() } } }  // a conversation: the microphone opens again after each answer
    @Published private(set) var opened = false       // the microphone really hears you: opening it takes about a second
    @Published private(set) var free = false   // the microphone is open without the key held: a pause ends what you say
    @Published private(set) var spoke = false  // you've said something since it opened
    /// The microphone stays closed until you turn it on again; the conversation stays.
    @Published private(set) var muted = false
    func toggleMute() {
        if holding { listen(free: true); return }  // closed because it waits: open it
        muted.toggle()
        if !muted { next(); return }
        deaf()
        guard phase == .listening else { return }
        turn += 1; listener?.cancel(); listener = nil; free = false; Dictation.busy = false
        phase = pending == nil ? .note : .question
    }
    /// Cuts in while it speaks: it stops, and listens.
    func interrupt() { Speaker.shared.stop() }
    // Waiting for what you asked for: the conversation has no time limit while a chat is still at it
    private var awaited: [String: (since: Date, seen: Bool)] = [:]  // by chat id, or "main", or "tty:…" for a chat that is starting
    /// The tasks you gave in this conversation, in your words, as the panel shows them. A finished one goes after a moment,
    /// and all of them when the conversation ends.
    struct Job: Identifiable, Equatable {
        enum State: String { case running = "working", queued, needsYou = "needs you", done, gone = "ended" }
        let id = UUID(), key: String, text: String  // key: the chat that does it, as in `awaited`
        var name: String, state: State, since: Date
    }
    @Published private(set) var jobs: [Job] = []
    static var doneFor = 8.0
    /// "2 working, 1 needs you"
    var tally: String {
        [Job.State.running, .queued, .needsYou, .done].compactMap { s in let n = jobs.filter { $0.state == s }.count; return n == 0 ? nil : "\(n) \(s == .needsYou && n > 1 ? "need you" : s.rawValue)" }.joined(separator: ", ")
    }
    private func give(_ key: String, _ task: String, queued: Bool = false, seen: Bool = false, startsIn: Double = 0) {
        awaited[key] = (Date().addingTimeInterval(startsIn), seen)
        let t = task.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        jobs.append(Job(key: key, text: t.prefix(1).uppercased() + t.dropFirst(), name: key == "main" ? "Main chat" : chat(key)?.title ?? "New chat", state: queued ? .queued : .running, since: Date()))
    }
    /// "Tell me when it's done": a task you already gave that chat is the same work, not a second one.
    private func follow(_ sid: String) {
        let mine = jobs.filter { chat($0.key)?.id == sid && $0.state != .done && $0.state != .gone }
        guard !mine.isEmpty else { give(sid, "Tell you when it's done", seen: true); return }
        if !awaited.keys.contains(where: { chat($0)?.id == sid }) { awaited[mine[0].key] = (Date(), true) }
    }
    /// What the panel shows, so that a question about it can be understood.
    private var onPanel: [String] { jobs.suffix(8).map { "\($0.text.prefix(120)) | \($0.name) | \($0.state.rawValue)" } }
    private func settle(_ key: String, _ state: Job.State) {
        let over: Set<Job.State> = [.done, .gone]
        let mine = Set(jobs.filter { $0.key == key && !over.contains($0.state) }.map(\.id))
        for i in jobs.indices where mine.contains(jobs[i].id) { jobs[i].state = state }
        guard over.contains(state), !mine.isEmpty else { return }  // one that asks you something stays
        Task { try? await Task.sleep(for: .seconds(Self.doneFor)); jobs.removeAll { mine.contains($0.id) && over.contains($0.state) } }
    }
    func open(_ j: Job) { if let s = chat(j.key) { show(s.id) } }
    /// The list of chats was read again: names and states of the jobs follow it.
    func look() {
        var now = jobs
        for i in now.indices where now[i].state != .done && now[i].state != .gone {
            guard let s = chat(now[i].key) else { continue }
            if now[i].key != "main" { now[i].name = s.title }
            if s.needsApproval { now[i].state = .needsYou } else if s.working {
                if now[i].state == .needsYou, awaited[now[i].key] == nil { awaited[now[i].key] = (Date(), true) }  // you answered it: it's on again
                if now[i].state != .queued { now[i].state = .running }
            }
        }
        if now != jobs { jobs = now }
        for j in jobs where j.state == .needsYou && awaited[j.key] == nil {  // dealt with somewhere else
            if let s = chat(j.key), !s.working, !s.asksYou, !s.needsApproval { settle(j.key, .done) }
        }
    }
    /// Nothing more was said and work is still running: the microphone is closed, the conversation waits for the result.
    @Published private(set) var holding = false { didSet { if holding != oldValue { face() } } }
    private func chat(_ key: String) -> Session? {
        store?.sessions.first { key == "main" ? $0.main == true : key.hasPrefix("tty:") ? $0.tty == String(key.dropFirst(4)) : $0.id == key }
    }
    var waitingFor: String {
        let names = awaited.keys.compactMap { $0 == "main" ? "the main chat" : chat($0)?.title }
        return names.count == 1 ? "Waiting for \(names[0])" : names.isEmpty ? "Waiting" : "Waiting for \(names.count) chats"
    }
    /// A chat finished its turn. True: this conversation was waiting for it, so its answer is said here.
    func finished(_ s: Session) -> Bool {
        let keys = awaited.keys.filter { chat($0)?.id == s.id }
        keys.forEach { awaited[$0] = nil; settle($0, s.asksYou ? .needsYou : .done) }
        return !keys.isEmpty && !(atDesk && desk?.front() == true)  // there its card says it
    }
    func awaits(_ s: Session) -> Bool { awaited.keys.contains { chat($0)?.id == s.id } }
    /// Before a result is said: get ready to be talked over.
    func wake() async {
        guard holding, Speaker.choice.hasPrefix("kokoro:") else { return }
        LiveAudio.shared.start(); await LiveAudio.shared.settled()
    }
    static var look = 2.0, startWithin = 20.0
    private func hold() {
        turn += 1; free = false; listener?.cancel(); listener = nil; Dictation.busy = false
        LiveAudio.shared.stopWhenQuiet()
        phase = .note; holding = true
        let me = turn
        Task {
            while me == turn, holding {
                for (key, w) in awaited {
                    let s = chat(key)
                    if s?.working == true { awaited[key]?.seen = true }
                    else if Date().timeIntervalSince(w.since) > Self.startWithin, !w.seen || s == nil {  // so quick that it was never seen working, or gone
                        if let s { if !atDesk { store?.readAnswer(s) } } else { settle(key, .gone) }
                        awaited[key] = nil
                    }
                }
                if awaited.isEmpty {  // its answer is on its way; if there is none, ask what's next
                    try? await Task.sleep(for: .seconds(Self.look * 4))
                    if me == turn, holding { holding = false; nudge() }
                    return
                }
                try? await Task.sleep(for: .seconds(Self.look))
            }
        }
    }

    // Listening while it speaks
    private var over: SpeechListener? { didSet { if canCutIn != (over != nil) { canCutIn = over != nil } } }
    @Published private(set) var canCutIn = false
    private var overText = "", overTry = 0, saying: Set<String> = []
    private static let risky: Set<String> = ["api/voice/answer", "api/key", "api/screen-choose"]
    static func words(_ t: String) -> [String] { t.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init) }

    /// It starts to say this, with its own voice kept out of the microphone: you can talk over it.
    func speaking(_ text: String) {
        saying = Set(Self.words(text))
        // the words of an approval are read out: those can never be what approves it
        let post = (pending?.decision["post"] as? [String: Any])?["path"] as? String ?? ""
        guard talking, !muted, !held, live, over == nil, phase != .listening, !Self.risky.contains(post), !(atDesk && desk?.card()?["kind"] as? String == "approval") else { return }
        overTry += 1; overText = ""
        let me = overTry
        Task {
            let l = await LiveSpeech.make()
            guard me == overTry, Speaker.shared.speakingID != nil else { return }
            over = l
            do {
                try await l.start(hints: hints()) { [weak self, weak l] t in
                    guard let self, let l else { return }
                    if self.over === l { self.cutIn(t) } else if self.listener === l { self.hear(t, self.turn) }
                }
                if over !== l && listener !== l { l.cancel() }  // closed while it was opening
            } catch { l.cancel(); if over === l { over = nil } }
        }
    }
    /// It can't hear you while it speaks any more.
    func deaf() { overTry += 1; over?.cancel(); over = nil; overText = "" }
    /// A sound, loud enough for a voice: it holds on. No words after it (a cough, a door): it goes on speaking.
    func voiceHeard() {
        guard over != nil, Speaker.shared.speakingID != nil else { return }
        LiveAudio.shared.pause()
        let me = overTry
        Task { try? await Task.sleep(for: .seconds(Self.cough)); if me == overTry, over != nil { LiveAudio.shared.resume() } }
    }
    static var cough = 1.6
    private var going: [String: Any]?  // what the countdown is for
    private var halted = false         // `pending` is something you talked over: "yes, do it" lets it go after all
    /// You spoke while it said what it was about to do. It stops; whether that was a yes or a no is in what you say.
    private func halt() {
        guard var d = going, d["post"] is [String: Any] else { outcome("cancelled"); return }
        going = nil; d["confirm"] = d["say"]; d["halted"] = true; pending = (d, Date()); halted = true
    }
    /// Words while it speaks: it stops, and what you say becomes your turn.
    private func cutIn(_ t: String) {
        let said = Self.words(t)
        guard !said.isEmpty, !saying.isSuperset(of: said) || ["stop", "wait", "no", "yes"].contains(said[0]) else { return }  // a bit of its own voice
        overText = t
        if phase == .sending { turn += 1; HotKey.escape.unregister(); halt(); phase = .note }  // talking stops what was about to go
        if Speaker.shared.speakingID != nil { Speaker.shared.stop() } else { next() }
    }

    private var kept = false, openedAt: Date?, lastWord = Date()
    private var before: (rounds: [Round], heard: String, message: String, answer: String)?  // to go back to when it wasn't for us
    private var nudged = false      // it asked "Anything else?" since you last spoke
    private var strikes = 0         // heard twice in a row, not meant for us: other people are talking, so it closes
    private var doing = 0           // carrying something out: the microphone waits for how it went
    private var live = true         // the recogniser hears words as you speak; without that a pause can't be noticed
    private var later: String?      // what the main chat said while you were talking
    static var firstSilence = 12.0, silence = 30.0, lastSilence = 20.0, answerSilence = 45.0, tap = 0.4, settle = 0.35, longest = 60.0
    static var keepsGoing: Bool { UserDefaults.standard.bool(forKey: Prefs.voiceTalk) }
    /// How long a pause ends what you say: longer when the sentence is clearly not finished.
    static func pause(_ heard: String) -> Double {
        let last = heard.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }).last.map(String.init) ?? ""
        let open: Set<String> = ["and", "or", "but", "so", "to", "the", "a", "an", "of", "for", "in", "on", "with", "that", "if", "then", "because", "is", "my", "um", "uh", "like", "also"]
        return open.contains(last) || heard.hasSuffix(",") ? 3.2 : heard.last.map { ".?!".contains($0) } == true ? 1.2 : 1.7
    }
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
        heldAt = Date(); muted = false
        if phase == .listening, free, listener != nil { held = true; return }  // it's open already: release() says what this was
        if phase == .sending { halt() }  // talking again stops what was about to go
        if phase == .idle { startEmpty() }
        held = true; listen(free: false)
    }

    /// The avatar's Talk button: starts a conversation, like a tap of the key; in one, it ends it.
    func tap() {
        if talking { dismiss(); return }
        if Self.on, Self.keepsGoing { LiveAudio.shared.start() }  // noise and its own voice are taken out from your first word on
        press(); release()
    }

    private func listen(free f: Bool) {
        turn += 1
        let me = turn
        atDesk = desk?.front() == true; deskCard = atDesk ? desk?.card() : nil
        talking = Self.keepsGoing; holding = false; free = f; spoke = false; kept = !f; openedAt = nil; opened = false; before = nil
        Speaker.shared.stop()  // before the microphone opens, so its voice is never taken for yours
        HotKey.escape.unregister()
        listener?.cancel(); listener = nil
        if f, let l = over {  // it was listening already: go on with that, so no word is lost
            let t = overText
            over = nil; overText = ""; overTry += 1; listener = l
            phase = .listening; Dictation.busy = true; openedAt = Date(); opened = true; panel()
            if !t.isEmpty { hear(t, me) }
            watch(me)
            return
        }
        deaf()
        if !f { keepRound() }  // by itself: the answer (or question) stays in view until you speak
        phase = .listening
        Dictation.busy = true
        panel()
        Task {
            _ = try? await HailbackAPI.shared.post("api/voice/warm", [:])
        }
        Task {
            guard await LiveSpeech.microphoneAllowed() else { if me == turn { talking = false; say(SpeechProblem.noMicrophone.localizedDescription) }; return }
            let l = await LiveSpeech.make()
            guard me == turn, held || free else { return }
            live = !(l is WhisperListener)
            if !live, !held { talking = false; free = false; note("Hold the key while you speak"); return }
            listener = l
            do { try await l.start(hints: hints()) { t in self.hear(t, me) } }
            catch { l.cancel(); if me == turn { listener = nil; talking = false; say(error.localizedDescription) }; return }
            guard me == turn else { l.cancel(); return }  // stopped while the microphone was still opening: close it
            openedAt = Date(); opened = true
            if !held && !free { finish(me) } else { watch(me) }
        }
    }

    private func hear(_ t: String, _ me: Int) {
        guard me == turn, phase == .listening, !Self.words(t).isEmpty, t != heard || !spoke else { return }
        if !kept { kept = true; before = (rounds, heard, message, answer); keepRound() }
        if !spoke { deskCard = atDesk ? desk?.card() : nil }
        heard = t; spoke = true; lastWord = Date()
    }

    /// While the microphone is open without the key: a pause sends what you said, silence closes it.
    private func watch(_ me: Int) {
        Task {
            while me == turn, phase == .listening, listener != nil {
                if free, !held, let openedAt {
                    let open = Date().timeIntervalSince(openedAt)
                    if spoke, Date().timeIntervalSince(lastWord) > Self.pause(heard) || open > Self.longest { finish(me); return }
                    let empty = rounds.isEmpty && heard.isEmpty && message.isEmpty  // opened, and nothing said yet
                    let most = nudged ? Self.lastSilence : pending != nil ? Self.answerSilence : empty ? Self.firstSilence : Self.silence
                    if !spoke, open > most { if !awaited.isEmpty, pending == nil { hold() } else if nudged || pending != nil || empty { rest() } else { nudge() }; return }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// You may be thinking: it asks once before it closes.
    private func nudge() {
        turn += 1; free = false; listener?.cancel(); listener = nil; Dictation.busy = false
        keepRound(); nudged = true
        ask("Anything else?", ["do": "ask", "say": "Anything else?"], open: nil)
    }

    /// Nobody spoke: the microphone closes. A question can still be answered with the key or its buttons.
    private func rest() {
        turn += 1; talking = false; free = false; strikes = 0
        listener?.cancel(); listener = nil; Dictation.busy = false
        if nudged { nudged = false; pending = nil }
        if let p = pending {
            let left = Self.answerWithin - Date().timeIntervalSince(p.at)
            if left > 3 { phase = .question; hideLater(left); return }
            outcome("unanswered"); pending = nil
        }
        endWalk()
        if message.isEmpty { phase = .idle; VoicePanel.shared.hide() } else { phase = .note; hideLater(2) }
    }

    /// The answer is out: the microphone opens again, once nothing is being said or done.
    func next() {
        guard talking || later != nil, doing == 0, !holding else { return }
        let me = turn
        Task {
            try? await Task.sleep(for: .seconds(Self.settle))
            guard me == turn, doing == 0, !held, phase == .note || phase == .question, Speaker.shared.speakingID == nil else { return }
            if phase == .note, let t = later { let from = laterReads; later = nil; laterReads = []; if mainSaid(t, from) { Speaker.shared.speak(t, id: "voice") }; return }
            guard talking, live, !muted else { return }
            guard !Self.locked else { talking = false; return }
            listen(free: true)
        }
    }
    private static var locked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }

    func release() {
        guard held else { return }
        held = false
        if Date().timeIntervalSince(heldAt) < Self.tap, Self.keepsGoing, phase == .listening, live {
            if !free { free = true; return }      // a tap: talk freely, a pause ends it
            if spoke { finish(turn) } else { rest() }  // a tap while it was open: send it, or that's all
            return
        }
        if listener != nil { finish(turn) }
        else { Task { try? await Task.sleep(for: .milliseconds(400)); if phase == .listening, !held, listener == nil { note("Hold the key while you speak") } } }
    }

    /// Dragging the avatar, Escape, or turning it off: nothing is sent.
    func cancel() {
        if pending != nil || phase == .sending { outcome("cancelled") }
        turn += 1; held = false; talking = false; free = false; muted = false; nudged = false; strikes = 0; later = nil; laterReads = []; pending = nil; halted = false; endWalk()
        listener?.cancel(); listener = nil
        Dictation.busy = false
        HotKey.escape.unregister()
        phase = .idle; VoicePanel.shared.hide()
    }

    private func finish(_ me: Int) {
        guard me == turn, let l = listener else { return }
        listener = nil; phase = .thinking
        let open = free; free = false
        if talking, Speaker.choice.hasPrefix("kokoro:") { LiveAudio.shared.start() }  // ready by the time it answers
        Task {
            var text = await l.stop()
            if Self.words(text).isEmpty { text = "" }  // a lone "."
            Dictation.busy = held
            guard me == turn else { return }
            heard = text
            guard !text.isEmpty else { if open { message = ""; rest(); return }; talking = false; note("I didn't hear anything"); return }
            if atDesk, let s = desk?.own(text) { if pending != nil { outcome("cancelled") }; pending = nil; halted = false; strikes = 0; nudged = false; answer = s; note(s); return }
            var asked: [String: Any]?
            if let p = pending, Date().timeIntervalSince(p.at) < Self.answerWithin { asked = p.decision }
            let was = pending, wasHalted = halted; pending = nil; halted = false
            var body: [String: Any] = ["heard": text, "open": store?.selected ?? "", "keep": Self.keep, "open_mic": open, "tasks": onPanel,
                                       "said": reads.filter { Date().timeIntervalSince($0.at) < 300 }.map { ["sid": $0.sid, "text": String($0.text.suffix(500))] },
                                       "earlier": rounds.map { ["me": String($0.me.prefix(300)), "it": String($0.it.prefix(300))] }]
            if let asked { body["asked"] = asked }
            if atDesk { body["open"] = desk?.open() ?? ""; if desk?.open() == nil { body["threads"] = desk?.threads() ?? [] }; if let c = deskCard { body["card"] = c } }
            guard let d = try? await HailbackAPI.shared.post("api/voice/decide", body) else {
                if me == turn { talking = false; say("Hailback's server didn't answer. Nothing was done.") }
                return
            }
            guard me == turn else { return }
            if d["ignored"] as? Bool == true {  // other people, or a TV: as if it wasn't said
                if let b = before { rounds = b.rounds; heard = b.heard; message = b.message; answer = b.answer; onDesk = atDesk && !b.heard.isEmpty } else { heard = "" }
                pending = was; halted = wasHalted; strikes += 1
                if strikes < 3, talking { listen(free: true) } else { rest() }
                return
            }
            strikes = 0; nudged = false
            let act = d["do"] as? String ?? "none"
            if wasHalted, was != nil, act != "run" { outcome("cancelled") }
            if ["send", "main", "new", "end", "bye"].contains(act) { reads = [] }  // answered, or on to something else
            carryOut(d, me)
        }
    }

    private func carryOut(_ said: [String: Any], _ me: Int) {
        var d = said
        // no card was there when you spoke, so nothing on the Desk shows what it's about: it asks first, unless your word is enough (voice_trust)
        if atDesk, deskCard == nil, d["trust"] as? Bool != true, d["post"] is [String: Any], d["do"] as? String != "run", (d["confirm"] as? String ?? "").isEmpty {
            let words = d["text"] as? String ?? "", what = (d["say"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            d["confirm"] = (what.isEmpty ? "I would do that" : what) + (words.isEmpty ? "" : ": “\(words)”") + ". Go ahead?"; d["wait"] = nil
        }
        lastTalk = Date()
        let act = d["do"] as? String ?? "none", sid = d["sid"] as? String
        let confirm = d["confirm"] as? String ?? "", text = d["say"] as? String ?? ""
        answer = confirm.isEmpty ? text : confirm; message = answer
        let post = d["post"] as? [String: Any]
        if atDesk, Self.risky.contains(post?["path"] as? String ?? ""),
           deskCard?["kind"] as? String != "approval" || deskCard?["sid"] as? String != (post?["body"] as? [String: Any])?["sid"] as? String {
            say("That permission isn't on the Desk right now, so I did nothing. Open that chat to answer it."); return  // you can't see it
        }
        if !confirm.isEmpty { ask(confirm, d, open: sid); return }
        if let wait = d["wait"] as? Double, wait == 0 {  // plain and clear: it happens now, and you hear what
            Speaker.shared.speak(text, id: "voice")
            Task { await run(d, me) }
            return
        }
        if let wait = d["wait"] as? Double {  // it goes ahead by itself: this long to stop it
            let words = d["text"] as? String ?? ""  // the exact message, on the panel
            going = d; phase = .sending; message = text + (words.isEmpty ? "" : "\n“\(words)”"); panel()
            Speaker.shared.speak(text, id: "voice")
            HotKey.escape.onPress = { [weak self] in Speaker.shared.stop(); self?.cancel() }
            HotKey.escape.register()
            Task {
                try? await Task.sleep(for: .seconds(wait))
                guard me == turn, phase == .sending else { return }
                HotKey.escape.unregister()
                phase = .thinking  // from here on it happens: talking no longer stops it
                await run(d, me)
            }
            return
        }
        switch act {
        case "open":
            if let sid { show(sid) }
            text.isEmpty ? note("Opened \(name(sid))") : say(text)
        case "next" where atDesk: desk?.later(); note("Okay")
        case "next":
            walk(me)
        case "wait":
            if let sid { follow(sid) }
            say(text)
        case "stop" where visited != nil: endWalk(); note("Okay")
        case "stop", "bye": talking = false; endWalk(); note("Okay", 2)  // the conversation is over
        case "no": if visited != nil { walk(me) } else { note("Okay, I won't") }
        case "ask": ask(text, d, open: nil)
        case "run", "interrupt", "main": Task { await run(d, me) }
        default: say(text.isEmpty ? "I didn't get that." : text)
        }
    }

    /// Does what was agreed. The server refuses if the chat asks or says something else by now.
    private func run(_ d: [String: Any], _ me: Int) async {
        guard let p = d["post"] as? [String: Any], let path = p["path"] as? String, var body = p["body"] as? [String: Any] else { note("Nothing to do"); return }
        doing += 1; defer { doing -= 1; next() }
        let words = heard  // you may be saying something else by the time it's done
        if atDesk, Self.risky.contains(path), let here = desk?.open(), here != body["sid"] as? String { outcome("cancelled"); if me == turn { say("That permission is for another chat, not this thread. I did nothing.") }; return }
        if path == "api/voice/end-many" { note("Ending them…") }
        if path.hasPrefix("api/voice/") { body["keep"] = Self.keep }
        var r: [String: Any]?, lost = ""
        switch await HailbackAPI.shared.deliver(path, body) { case .answered(let a): r = a; case .refused(let why), .open(_, let why, _): lost = why }
        if !path.hasPrefix("api/voice/"), lost.isEmpty {  // the server notes its own
            outcome(r?["ok"] as? Bool != true ? "failed" : path == "api/new" ? "started" : "done")
        }
        store?.refresh()
        if talking, r?["ok"] as? Bool == true {  // the conversation stays until these have answered
            if path == "api/voice/main" { give("main", body["text"] as? String ?? "", queued: r?["queued"] as? Bool == true) }
            if path == "api/voice/send", let sid = body["sid"] as? String { give(sid, body["text"] as? String ?? "", queued: r?["queued"] as? Bool == true) }
            if path == "api/new", let tty = r?["tty"] as? String, !(body["prompt"] as? String ?? "").isEmpty { give("tty:" + tty, body["prompt"] as? String ?? "", startsIn: 40) }  // it has to start first
        }
        if atDesk, r?["ok"] as? Bool == true { 
            let sid = path == "api/voice/main" ? r?["sid"] as? String : body["sid"] as? String, gives = ["api/voice/send", "api/voice/main", "api/new"].contains(path)
            desk?.done(words, d["say"] as? String ?? "Done.", body["sid"] as? String, gives ? .init(task: d["task"] as? String, sid: sid, tty: sid == nil ? r?["tty"] as? String : nil, thread: d["thread"] as? Int, path: path, queued: r?["queued"] as? Bool == true, started: path == "api/voice/main" && r?["tty"] is String, why: d["why"] as? String ?? "") : nil)
            if me == turn { onDesk = true } }
        guard me == turn else { return }
        if let said = r?["said"] as? String { say(said) }
        else if r?["ok"] as? Bool == true {
            if path == "api/new", !atDesk, let tty = r?["tty"] as? String { store?.openWhenListed(tty: tty) }
            note(path == "api/voice/main" ? "The main chat is on it" : path == "api/new" ? "Starting the new chat…" : path == "api/voice/end" ? "Chat ended" : r?["queued"] as? Bool == true ? "Queued: it's still working" : path == "api/voice/send" ? "Sent" : "Done")
            if visited != nil { try? await Task.sleep(for: .milliseconds(700)); if me == turn { walk(me) } }
        }
        else if r?["error"] as? String == "changed" { say("That chat has moved on since I asked, so I did nothing. Take another look.") }
        else if !lost.isEmpty { say(lost) }  // it may have gone: never "that didn't work"
        else { say("That didn't work: \(r?["error"] as? String ?? "no answer from the server").") }
    }

    /// "What needs me?": opens the next waiting chat, reads out what it wants, and waits for your answer.
    private static var keep: Bool { UserDefaults.standard.bool(forKey: Prefs.voiceHistory) }
    private func walk(_ me: Int) {
        let start = visited == nil
        let left = (store?.waitingQueue ?? []).filter { !(visited ?? []).contains($0.id) }
        guard let n = left.first else { endWalk(); say(start ? "Nothing needs you." : "That's all of them."); return }
        visited = (visited ?? []).union([n.id])
        show(n.id); message = "Looking at \(n.title)…"; phase = .thinking; panel()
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
    var canAnswer: Bool { (phase == .question || (phase == .listening && free && !spoke)) && pending?.decision["post"] is [String: Any] && !(pending?.decision["confirm"] as? String ?? "").isEmpty }
    /// The chat whose permission or choice a yes would answer now.
    var permissionFor: String? {
        guard let p = pending?.decision["post"] as? [String: Any], Self.risky.contains(p["path"] as? String ?? "") else { return nil }
        return (p["body"] as? [String: Any])?["sid"] as? String
    }
    private var askedCard: [String: Any]?
    func click(yes: Bool) {
        guard canAnswer, let d = pending?.decision else { return }
        if yes, atDesk, let sid = permissionFor {  // only while the card you were asked about is still the one in view
            let c = desk?.card(), same = ["sid", "view", "print"].allSatisfy { c?[$0] as? String == askedCard?[$0] as? String }
            guard c?["sid"] as? String == sid, same else { pending = nil; outcome("cancelled"); say("That card has changed since I asked, so I did nothing."); return }
        }
        pending = nil; turn += 1; Speaker.shared.stop()
        listener?.cancel(); listener = nil; free = false; Dictation.busy = false; deaf()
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
    /// The avatar is the face of this conversation.
    func face() {
        let speaking = Speaker.shared.speakingID != nil && (phase == .question || phase == .note || phase == .sending || Speaker.shared.speakingID == "voice")
        switch phase {
        case .listening: AvatarPanel.shared.talk = .listen
        case .thinking: AvatarPanel.shared.talk = .think
        case .question, .sending: AvatarPanel.shared.talk = speaking ? .talk : .listen
        case .note: AvatarPanel.shared.talk = speaking ? .talk : holding ? nil : .wait
        case .idle: AvatarPanel.shared.talk = speaking ? .talk : nil
        }
    }
    private func startEmpty() { rounds = []; heard = ""; message = ""; answer = ""; onDesk = false }
    /// This exchange is among the Desk's messages already.
    @Published private(set) var onDesk = false
    private func leaveRound() {
        guard atDesk, !onDesk, !heard.isEmpty, !message.isEmpty || !answer.isEmpty else { return }
        onDesk = true; desk?.round(heard, answer.isEmpty ? message : answer)
    }
    private func keepRound() {
        leaveRound()
        if Date().timeIntervalSince(lastTalk) > 180 { rounds = [] }
        let it = answer.isEmpty || answer == message ? message : message.isEmpty ? answer : "\(answer)\n\(message)"
        if !heard.isEmpty || !it.isEmpty, Date().timeIntervalSince(lastTalk) <= 180 { rounds = (rounds + [Round(me: heard, it: it)]).suffix(4) }
        heard = ""; message = ""; answer = ""; onDesk = false; lastTalk = Date()
    }
    /// The main chat, or one this conversation waits for, finished: its spoken line joins the conversation. While you're talking it waits for its turn (false).
    func mainSaid(_ text: String, from sid: String? = nil) -> Bool { mainSaid(text, [sid].compactMap { $0 }.map { ($0, text, Date()) }) }
    /// What chats said aloud here lately: "yes, let's do it" is for the last one, whichever chat is open.
    private var reads: [(sid: String, text: String, at: Date)] = [], laterReads: [(sid: String, text: String, at: Date)] = []
    private func mainSaid(_ text: String, _ from: [(sid: String, text: String, at: Date)]) -> Bool {
        if phase == .listening, free, !spoke, pending == nil {  // open, but you hadn't said anything
            turn += 1; listener?.cancel(); listener = nil; free = false; Dictation.busy = false
        } else if phase != .idle && phase != .note { later = [later, text].compactMap { $0 }.joined(separator: " "); laterReads += from; return false }
        reads = (reads + from.map { ($0.sid, $0.text, Date()) }).suffix(3)
        holding = false
        if phase == .idle { startEmpty() } else if message != text { keepRound() }
        answer = text; note(text, 12)
        return true
    }
    private func endWalk() { visited = nil; ready.values.forEach { $0.cancel() }; ready = [:] }

    private func ask(_ q: String, _ d: [String: Any], open sid: String?) {
        if let sid, !atDesk { store?.selected = sid }  // so you can see what you're agreeing to
        pending = (d, Date()); askedCard = deskCard; message = q; phase = .question
        panel()
        Speaker.shared.speak(q, id: "voice")
        hideLater(Self.answerWithin); next()
    }
    private func say(_ s: String) { note(s, 9); Speaker.shared.speak(s, id: "voice") }
    private func note(_ s: String, _ sec: Double = 5) {
        Dictation.busy = false
        message = s; phase = .note; panel(); hideLater(sec); next()
    }
    private func hideLater(_ sec: Double) {
        let me = turn, p = phase
        Task { try? await Task.sleep(for: .seconds(sec)); if me == turn, phase == p { if muted { hideLater(3); return }; if p == .note, Speaker.shared.speakingID != nil { hideLater(2); return }; if hovering || pinned { if p == .question || pinned { hideLater(3) }; return }; if p == .question { outcome("unanswered") }; pending = nil; phase = .idle; endWalk(); VoicePanel.shared.hide() } }
    }
    private func show(_ sid: String) { store?.selected = sid; NSApp.activate(ignoringOtherApps: true) }
    private func name(_ sid: String?) -> String { store?.sessions.first { $0.id == sid }?.title ?? "the chat" }
    /// Names the recogniser can't know: your chats and their folders.
    func hints() -> [String] {
        ["Hailback", "terminate", "except", "end all finished chats", "what needs me"] + Array(Set((store?.sessions ?? []).flatMap { [$0.title, ($0.folder as NSString).lastPathComponent] })).filter { $0.count > 2 }
    }
}
