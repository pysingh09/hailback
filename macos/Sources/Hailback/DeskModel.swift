import CoreGraphics
import Foundation
import SwiftUI

/// What the server says for the Desk (GET /api/desk).
struct DeskChoice: Decodable, Equatable { let label: String; var about: String? = nil, key: String? = nil, index: Int? = nil }
struct DeskRequest: Decodable, Equatable { let text: String; let whole: Bool; var note: String? = nil; let choices: [DeskChoice] }
struct DeskCard: Decodable, Equatable {
    let sid: String, title: String, view: String, print: String, kind: String  // approval, question, stuck, result
    let say: String, ask: String, yes: String, summary: String                 // summary: ready, making, failed, none
    let since: Double
    let request: DeskRequest?
}
struct DeskChat: Decodable, Equatable { let sid: String, title: String, view: String }
struct DeskNews: Decodable, Equatable { var cards: [DeskCard] = [], finished: [DeskCard] = [], working: [DeskChat] = [], chats: [DeskChat] = [] }

/// A chat's words with their bold, code and links. Only web links work: a chat could write one that opens a file or an app.
enum DeskText {
    static func web(_ u: URL) -> Bool { ["http", "https"].contains(u.scheme?.lowercased() ?? "") }
    static func marks(_ t: String) -> AttributedString {
        guard var a = try? AttributedString(markdown: t, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return AttributedString(t) }
        for r in Array(a.runs) { if let u = r.link, !web(u) { a[r.range].link = nil } }
        return a
    }
}

/// The same words heard twice: live by macOS, and once more, whole, by Whisper, which knows your project names and copes with noise.
enum HeardTwice {
    static func words(_ t: String) -> [String] { t.lowercased().replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init) }
    private static let refusals: Set<String> = ["no", "not", "don't", "dont", "stop", "cancel", "never", "wait", "nope", "nah"]
    /// One or two words ("yes", "stop") are taken as they were: that's quick, and Whisper makes things up from very short sound.
    static func worthIt(_ live: String) -> Bool { words(live).count > 2 }
    /// Whisper's, unless it's clearly something else, or lost a "no" that was heard.
    static func better(live: String, whole: String?) -> String {
        guard let w = whole?.trimmingCharacters(in: .whitespacesAndNewlines), worthIt(live) else { return live }
        let a = words(live), b = words(w)
        guard b.count * 2 > a.count, b.count <= a.count * 2 + 2 else { return live }
        if !refusals.isDisjoint(with: a), refusals.isDisjoint(with: b) { return live }
        return w
    }
}

/// Your voice in the Desk's box: words are written after what's there, and nothing is sent. What you type wins.
struct SpokenDraft {
    let base: String
    private(set) var shown: String
    init(_ draft: String) { base = draft; shown = draft }
    /// The box with these words in it, or nil when you changed it yourself meanwhile: then it's yours, and listening ends.
    mutating func with(_ words: String, box: String) -> String? {
        guard box == shown else { return nil }
        let w = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if !w.isEmpty { shown = base + (base.isEmpty || base.last?.isWhitespace == true ? "" : " ") + w }
        return shown
    }
}

/// The conversation on the Desk, from the moment you open it: what your chats bring you and what you answer, oldest first.
/// No views here: tools/desk_check tests it.
struct DeskThread {
    struct Entry: Identifiable, Equatable {
        enum What: Equatable {
            case waits(DeskCard)          // a chat that needs you; its buttons work while `over` is empty
            case finished(DeskCard)
            case me(String, to: String)   // to: the chat's name, or empty
            case hailback(String)         // Hailback's own answer
            case note(String)             // why nothing was sent
            case doing(String)            // about to happen by itself, while `over` is empty: you can stop it
            case confirm(String)          // Hailback asks before it does something
        }
        enum Sent: Equatable { case going, gone, failed(String) }
        let id: Int, at: Double
        var what: What
        var over = ""                     // why there is nothing to answer any more
        var sent = Sent.gone
        var read = false                  // read aloud
        var card: DeskCard? { switch what { case .waits(let c), .finished(let c): return c; default: return nil } }
        var waiting: Bool { if case .waits = what { return over.isEmpty }; return false }
    }
    static let settle = 0.6  // seconds after something comes in before buttons work: the click was meant for what was there before
    static let most = 200
    private(set) var news = DeskNews(), entries: [Entry] = []
    private(set) var focus: Int?          // the one being talked about aloud
    private var last = 0, moved = 0.0, past: Set<String> = [], later: Set<Int> = [], answered: [String: String] = [:]

    private static func stamp(_ c: DeskCard) -> String { c.sid + c.view + c.print }
    func ready(_ now: Double) -> Bool { now - moved >= Self.settle }
    func entry(_ id: Int?) -> Entry? { entries.first { $0.id == id } }
    var waiting: [Entry] { entries.filter(\.waiting) }
    /// The one a plain "yes" can only mean. With two waiting there is none: you say which.
    var only: Entry? { let w = waiting.filter { $0.card?.kind != "stuck" }; return w.count == 1 ? w[0] : nil }

    /// Opened: an empty page. What had finished before that is the past; what still waits for you isn't.
    init(finished: [DeskCard] = [], opened: Double = 0) { past = Set(finished.filter { $0.since < opened }.map(Self.stamp)) }

    mutating func update(_ n: DeskNews, now: Double) {
        news = n
        var new: [Entry.What] = []
        for c in n.cards {
            if answered[c.sid] == Self.stamp(c) { continue }  // the server's list is from before your answer
            answered[c.sid] = nil
            if let i = entries.lastIndex(where: { if case .waits(let o) = $0.what { return Self.stamp(o) == Self.stamp(c) }; return false }) {
                if entries[i].what != .waits(c) { entries[i].what = .waits(c) }  // its summary came
                if !entries[i].over.isEmpty { entries[i].over = ""; moved = now }
            } else if let i = entries.lastIndex(where: { if case .finished(let o) = $0.what { return Self.stamp(o) == Self.stamp(c) }; return false }) {
                entries[i].what = .waits(c); entries[i].over = ""; entries[i].read = false; moved = now  // listed as finished until its summary said it asks something
            } else { new.append(.waits(c)) }
        }
        let live = Set(n.cards.map(Self.stamp))
        for i in entries.indices where entries[i].waiting && !live.contains(Self.stamp(entries[i].card!)) {
            entries[i].over = n.cards.contains { $0.sid == entries[i].card!.sid } ? "It moved on" : "No longer waiting"
        }
        for c in n.finished where !past.contains(Self.stamp(c)) {
            if let i = entries.lastIndex(where: { if case .finished(let o) = $0.what { return Self.stamp(o) == Self.stamp(c) }; return false }) {
                if entries[i].what != .finished(c) { entries[i].what = .finished(c) }
            } else { new.append(.finished(c)) }
        }
        func since(_ w: Entry.What) -> Double { switch w { case .waits(let c), .finished(let c): return c.since; default: return 0 } }
        for w in new.sorted(by: { since($0) < since($1) }) { add(w, now: now) }
        if let f = focus, entry(f)?.waiting != true { focus = nil }
    }
    /// Still waiting for a summary that can't come any more: the server no longer lists that answer (it was opened, answered
    /// or marked as seen meanwhile). They get the chat's own words instead, or they would say "Reading…" for ever.
    var orphans: [Entry] {
        let live = Set((news.cards + news.finished).map(Self.stamp))
        return entries.filter { $0.card?.summary == "making" && !live.contains(Self.stamp($0.card!)) }
    }
    mutating func fill(_ id: Int, _ say: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }), let c = entries[i].card, c.summary == "making" else { return }
        let n = DeskCard(sid: c.sid, title: c.title, view: c.view, print: c.print, kind: c.kind, say: say, ask: c.ask, yes: c.yes, summary: "none", since: c.since, request: c.request)
        if case .waits = entries[i].what { entries[i].what = .waits(n) } else { entries[i].what = .finished(n) }
    }
    @discardableResult mutating func add(_ w: Entry.What, sent: Entry.Sent = .gone, now: Double) -> Int {
        last += 1; moved = now
        entries.append(Entry(id: last, at: now, what: w, sent: sent))
        while entries.count > Self.most, let i = entries.firstIndex(where: { !$0.waiting }) { entries.remove(at: i) }
        return last
    }
    /// Where your words turned out to go.
    mutating func went(_ id: Int, to: String) { if let i = entries.firstIndex(where: { $0.id == id }), case .me(let t, _) = entries[i].what { entries[i].what = .me(t, to: to) } }
    mutating func sent(_ id: Int, _ how: Entry.Sent) { if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].sent = how } }
    /// Answered: closed at once, not only when the server's next list says so. The chat comes back when it asks something new.
    mutating func done(_ id: Int, _ how: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].over.isEmpty else { return }
        entries[i].over = how
        if case .waits(let c) = entries[i].what { answered[c.sid] = Self.stamp(c) }
        if focus == id { focus = nil }
    }
    /// These messages as plain text, in order, each with who said it.
    func text(of ids: Set<Int>) -> String {
        entries.filter { ids.contains($0.id) }.map { e in
            switch e.what {
            case .me(let t, let to): return (to.isEmpty ? "You: " : "You, to \(to): ") + t
            case .hailback(let t), .note(let t), .doing(let t), .confirm(let t): return "Hailback: " + t
            case .waits(let c), .finished(let c):
                let parts = [c.say, c.yes.isEmpty ? c.ask : c.yes, c.request?.text ?? ""] + (c.request?.choices ?? []).map { "- " + $0.label }
                return "\(c.title): " + parts.filter { !$0.isEmpty }.joined(separator: "\n")
            }
        }.joined(separator: "\n\n")
    }
    /// How something that was already closed turned out.
    mutating func end(_ id: Int, _ how: String) { if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].over = how } }
    /// What was said about a chat's request, if that is still the one waiting.
    mutating func done(sid: String) { if let e = waiting.last(where: { $0.card?.sid == sid }) { done(e.id, "Answered") } }

    // MARK: aloud

    /// What is read out next. In a conversation one that waits for you is talked about until you answer it or say later,
    /// so your "yes" can't be for another. A summary that isn't there yet is waited for.
    func toRead(talking: Bool) -> Entry? {
        if talking, let f = entry(focus), f.waiting, f.read { return nil }
        return entries.first { e in !e.read && e.card != nil && e.over.isEmpty && e.card?.summary != "making" }
    }
    mutating func wasRead(_ id: Int) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].read = true; focus = entries[i].waiting ? id : nil
    }
    /// What spoken words are about: the one read out, or the only one there is.
    func about(_ now: Double) -> Entry? {
        guard ready(now) else { return nil }  // it only just came: your words were for the one before
        if let f = entry(focus), f.waiting { return f }
        if !waiting.isEmpty { return only.flatMap { later.contains($0.id) ? nil : $0 } }
        // also when that chat has gone on since: the server is told what you saw, and decides what can still be done with your words
        return entries.last { if case .finished = $0.what { return true }; return false }
    }
    mutating func putOff() { if let f = focus ?? only?.id { later.insert(f) }; focus = nil }
    mutating func again() { if let id = focus ?? entries.last(where: { $0.card != nil && $0.read && $0.over.isEmpty })?.id, let i = entries.firstIndex(where: { $0.id == id }) { entries[i].read = false } }

    // MARK: what is said

    /// A message, as it's read aloud: what it says, not which chat says it (that's on the screen). A command is never read.
    static func aloud(_ e: Entry?) -> String {
        func end(_ t: String) -> String { let s = t.trimmingCharacters(in: .whitespacesAndNewlines); return s.isEmpty || ".?!".contains(s.last!) ? s : s + "." }
        func plain(_ t: String) -> String { String(DeskText.marks(t).characters) }
        guard let c = e?.card else { return "Nothing needs you." }
        guard c.kind == "approval" else {
            let t = [c.say, c.yes.isEmpty ? c.ask : c.yes].filter { !$0.isEmpty }.map { end(plain($0)) }.joined(separator: " ")
            return t.isEmpty ? "A chat finished." : t
        }
        guard let r = c.request, r.whole else { return "A permission is needed that I can't show in full. Open the chat to answer it." }
        if r.choices.isEmpty { return "A permission is needed. It's on the screen. Say approve, or no." }
        return end(plain(r.text)) + " " + end(r.choices.map(\.label).joined(separator: ", "))
    }
    enum Own { case later, gotIt, again }
    /// What you say to the Desk itself, not to a chat.
    static func own(_ t: String, _ e: Entry?) -> Own? {
        guard let e else { return nil }
        let p = plain(t)
        if ["later", "not now", "skip", "skip it", "skip this", "next", "next one", "maybe later", "do it later"].contains(p) { return .later }
        if ["say it again", "say that again", "repeat", "repeat that", "read it again", "what was that"].contains(p) { return .again }
        if case .finished = e.what, ["got it", "okay", "ok", "thanks", "thank you", "okay thanks", "ok thanks", "great", "good", "fine", "okay got it"].contains(p) { return .gotIt }
        return nil
    }

    // MARK: what you type

    static func plain(_ t: String) -> String {
        t.lowercased().replacingOccurrences(of: "’", with: "'").components(separatedBy: CharacterSet.alphanumerics.union(.init(charactersIn: "'")).inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
    /// A clear yes or no and nothing else; anything more isn't one.
    static func yesNo(_ t: String) -> Bool? {
        guard !t.contains("?") else { return nil }
        let words = plain(t).split(separator: " ").filter { !["please", "pls", "thanks"].contains($0) }.joined(separator: " ")
        if ["yes", "y", "yep", "yeah", "ok", "okay", "sure", "approve", "approved", "allow", "allow it", "approve it", "go ahead", "do it", "yes go ahead", "yes do it", "ok go ahead"].contains(words) { return true }
        if ["no", "n", "nope", "deny", "deny it", "don't", "refuse", "reject", "no don't"].contains(words) { return false }
        return nil
    }
    /// The choice you named, by its number or its name.
    static func choice(_ t: String, in all: [DeskChoice]) -> Int? {
        let p = plain(t)
        if let n = Int(p), all.indices.contains(n - 1) { return n - 1 }
        let same = all.indices.filter { plain(all[$0].label) == p }
        if same.count == 1 { return same[0] }
        let starts = p.count < 3 ? [] : all.indices.filter { plain(all[$0].label).hasPrefix(p + " ") }
        return same.isEmpty && starts.count == 1 ? starts[0] : nil
    }
    /// A plain answer: a clear yes or no, or one of its choices. It goes there at once; for anything else Hailback works out where.
    static func answers(_ t: String, _ e: Entry?) -> Bool {
        guard let e, e.waiting, let c = e.card else { return false }
        if let all = c.request?.choices, !all.isEmpty { return choice(t, in: all) != nil }
        return yesNo(t) != nil
    }
    /// What to do with what Hailback made of your words. It asks only in real doubt, which the server says with `confirm`.
    enum Next: Equatable { case ask(String), now, soon(Double), refuse(String) }
    func next(confirm: String, trust: Bool, wait: Double?, say: String, text: String, path: String, sid: String?, print: String = "") -> Next {
        let presses = Self.presses.contains(path)
        if presses, !shows(sid, print) {
            return .refuse("That permission isn't on the Desk, so nothing was done. Open the chat to answer it.")  // you can't see what it would run
        }
        if !confirm.isEmpty { return .ask(confirm) }
        guard trust else { return .ask((text.isEmpty ? "" : "“\(text)”: ") + say.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) + ". Go ahead?") }
        guard let wait, wait > 0 else { return .now }
        return .soon(presses ? max(3, wait) : min(5, max(3, wait)))  // a permission keeps all the time the server gives you to stop it
    }
    static let presses: Set<String> = ["api/voice/answer", "api/key", "api/screen-choose"]  // these answer a permission or a choice
    /// Is exactly this request in view, all of it? The same chat may be asking something else by now.
    func shows(_ sid: String?, _ print: String) -> Bool {
        !print.isEmpty && waiting.contains { $0.card?.sid == sid && $0.card?.print == print && $0.card?.request?.whole == true }
    }
    enum Route: Equatable { case confirm(Bool), entry(Entry), free, refuse(String) }
    /// What typed words answer. Never a guess: a yes counts only for something that was there when you began to type (`meant`),
    /// and after Reply only for the very message you pressed it on (`replied`).
    func route(_ t: String, to sid: String?, meant: Set<Int>, replied: Int?, asking: Int?) -> Route {
        func check(_ e: Entry) -> Route {
            if let replied, replied != e.id { return .refuse("That chat has moved on since you pressed Reply. Nothing was sent.") }
            return meant.contains(e.id) ? .entry(e) : .refuse("This came in while you were typing, so nothing was sent. Answer again if you mean it.")
        }
        if let sid {
            if let e = waiting.last(where: { $0.card?.sid == sid }) { return check(e) }
            if let r = entry(replied), case .waits = r.what { return .refuse("That chat has moved on since you pressed Reply. Nothing was sent.") }
            return .free
        }
        if let yes = Self.yesNo(t) {
            if let asking {
                guard meant.contains(asking) else { return .refuse("I asked you something while you were typing, so nothing was done. Answer again if you mean it.") }
                return waiting.isEmpty ? .confirm(yes) : .refuse("I asked you something, and a chat is waiting too. Use the buttons, so it's clear which one you mean.")
            }
            if waiting.count > 1 { return .refuse("More than one chat is waiting. Use the buttons, or press Reply under the one you mean.") }
        }
        if asking == nil, let e = only, Self.answers(t, e) { return check(e) }
        return .free
    }
    /// "docs: fix the header" is for the docs chat: its name, or whole words of it that no other chat has.
    static func addressed(_ t: String, _ chats: [DeskChat]) -> (sid: String, text: String)? {
        guard let colon = t.firstIndex(of: ":") else { return nil }
        let name = plain(String(t[..<colon])), text = t[t.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count > 2, !text.isEmpty else { return nil }
        let exact = chats.filter { plain($0.title) == name }
        let part = chats.filter { " \(plain($0.title)) ".contains(" \(name) ") }
        let hit = exact.isEmpty ? part : exact
        return hit.count == 1 ? (hit[0].sid, text) : nil
    }
}

/// How big the Desk's card is. 0 means automatic: 480 wide, and as high as what's on it.
struct DeskSize: Equatable {
    static let usual = CGSize(width: 480, height: 640), least = CGSize(width: 380, height: 300)
    var width = 0.0, height = 0.0

    /// Its window: what you chose, never past the room beside the avatar or the screen's height.
    func window(room: Double, tallest: Double) -> CGSize {
        CGSize(width: max(Self.least.width, min(width > 0 ? width : Self.usual.width, room)),
               height: max(Self.least.height, min(height > 0 ? height : Self.usual.height, tallest)))
    }
    /// Dragged by an edge or a corner: only what that edge moves becomes your choice.
    static func dragged(_ was: DeskSize, from: CGSize, by d: CGSize, room: Double, tallest: Double) -> DeskSize {
        var n = was
        if d.width != 0 { n.width = max(least.width, min(from.width + d.width, max(least.width, room))) }
        if d.height != 0 { n.height = max(least.height, min(from.height + d.height, max(least.height, tallest))) }
        return n
    }
}

/// Where you left the card: one corner of it, the one nearest a corner of the screen, so it grows towards the middle.
struct DeskSpot: Equatable {
    var at: CGPoint, right: Bool, top: Bool

    /// Kept whole on the screen.
    init(_ card: CGRect, in f: CGRect) {
        let x = max(f.minX + 8, min(card.minX, f.maxX - 8 - card.width)), y = max(f.minY + 8, min(card.minY, f.maxY - 8 - card.height))
        right = x + card.width / 2 > f.midX; top = y + card.height / 2 > f.midY
        at = CGPoint(x: right ? x + card.width : x, y: top ? y + card.height : y)
    }
    init?(saved: [Double]) { guard saved.count == 4 else { return nil }; at = CGPoint(x: saved[0], y: saved[1]); right = saved[2] == 1; top = saved[3] == 1 }
    var saved: [Double] { [at.x, at.y, right ? 1 : 0, top ? 1 : 0] }
    var corner: Alignment { top ? (right ? .topTrailing : .topLeading) : (right ? .bottomTrailing : .bottomLeading) }
    /// How big its window can be, 8 points around the card included.
    func room(in f: CGRect) -> CGSize { CGSize(width: (right ? at.x - f.minX : f.maxX - at.x) + 8, height: (top ? at.y - f.minY : f.maxY - at.y) + 8) }
    func origin(_ window: CGSize) -> CGPoint { CGPoint(x: right ? at.x + 8 - window.width : at.x - 8, y: top ? at.y + 8 - window.height : at.y - 8) }
}
