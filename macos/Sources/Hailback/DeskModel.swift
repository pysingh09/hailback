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
    var reply: String? = nil   // which answer it's about
    var silent: Bool? = nil    // it stopped without an answer
    /// A summary's points, one a line; a chat's own words stay in one piece.
    /// Its question can only be answered with yes or no: one question, no choice in it, and nothing to fill in.
    var plain: Bool {
        // what you read must be exactly what is sent: nothing invisible, and no marks that show differently
        guard String(DeskText.marks(ask).characters) == ask, !ask.unicodeScalars.contains(where: { [.control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned].contains($0.properties.generalCategory) || $0.properties.isDefaultIgnorableCodePoint || $0.properties.isVariationSelector || $0.value == 0x2800 }) else { return false }
        guard yes.isEmpty, kind == "question", summary == "ready", ask.hasSuffix("?"), ask.filter({ $0 == "?" }).count == 1 else { return false }
        let w = Set(DeskThread.plain(ask).split(separator: " ").map(String.init))
        return w.isDisjoint(with: ["or", "either", "what", "what's", "which", "who", "who's", "whom", "whose", "when", "where", "where's", "why", "how"])
    }
    /// What Yes and No send. After a summary the question goes along: the chat then knows exactly what you agreed to.
    func reply(_ y: Bool) -> String {
        let t = y ? "Yes, go ahead." : "No, don't do that."
        return plain ? "\(t) (My answer to: “\(ask)”)" : t
    }
    var points: [String] { summary == "ready" ? say.split(separator: "\n").map(String.init) : [say] }
}
struct DeskChat: Decodable, Equatable { let sid: String, title: String, view: String; var main: Bool? = nil, busy: Bool? = nil, doing: String? = nil, since: Double? = nil }  // doing: the step it's on, while it works
struct DeskNews: Decodable, Equatable { var cards: [DeskCard] = [], finished: [DeskCard] = [], working: [DeskChat] = [], chats: [DeskChat] = []; var queued: [String: Int]? = nil }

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
    /// Words that hold something back: losing one turns a sentence around.
    private static let holds: Set<String> = ["no", "not", "never", "nope", "nah", "none", "nothing", "stop", "cancel", "wait", "hold", "deny", "reject", "refuse", "decline", "skip", "block", "undo", "later",
        "but", "if", "except", "only", "without", "unless", "until", "till", "before", "after", "forget", "leave", "drop", "abort", "scratch", "ignore", "quit", "instead", "keep"]
    private static let allows: Set<String> = ["yes", "yeah", "yep", "ok", "okay", "sure", "approve", "approved", "allow", "allowed", "accept", "confirm", "ahead"]
    private static func count(_ t: String, _ set: Set<String>) -> [String: Int] {
        var p = " " + words(t).joined(separator: " ") + " "
        for (a, b) in [("won't", "will not"), ("cannot", "can not"), ("can't", "can not"), ("n't ", " not ")] { p = p.replacingOccurrences(of: a, with: b) }
        for w in ["do", "does", "did", "wo", "ca", "is", "are", "was", "should", "would", "could"] { p = p.replacingOccurrences(of: " \(w)nt ", with: " \(w) not ") }
        return Dictionary(p.split(separator: " ").map(String.init).filter(set.contains).map { ($0, 1) }, uniquingKeysWith: +)
    }
    /// One or two words ("yes", "stop") are taken as they were: that's quick, and Whisper makes things up from very short sound.
    static func worthIt(_ live: String) -> Bool { words(live).count > 2 }
    /// Whisper's, unless it's clearly something else, lost a word that holds back (no, except, until), or has a yes nobody heard.
    static func better(live: String, whole: String?) -> String {
        guard let w = whole?.trimmingCharacters(in: .whitespacesAndNewlines), worthIt(live) else { return live }
        let a = words(live), b = words(w)
        guard b.count * 2 > a.count, b.count <= a.count * 2 + 2 else { return live }
        let held = count(w, holds), yes = count(live, allows)
        guard count(live, holds).allSatisfy({ held[$0.key, default: 0] >= $0.value }), count(w, allows).allSatisfy({ yes[$0.key, default: 0] >= $0.value }) else { return live }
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
        enum Sent: Equatable { case going, gone, failed(String), unsure(String, again: Bool) }  // unsure: no answer came; again: it can be tried again without doing it twice
        let id: Int, at: Double
        var what: What
        var over = ""                     // why there is nothing to answer any more
        var sent = Sent.gone
        var route = ""                    // where your words went and what was done with them, or is being done
        var read = false                  // read aloud
        var root: Int?                    // the task it belongs to: it's in that thread, not in the list
        var words = false                 // a message its chat got, or will get from the queue; a click on Yes isn't one
        var talk: String?                 // the chat these words went to, when they aren't a task
        var job: Job?                     // these words gave a chat something to do: a task, with a thread
        var card: DeskCard? { switch what { case .waits(let c), .finished(let c): return c; default: return nil } }
        var waiting: Bool { if case .waits = what { return over.isEmpty }; return false }
        var chat: String? { job.map(\.sid) ?? talk ?? card?.sid }  // whose thread it starts
    }
    struct Job: Codable, Equatable {
        var title: String, sid: String?, tty: String?  // tty: a chat that only just started has no id yet
        var asked: Double                              // when you gave it, or took it up again after it was done
        var touched = 0.0                              // when you last did something about it
        var open = true, marked = false                // marked: you said it's done
        var ended: End? = nil                          // how it stopped being open
        /// Is this the chat that was started for it? Another one may use the same terminal later: it must have begun just after you asked.
        func isIt(tty t: String?, started: Double?, now: Double) -> Bool { open && sid == nil && tty != nil && t == tty && now - asked < 180 && (started ?? 0) >= asked - 5 && (started ?? 0) < asked + 60 }
    }
    /// answered: its chat gave an answer, which nobody checked. stopped: it stopped without one. gone: the chat was closed.
    enum End: String, Codable { case answered, stopped, gone }
    /// The last four are over. None of them means that somebody checked the work: Hailback has no way to know that, so it never says so.
    enum Status: CaseIterable {
        case needs, stuck, working, queued, answered, stopped, gone, marked
        var over: Bool { [.answered, .stopped, .gone, .marked].contains(self) }
        var name: String { switch self { case .needs: "Needs you"; case .stuck: "May be stuck"; case .working: "In progress"; case .queued: "Queued"; case .answered: "Answered"; case .stopped: "Stopped"; case .gone: "Chat ended"; case .marked: "Marked done" } }
        var means: String { switch self {
            case .needs: "This chat waits for your answer"
            case .stuck: "Nothing has happened in this chat for a while"
            case .working: "This chat is working on it"
            case .queued: "This chat gets it when it's done with what it's doing"
            case .answered: "The chat gave its answer. Nobody has checked the result"
            case .stopped: "The chat stopped without an answer"
            case .gone: "The chat was closed before it answered here"
            case .marked: "You marked it done"
        } }
        /// After a number, above the list.
        func counted(_ n: Int) -> String { switch self { case .needs: n == 1 ? "needs you" : "need you"; case .stuck: "stuck?"; case .gone: "ended"; case .marked: "marked done"; default: name.lowercased() } }
    }
    static let settle = 0.6  // seconds after something comes in before buttons work: the click was meant for what was there before
    static let most = 200
    private(set) var news = DeskNews(), entries: [Entry] = []
    private(set) var focus: Int?          // the one being talked about aloud
    private var last = 0, moved = 0.0, past: Set<String> = [], later: Set<Int> = [], answered: [String: String] = [:]

    static func stamp(_ c: DeskCard) -> String { c.sid + c.view + c.print }
    func ready(_ now: Double) -> Bool { now - moved >= Self.settle }
    func entry(_ id: Int?) -> Entry? { entries.first { $0.id == id } }
    var waiting: [Entry] { entries.filter(\.waiting) }
    /// The one a plain "yes" can only mean. With two waiting there is none: you say which.
    /// One at a time: that one is the card on the screen, unless something else is in front of it.
    var only: Entry? {
        if listing { return nil }
        if focused { return cover == nil && entry(front)?.card?.kind != "stuck" ? entry(front) : nil }
        let w = waiting.filter { $0.card?.kind != "stuck" }; return w.count == 1 ? w[0] : nil
    }

    // MARK: what came of your answers

    /// Something you sent to a chat from here, until you've seen what came of it. One for each chat: the last.
    struct Follow: Codable, Equatable, Identifiable {
        var sid: String?, tty: String?     // tty: a chat that was only just started
        var title: String
        let words: String, at: Double
        var said: [String] = [], ended: End? = nil
        var id: String { sid ?? tty ?? title }
    }
    /// Never more than is known: `quiet` is a chat that isn't working and brought no answer here.
    enum Step: Equatable { case sent, queued, working(String, Double?), asks(Int), stuck(Int), ended(End), quiet }
    private(set) var follows: [Follow] = []
    private(set) var open: Int?           // the outcome you clicked on
    private(set) var closed: Set<Int> = []  // outcomes you've seen: not listed as finished any more
    static let slow = 20.0                // seconds a chat may take to begin

    mutating func track(sid: String?, tty: String?, title: String, words: String, at: Double) {
        guard sid != nil || tty != nil else { return }
        follows.removeAll { (sid != nil && $0.sid == sid) || (tty != nil && $0.tty == tty) }
        follows.append(Follow(sid: sid, tty: tty, title: title, words: words, at: at))
    }
    mutating func recall(_ f: [Follow], now: Double) { follows = f.filter { now - $0.at < 86400 } }
    mutating func began(_ id: String, sid: String, title: String) {
        guard let i = follows.firstIndex(where: { $0.id == id }) else { return }
        if follows.contains(where: { $0.sid == sid }) { follows.remove(at: i) } else { follows[i].sid = sid; follows[i].title = title }
    }
    mutating func drop(_ id: String, now: Double) {
        let was = cover?.id, showed = reading?.id
        if let f = follows.first(where: { $0.id == id }), let e = outcome(f) { closed.insert(e.id) }
        follows.removeAll { $0.id == id }; open = nil
        uncover(was, now); if showed != reading?.id { moved = now }
    }
    mutating func read(_ id: Int?, now: Double) { if id != nil, Self.pending(cover) { return }; let was = cover?.id; open = id; uncover(was, now) }
    /// The answer that came after your words.
    func outcome(_ f: Follow) -> Entry? {
        entries.last { e in if case .finished(let c) = e.what { return f.sid != nil && c.sid == f.sid && c.since >= f.at - 1 }; return false }
    }
    func follow(of e: Entry) -> Follow? { follows.first { outcome($0)?.id == e.id } }
    func step(_ f: Follow, now: Double) -> Step {
        guard let sid = f.sid else { return now - f.at < 180 ? .sent : .quiet }
        if let e = waiting.last(where: { $0.card?.sid == sid }) { return e.card?.kind == "stuck" ? .stuck(e.id) : .asks(e.id) }
        if news.queued?[sid] != nil { return .queued }
        if let w = news.working.first(where: { $0.sid == sid }) { return .working(w.doing ?? "", w.since) }
        if let how = f.ended { return .ended(how) }
        if now - f.at < Self.slow { return .sent }
        return news.chats.contains { $0.sid == sid } ? .quiet : .ended(.gone)
    }
    /// The outcome on the screen: the one you clicked, or, when nothing waits for you, the first there is.
    var reading: Entry? {
        guard focused else { return nil }
        if let c = cover { if case .finished = c.what { return c }; return nil }
        return front == nil ? follows.lazy.compactMap { outcome($0) }.first : nil
    }
    /// What your words are about when you begin to type.
    var facing: Int? { listing ? nil : reading?.id ?? front }
    private mutating func latch() {
        for i in follows.indices {
            guard let c = outcome(follows[i])?.card else { continue }
            follows[i].ended = c.silent == true ? .stopped : .answered
            if c.summary != "making" { follows[i].said = c.points }
        }
    }

    // MARK: all your chats, in a list

    enum Place: String, CaseIterable { case needs, later, working, finished, idle
        var name: String { switch self { case .needs: "Needs you"; case .later: "Later"; case .working: "Working"; case .finished: "Finished"; case .idle: "Idle" } }
    }
    enum Order: String, CaseIterable { case urgent, longest, latest, name
        var name: String { switch self { case .urgent: "Needs you first"; case .longest: "Waiting longest"; case .latest: "Latest change"; case .name: "Name" } }
    }
    struct Row: Equatable, Identifiable { let sid: String, title: String, place: Place, detail: String, since: Double; var entry: Int? = nil, rank = 0; var id: String { sid } }
    /// In front of the card. A row isn't the whole request, so a "yes" said here is for none of them.
    private(set) var listing = false
    mutating func list(_ on: Bool, now: Double) { guard on != listing, !(on && Self.pending(cover)) else { return }; listing = on; moved = now }
    /// Each chat once, where it stands now.
    var rows: [Row] {
        var out: [Row] = [], had = Set<String>()
        func put(_ r: Row) { if had.insert(r.sid).inserted { out.append(r) } }
        for e in waiting.reversed() { if let c = e.card { put(Row(sid: c.sid, title: c.title, place: later.contains(e.id) ? .later : .needs, detail: c.kind == "approval" ? "Asks your permission" : c.kind == "stuck" ? c.say : c.ask.isEmpty ? c.points.first ?? "" : c.ask, since: c.since, entry: e.id, rank: Self.rank(e))) } }
        for w in news.working { put(Row(sid: w.sid, title: w.title, place: .working, detail: w.doing ?? "", since: w.since ?? 0)) }
        for c in news.finished {
            let e = entries.last { if case .finished(let o) = $0.what { return Self.stamp(o) == Self.stamp(c) }; return false }
            if let e, closed.contains(e.id) { continue }
            put(Row(sid: c.sid, title: c.title, place: .finished, detail: c.summary == "making" ? "" : c.points.first ?? "", since: c.since, entry: e?.id))
        }
        for c in news.chats { put(Row(sid: c.sid, title: c.title, place: c.busy == true ? .working : .idle, detail: "", since: c.since ?? 0)) }
        return out
    }
    static func sorted(_ r: [Row], by o: Order) -> [Row] {
        func at(_ p: Place) -> Int { Place.allCases.firstIndex(of: p)! }
        return r.sorted { a, b in
            let same = a.title.localizedStandardCompare(b.title)
            let tie = same == .orderedSame ? a.sid < b.sid : same == .orderedAscending
            switch o {
            case .name: return tie
            case .latest: return a.since == b.since ? tie : a.since > b.since
            case .longest:  // those that wait for you, then the rest
                let x = a.entry != nil && a.place != .finished, y = b.entry != nil && b.place != .finished
                return x != y ? x : a.since == b.since ? tie : a.since < b.since
            case .urgent:
                if a.place != b.place { return at(a.place) < at(b.place) }
                if a.rank != b.rank { return a.rank < b.rank }
                return a.since == b.since ? tie : a.place == .needs || a.place == .later ? a.since < b.since : a.since > b.since
            }
        }
    }

    // MARK: one at a time

    var focused = false                   // only `front` is on the screen, not the whole conversation
    private(set) var front: Int?          // the card you're looking at: it stays until it's answered or put off, also when a more urgent one comes in
    private(set) var said: Int?           // Hailback's answer to you, until you've read it
    private static func rank(_ e: Entry) -> Int { switch e.card?.kind { case "approval": 0; case "stuck": 2; default: 1 } }
    /// What waits for you and isn't put off: permissions first, then the one that waits longest.
    var queue: [Entry] { waiting.filter { !later.contains($0.id) }.sorted { (Self.rank($0), $0.card?.since ?? 0, $0.id) < (Self.rank($1), $1.card?.since ?? 0, $1.id) } }
    var aside: Int { waiting.filter { later.contains($0.id) }.count }
    /// Something about your own words comes first: a question back, what's about to happen, words nobody knows the fate of, an answer.
    var cover: Entry? {
        let c = entries.last { e in
            switch e.what {
            case .confirm, .doing: return e.over.isEmpty
            case .me: if case .unsure = e.sent { return true }; return false
            case .hailback: return e.id == said
            default: return false
            }
        }
        // an outcome you opened never hides what your next "yes" would be for
        return Self.pending(c) ? c : entry(open) ?? c
    }
    private static func pending(_ e: Entry?) -> Bool { switch e?.what { case .confirm?, .doing?: true; default: false } }
    /// You can see it now. A question back, or what's about to be done, stands above the card; anything else takes its place.
    func onScreen(_ e: Entry) -> Bool {
        guard focused else { return true }
        if listing { return false }
        if e.id == open { return cover?.id == open }
        switch cover?.what { case nil, .confirm?, .doing?: return e.id == front; default: return false }
    }
    /// The next card, when the one in front was answered or put off. Its buttons wait a moment: your click was for the one before.
    mutating func refront(_ now: Double) {
        let q = queue
        if let f = front, q.contains(where: { $0.id == f }) { return }
        front = q.first?.id; if front != nil { moved = now }
    }
    mutating func look(_ id: Int, now: Double) { later.remove(id); if front != id { front = id; focus = nil; moved = now }; refront(now) }
    mutating func step(_ by: Int, now: Double) {
        let q = queue
        guard q.count > 1, let i = q.firstIndex(where: { $0.id == front }) else { return }
        look(q[(i + by + q.count) % q.count].id, now: now)
    }
    mutating func bringBack(now: Double) { later = []; refront(now) }
    mutating func say(_ id: Int?, now: Double = Date().timeIntervalSince1970) { let was = cover?.id; said = id; uncover(was, now) }
    /// The card behind it can be seen again: its buttons wait a moment, your click was for what was there before.
    private mutating func uncover(_ was: Int?, _ now: Double) { if cover?.id != was { moved = now } }
    /// Read out before, in another opening or by something else.
    mutating func knew(after id: Int, _ heard: (DeskCard) -> Bool) { for i in entries.indices where entries[i].id > id { if let c = entries[i].card, heard(c) { entries[i].read = true } } }

    /// Opened: an empty page, but for the tasks that aren't done yet (`from`). What had finished before that is the past; what
    /// still waits for you isn't, nor is what came of those tasks.
    init(finished: [DeskCard] = [], opened: Double = 0, from old: DeskThread? = nil) {
        if let old {
            let keep = Set(old.entries.filter { $0.job != nil && old.status($0.id)?.over == false }.map(\.id))
            entries = old.entries.filter { e in  // words nobody knows the fate of stay too
                if case .unsure = e.sent { return true }
                return keep.contains(e.id) || e.root.map(keep.contains) == true || e.sent == .going
            }
            for i in entries.indices { if let r = entries[i].root, !keep.contains(r) { entries[i].root = nil } }
            last = old.last; answered = old.answered; focused = old.focused; follows = old.follows
        }
        past = Set(finished.filter { c in c.since < opened && !follows.contains { $0.sid == c.sid && c.since >= $0.at - 1 } && !entries.contains { $0.job?.sid == c.sid && c.since >= $0.job!.asked - 1 } }.map(Self.stamp))
    }

    // MARK: tasks

    /// What the list shows: everything that isn't in a thread, a task where its last news is.
    var timeline: [Entry] {
        var at: [Int: Int] = [:]
        for (i, e) in entries.enumerated() { at[e.root ?? e.id] = i }
        return entries.filter { $0.root == nil }.sorted { at[$0.id]! < at[$1.id]! }
    }
    func thread(_ id: Int) -> [Entry] { entries.filter { $0.root == id } }
    private func whole(_ id: Int) -> [Entry] { entries.filter { $0.id == id || $0.root == id } }
    /// A chat you gave no task has one place too: its first message here, and what comes after goes into that one's thread.
    private func row(_ sid: String?) -> Int? { entries.last { sid != nil && $0.root == nil && $0.job == nil && $0.chat == sid }?.id }
    /// The newest message of that chat in there: what the list shows of a thread that isn't a task.
    func newest(_ id: Int) -> Entry? { let all = whole(id); return all.last(where: \.waiting) ?? all.last { $0.card != nil } }
    private func open(_ sid: String) -> [Entry] { entries.filter { $0.job?.sid == sid && $0.job?.open == true && $0.job?.marked == false }.sorted { $0.job!.asked < $1.job!.asked } }
    /// Those that chat has been given; the last `queued` messages are still waiting for it.
    private func waitingFor(_ sid: String) -> Set<Int> {
        let ids = Set(entries.filter { $0.root == nil && $0.chat == sid }.map(\.id))
        return Set(entries.filter { $0.words && ids.contains($0.root ?? $0.id) }.map(\.id).suffix(news.queued?[sid] ?? 0))
    }
    /// When it got the last message of this task that it did get; nil: none since you asked.
    private func got(_ e: Entry, but queued: Set<Int>) -> Int? { entries.last { ($0.id == e.id || $0.root == e.id) && $0.words && $0.at >= e.job!.asked && !queued.contains($0.id) }?.id }
    private func given(_ sid: String) -> [Entry] {
        let q = waitingFor(sid)
        return open(sid).compactMap { e in got(e, but: q).map { (e, $0) } }.sorted { $0.1 < $1.1 }.map(\.0)
    }
    func status(_ id: Int) -> Status? {
        guard let j = entry(id)?.job else { return nil }
        if j.marked { return .marked }
        let w = whole(id).filter(\.waiting)
        if w.contains(where: { $0.card?.kind != "stuck" }) { return .needs }
        if !w.isEmpty { return .stuck }
        if !j.open { return j.ended == .stopped ? .stopped : j.ended == .gone ? .gone : .answered }
        if let sid = j.sid, news.queued?[sid] != nil, !given(sid).contains(where: { $0.id == id }) { return .queued }
        return .working
    }
    var counts: [Status: Int] { Dictionary(entries.filter { $0.job != nil }.compactMap { status($0.id) }.map { ($0, 1) }, uniquingKeysWith: +) }
    /// Where news from this chat belongs: the task it's about, or else the thread that chat has here.
    private func place(_ c: DeskCard) -> Int? {
        let mine = entries.filter { $0.job?.sid == c.sid && (c.kind == "stuck" || c.since >= $0.job!.asked - 1) }
        let now = given(c.sid).filter { g in mine.contains { $0.id == g.id } }
        return (now.last ?? mine.filter { $0.job?.open == false || $0.job?.marked == true }.max { $0.job!.asked < $1.job!.asked })?.id ?? row(c.sid)
    }
    /// The latest task of this chat, or its thread: what you add to it goes there.
    func home(_ sid: String?) -> Int? { entries.filter { sid != nil && $0.job?.sid == sid && $0.job?.marked == false }.max { $0.job!.asked < $1.job!.asked }?.id ?? row(sid) }
    /// It needs you after all, also when you had said it's done.
    private mutating func reopen(_ id: Int?, _ c: DeskCard) { if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].job?.open = true; if c.kind != "stuck" { entries[i].job?.marked = false } } }
    /// That chat is done: so are the other tasks it had been given by then.
    private mutating func settle(_ id: Int, _ sid: String, _ how: End, _ now: Double) {
        let title = entry(id)?.job?.title ?? ""
        let later = waitingFor(sid)
        for g in given(sid) where g.id != id {
            finish(g.id, later, how); add(.note(how == .stopped ? "That chat stopped before it answered this." : "That chat answered this together with “\(title)”. Its answer is there."), root: g.id, now: now)
        }
        finish(id, later, how)
    }
    /// Done, unless you've said more that the chat still has to get.
    private mutating func finish(_ id: Int, _ later: Set<Int>, _ how: End) {
        if let next = entries.first(where: { ($0.id == id || $0.root == id) && later.contains($0.id) }), let i = entries.firstIndex(where: { $0.id == id }) { entries[i].job?.asked = next.at } else { close(id, how) }
    }
    private mutating func close(_ id: Int, _ how: End) { if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].job?.open = false; entries[i].job?.ended = how } }
    /// Your words became a task. `parts`: what was said around them (a question first, your yes) goes into its thread.
    mutating func begin(_ id: Int, _ title: String, sid: String?, tty: String? = nil, parts: [Int] = [], now: Double) {
        guard let i = entries.firstIndex(where: { $0.id == id }), sid != nil || tty != nil else { return }
        entries[i].root = nil; entries[i].words = true; entries[i].job = Job(title: title, sid: sid, tty: tty, asked: entries[i].at, touched: now)
        for p in parts { if let k = entries.firstIndex(where: { $0.id == p }) { entries[k].root = id } }
    }
    /// They belong to a task there is already: it goes on.
    /// The first of `ids` is the message; the others were said around it.
    mutating func follow(_ ids: [Int], _ root: Int, now: Double) {
        if let f = ids.first, let i = entries.firstIndex(where: { $0.id == f }) { entries[i].words = true }
        for id in ids where id != root { if let i = entries.firstIndex(where: { $0.id == id }), entries[i].job == nil { entries[i].root = root } }
        if let i = entries.firstIndex(where: { $0.id == root }) {
            let again = entry(ids.first)?.at ?? now
            if status(root)?.over == true { entries[i].job?.asked = again }
            entries[i].job?.touched = now; entries[i].job?.open = true; entries[i].job?.marked = false
        }
    }
    /// What you answered in a chat's thread is work: that thread is a task from now on.
    mutating func promote(_ root: Int, _ title: String, by id: Int, sid: String, now: Double) {
        guard let i = entries.firstIndex(where: { $0.id == root }), entries[i].job == nil, let asked = entry(id)?.at else { return }
        entries[i].job = Job(title: title, sid: sid, tty: nil, asked: asked, touched: now)
    }
    /// Words for a chat that has nothing here yet, and no task either: what it says to them comes under them.
    mutating func talk(_ id: Int, _ sid: String, parts: [Int] = []) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].talk = sid; entries[i].words = true
        for p in parts { if let k = entries.firstIndex(where: { $0.id == p }) { entries[k].root = id } }
    }
    /// The other threads of the same chat: what one can be merged with. Two chats can't be: each has its own memory and folder.
    func alike(_ id: Int) -> [Entry] { let c = entry(id)?.chat; return c == nil ? [] : timeline.filter { $0.id != id && $0.chat == c } }
    /// What a thread is called.
    func name(_ e: Entry) -> String {
        func short(_ t: String) -> String { let w = t.split(whereSeparator: \.isWhitespace); return w.prefix(8).joined(separator: " ") + (w.count > 8 ? "…" : "") }
        if let j = e.job { return j.title }
        if case .me(let t, _) = e.what { return short(t) }
        return newest(e.id)?.card.map { short($0.say.isEmpty ? $0.title : $0.say) } ?? "Messages"
    }
    /// For Hailback, to see which one your next words go on with; the newest last.
    var brief: [[String: Any]] {
        timeline.suffix(15).compactMap { e in
            guard let sid = e.chat else { return nil }
            var said = ""
            if case .me(let t, _)? = whole(e.id).last(where: \.words)?.what { said = t }
            let c = newest(e.id)?.card
            return ["id": e.id, "sid": sid, "title": name(e), "words": said, "latest": c.map { [$0.say, $0.ask].joined(separator: " ") } ?? "", "state": status(e.id).map { $0.over ? "done" : "\($0)" } ?? ""]
        }
    }
    /// Two threads of one chat become one, called as `into` is; the older one's first message leads. Returns its id.
    @discardableResult mutating func merge(_ from: Int, into: Int, now: Double) -> Int? {
        guard from != into, let a = entry(from), let b = entry(into), a.root == nil, b.root == nil, let c = a.chat, c == b.chat else { return nil }
        let first = min(from, into), other = max(from, into)
        var job = b.job ?? a.job
        if let x = a.job, let y = b.job {
            func live(_ j: Job) -> Bool { j.open && !j.marked }
            // still going on if either is; from the first words that have no answer yet
            job?.asked = live(x) && live(y) ? min(x.asked, y.asked) : live(x) ? x.asked : y.asked
            job?.open = live(x) || live(y) || (x.open && y.open); job?.marked = !live(x) && !live(y) && (x.marked || y.marked)
            job?.touched = max(x.touched, y.touched); job?.ended = b.job?.ended ?? a.job?.ended
        }
        for i in entries.indices {
            if entries[i].root == other || entries[i].id == other { entries[i].root = first }
            if entries[i].id == other { entries[i].job = nil }
            if entries[i].id == first { entries[i].job = job; if job != nil { entries[i].talk = nil } }
        }
        moved = now
        return first
    }
    /// You say how it stands.
    mutating func mark(_ id: Int, done: Bool, now: Double) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].job?.marked = done; if !done { entries[i].job?.open = true; entries[i].job?.touched = now }
    }
    mutating func found(_ id: Int, sid: String) { if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].job?.sid = sid; entries[i].job?.tty = nil } }
    /// Its chat isn't busy any more and brought nothing: you read its answer there, stopped it, or it ended.
    func quiet(_ now: Double) -> [Entry] {
        let busy = Set(news.working.map(\.sid) + news.cards.map(\.sid)).union((news.queued ?? [:]).keys)
        return entries.filter { e in guard let j = e.job, j.open, !j.marked else { return false }; return j.sid.map { !busy.contains($0) && now - j.touched > 20 } ?? (now - j.touched > 180) }
    }
    mutating func over(_ id: Int, _ how: End, _ w: Entry.What, now: Double) { close(id, how); add(w, root: id, now: now) }
    /// A message straight to a chat, nobody to ask what it is: a sentence is work, a word or three is an answer.
    static func work(_ t: String) -> String? {
        let w = t.split(whereSeparator: \.isWhitespace)
        return w.count < 4 ? nil : w.prefix(8).joined(separator: " ") + (w.count > 8 ? "…" : "")
    }
    struct Kept: Codable, Equatable { let text: String, to: String, job: Job }
    /// The tasks that aren't done, for when the app starts again.
    var kept: [Kept] { entries.compactMap { e in guard let j = e.job, j.sid != nil, status(e.id)?.over == false, case .me(let t, let to)? = whole(e.id).first(where: \.words)?.what else { return nil }; return Kept(text: t, to: to, job: j) } }
    init(kept: [Kept]) { for k in kept { add(.me(k.text, to: k.to), now: k.job.asked); entries[entries.count - 1].job = k.job; entries[entries.count - 1].words = true } }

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
                entries[i].what = .waits(c); entries[i].over = ""; entries[i].read = false; moved = now; reopen(entries[i].root ?? entries[i].id, c)  // listed as finished until its summary said it asks something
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
        for w in new.sorted(by: { since($0) < since($1) }) {
            switch w {
            case .waits(let c): let r = place(c); add(w, root: r, now: now); reopen(r, c)
            case .finished(let c): let r = place(c); add(w, root: r, now: now); if let r, entry(r)?.job != nil { settle(r, c.sid, c.silent == true ? .stopped : .answered, now) }
            default: break
            }
        }
        if let f = focus, entry(f)?.waiting != true { focus = nil }
        latch()
        refront(now)
    }
    /// Still waiting for a summary that can't come any more: the server no longer lists that answer (it was opened, answered
    /// or marked as seen meanwhile). They get the chat's own words instead, or they would say "Reading…" for ever.
    var orphans: [Entry] {
        let live = Set((news.cards + news.finished).map(Self.stamp))
        return entries.filter { $0.card?.summary == "making" && !live.contains(Self.stamp($0.card!)) }
    }
    mutating func fill(_ id: Int, _ say: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }), let c = entries[i].card, c.summary == "making" else { return }
        let n = DeskCard(sid: c.sid, title: c.title, view: c.view, print: c.print, kind: c.kind, say: say, ask: c.ask, yes: c.yes, summary: "none", since: c.since, request: c.request, reply: c.reply, silent: c.silent)
        if case .waits = entries[i].what { entries[i].what = .waits(n) } else { entries[i].what = .finished(n); latch() }
    }
    @discardableResult mutating func add(_ w: Entry.What, sent: Entry.Sent = .gone, root: Int? = nil, now: Double) -> Int {
        last += 1; moved = now
        if case .me = w { said = nil; open = nil }
        switch w { case .me, .confirm, .doing, .hailback: listing = false; default: break }  // you see what it's about
        entries.append(Entry(id: last, at: now, what: w, sent: sent, root: root))
        while entries.count > Self.most, let i = entries.firstIndex(where: { e in !e.waiting && e.job == nil && !entries.contains { $0.root == e.id } }) ?? entries.firstIndex(where: { status($0.id)?.over == true }) {
            let gone = entries[i].id; entries.removeAll { $0.id == gone || $0.root == gone }
        }
        return last
    }
    /// Where your words turned out to go.
    mutating func went(_ id: Int, to: String) { if let i = entries.firstIndex(where: { $0.id == id }), case .me(let t, _) = entries[i].what { entries[i].what = .me(t, to: to) } }
    mutating func sent(_ id: Int, _ how: Entry.Sent, route: String? = nil, now: Double = Date().timeIntervalSince1970) { let was = cover?.id; defer { uncover(was, now) }; if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].sent = how; if let route { entries[i].route = route } } }
    /// The line under your words: where they went and what happened to them, never more than the server said.
    static func route(_ path: String, to name: String, queued: Bool = false, started: Bool = false, why: String = "") -> String {
        let because = why.isEmpty ? "" : ": \(why)"
        switch path {
        case "api/voice/send": return queued ? "Queued for \(name): it gets this when it's done with what it's doing" : "Sent to \(name)"
        case "api/voice/main": return (started ? "Started the main chat for this" : queued ? "Queued for the main chat" : "Passed to the main chat") + because
        case "api/new": return "Started a new chat in \(name)"
        case "api/interrupt": return "Told \(name) to stop"
        case "api/key", "api/screen-choose", "api/voice/answer": return "Answered \(name)"
        default: return ""
        }
    }
    /// What Enter would do with what's in the box, said before you press it.
    static func preview(_ r: Route, card: DeskCard?, to name: String?, busy: Bool, main: Bool, thread: Bool = false) -> String {
        switch r {
        case .refuse(let why): return "Enter won't send this. " + why
        case .confirm(let yes): return "Enter answers Hailback's question with \(yes ? "yes" : "no")"
        case .entry(let e):
            guard let c = e.card else { return "" }
            guard c.kind == "approval" else { return "Enter answers \(c.title)" }
            return c.request?.choices.isEmpty == false ? "Enter makes this choice in \(c.title)" : "Enter answers the permission request of \(c.title)"
        case .free:
            if main { return "Enter starts the main chat with this" }
            guard let name else { return "Hailback picks the chat, or starts one, and says which. It asks when it isn't sure" }
            return busy ? "\(name) is working: Enter puts this in its queue" : "Enter sends this to \(name)"
        }
    }

    // MARK: what waits for you

    /// The one to look at first: a permission stops a chat's work, so it goes before a question; then the one that waits longest.
    var urgent: Entry? {
        waiting.min { (Self.rank($0), $0.card?.since ?? 0, $0.id) < (Self.rank($1), $1.card?.since ?? 0, $1.id) }
    }
    /// "1 permission, 2 questions": everything that waits, a task or not.
    var waits: String {
        func n(_ c: Int, _ one: String, _ more: String) -> String? { c == 0 ? nil : "\(c) \(c == 1 ? one : more)" }
        let all = waiting.compactMap(\.card), asks = all.filter { $0.kind == "approval" }, picks = asks.filter { $0.request?.choices.isEmpty == false }.count
        let stuck = all.filter { $0.kind == "stuck" }.count, read = all.filter { $0.kind == "result" }.count
        return [n(asks.count - picks, "permission", "permissions"), n(picks, "choice", "choices"), n(all.count - asks.count - stuck - read, "question", "questions"), n(read, "answer to read", "answers to read"), n(stuck, "chat may be stuck", "chats may be stuck")].compactMap { $0 }.joined(separator: ", ")
    }
    /// What VoiceOver says when it comes in.
    static func announce(_ e: Entry) -> String? {
        guard let c = e.card else { return nil }
        if case .finished = e.what { return c.silent == true ? "\(c.title) stopped without an answer" : "\(c.title) answered" }
        switch c.kind { case "approval": return "\(c.title) needs \(c.request?.choices.isEmpty == false ? "a choice" : "a permission")"; case "stuck": return "\(c.title) may be stuck"; default: return "\(c.title) has a question" }
    }
    /// Answered: closed at once, not only when the server's next list says so. The chat comes back when it asks something new.
    mutating func done(_ id: Int, _ how: String, now: Double = Date().timeIntervalSince1970) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].over.isEmpty else { return }
        let was = cover?.id
        entries[i].over = how; uncover(was, now)
        if case .waits(let c) = entries[i].what { answered[c.sid] = Self.stamp(c) }
        if let r = entries[i].root, let j = entries.firstIndex(where: { $0.id == r }) { entries[j].job?.touched = now }
        if focus == id { focus = nil }
        refront(now)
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
    /// `inside`: only what's in that thread, the rest isn't on the screen.
    func toRead(talking: Bool, inside: Int? = nil) -> Entry? {
        if talking, let f = entry(focus), f.waiting, f.read { return nil }
        if focused {  // the card on the screen; the ones behind it when they come to the front
            if let f = entry(front) {
                if !f.read, cover == nil, f.card?.summary != "making" { return f }
                if talking { return nil }
            }
            return entries.first { e in if case .finished(let c) = e.what { return !e.read && c.summary != "making" }; return false }
        }
        return entries.first { e in (inside == nil || e.root == inside || e.id == inside) && !e.read && e.card != nil && e.over.isEmpty && e.card?.summary != "making" }
    }
    /// You were told in another way.
    mutating func told() { for i in entries.indices where entries[i].card != nil { entries[i].read = true } }
    mutating func wasRead(_ id: Int) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].read = true; focus = entries[i].waiting ? id : nil
    }
    /// What spoken words are about: the one read out, or the only one there is.
    /// In a thread only ever a card that's in it.
    func about(_ now: Double, inside: Int? = nil) -> Entry? {
        if listing { return nil }
        guard ready(now) else { return nil }  // it only just came: your words were for the one before
        if let inside {
            let here = whole(inside)
            if let f = entry(focus), f.waiting, f.root == inside || f.id == inside { return f }
            let w = here.filter(\.waiting)
            return w.isEmpty ? here.last { $0.card != nil } : w.count == 1 && !later.contains(w[0].id) ? w[0] : nil
        }
        if let r = reading { return r }
        if focused, cover != nil { return nil }
        if focused, let f = entry(front) { return f }
        if !focused, let f = entry(focus), f.waiting { return f }
        if !waiting.isEmpty { return only.flatMap { later.contains($0.id) ? nil : $0 } }
        // also when that chat has gone on since: the server is told what you saw, and decides what can still be done with your words
        return entries.last { if case .finished = $0.what { return true }; return false }
    }
    mutating func putOff(_ id: Int? = nil, now: Double = Date().timeIntervalSince1970) { if let f = id ?? (focused ? front : nil) ?? focus ?? only?.id { later.insert(f) }; focus = nil; refront(now) }
    /// A conversation begins: what's on the screen is said in it, also when you heard it before.
    mutating func sayFront() { if focused, let i = entries.firstIndex(where: { $0.id == front }) { entries[i].read = false } }
    mutating func again() { if let id = focus ?? (focused ? front : nil) ?? entries.last(where: { $0.card != nil && $0.read && $0.over.isEmpty })?.id, let i = entries.firstIndex(where: { $0.id == id }) { entries[i].read = false } }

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
    /// Opened, and you've heard the card in front: how many there are. Nil when it's new, so it is read, or when nothing waits.
    var greeting: String? {
        let q = queue
        guard entry(front)?.read == true else { return nil }
        let f = NumberFormatter(); f.numberStyle = .spellOut; f.locale = Locale(identifier: "en")
        return q.count == 1 ? "One chat is waiting for you." : "\((f.string(from: q.count as NSNumber) ?? "\(q.count)").capitalized) chats are waiting for you."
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
    /// One at a time, Hailback may only press for the card you were looking at when you sent your words: not for one you named without
    /// seeing it, nor for one that came in its place. `card`: that one; nil when it was swapped while you typed.
    static func mayPress(_ path: String, _ sid: String?, _ print: String, card: DeskCard?) -> Bool {
        !presses.contains(path) || (card != nil && !print.isEmpty && card?.sid == sid && card?.print == print)
    }
    static let presses: Set<String> = ["api/voice/answer", "api/key", "api/screen-choose"]  // these answer a permission or a choice
    /// Is exactly this request in view, all of it? The same chat may be asking something else by now.
    func shows(_ sid: String?, _ print: String) -> Bool {
        !print.isEmpty && waiting.contains { onScreen($0) && $0.card?.sid == sid && $0.card?.print == print && $0.card?.request?.whole == true }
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
            if focused, let e = waiting.last(where: { $0.card?.sid == sid }), !onScreen(e), e.card?.kind == "approval" { return .refuse("That chat needs a permission first. Look at its card, then answer it.") }  // never one you can't see
            if let e = waiting.last(where: { $0.card?.sid == sid }) { return check(e) }
            if let r = entry(replied), case .waits = r.what { return .refuse("That chat has moved on since you pressed Reply. Nothing was sent.") }
            return .free
        }
        if let yes = Self.yesNo(t) {
            if let asking {
                guard meant.contains(asking) else { return .refuse("I asked you something while you were typing, so nothing was done. Answer again if you mean it.") }
                return waiting.isEmpty || focused ? .confirm(yes) : .refuse("I asked you something, and a chat is waiting too. Use the buttons, so it's clear which one you mean.")
            }
            if waiting.count > 1, only == nil || !focused { return .refuse("More than one chat is waiting. Use the buttons, or press Reply under the one you mean.") }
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
