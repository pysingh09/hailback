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

/// Which card is in front of you. It stays until you're done with it, whatever else comes in. No views here: tools/desk_check tests it.
struct DeskQueue {
    enum Item: Equatable {
        case card(DeskCard), finished([DeskCard])
        var key: String { if case .card(let c) = self { return c.sid }; return "finished" }
        /// Changes when what it shows is no longer true.
        var stamp: String { switch self { case .card(let c): return c.view + c.print; case .finished(let f): return f.map { $0.sid + $0.view }.joined() } }
    }
    static let settle = 0.6  // seconds a new card is there before its buttons work: a click meant for the one before does nothing
    private(set) var news = DeskNews(), items: [Item] = []
    private(set) var key: String?, movedOn = false  // the card changed while it was in front of you
    private var stamp = "", since = 0.0
    private var later: [(key: String, stamp: String)] = [], gone: [String: String] = [:]

    var item: Item? { items.first { $0.key == key } }
    var card: DeskCard? { if case .card(let c)? = item { return c }; return nil }
    var next: Item? { items.first { $0.key != key } }
    func ready(_ now: Double) -> Bool { now - since >= Self.settle }

    mutating func update(_ n: DeskNews, now: Double) { news = n; arrange(now) }

    private mutating func arrange(_ now: Double) {
        let all = news.cards.map(Item.card) + (news.finished.isEmpty ? [] : [.finished(news.finished)])
        let stamps = Dictionary(all.map { ($0.key, $0.stamp) }, uniquingKeysWith: { a, _ in a })
        later.removeAll { stamps[$0.key] != $0.stamp }
        gone = gone.filter { stamps[$0.key] == $0.value }
        let left = all.filter { gone[$0.key] == nil }
        items = left.filter { i in !later.contains { $0.key == i.key } } + later.compactMap { l in left.first { $0.key == l.key } }
        if let i = item {
            // more finished chats join the list, and what you've read of it stays true
            if i.stamp != stamp { if i.key != "finished" { movedOn = true; since = now }; stamp = i.stamp }
        } else { key = items.first?.key; stamp = items.first?.stamp ?? ""; since = now; movedOn = false }
    }
    /// To the back of the queue; it comes forward by itself when that chat changes.
    mutating func putOff(now: Double) {
        guard let i = item else { return }
        later.removeAll { $0.key == i.key }; later.append((i.key, i.stamp)); key = nil; arrange(now)
    }
    /// Answered: gone at once, not only when the server's next list says so. It returns if the chat asks something new.
    mutating func done(_ i: Item, now: Double) {
        gone[i.key] = i.stamp
        if key == i.key { key = nil }
        arrange(now)
    }

    // MARK: what is said

    /// The card, as it's read aloud. A command itself is never read: it's on the card.
    static func aloud(_ i: Item?) -> String {
        func end(_ t: String) -> String { let s = t.trimmingCharacters(in: .whitespacesAndNewlines); return s.isEmpty || ".?!".contains(s.last!) ? s : s + "." }
        func plain(_ t: String) -> String { String(DeskText.marks(t).characters) }
        switch i {
        case nil: return "Nothing needs you."
        case .finished(let f)?:
            return f.count == 1 ? "\(f[0].title) finished. " + end(plain(f[0].say)) : "\(f.count) chats finished: " + f.map(\.title).joined(separator: ", ") + "."
        case .card(let c)?:
            guard c.kind == "approval" else { return "\(c.title): " + [c.say, c.yes.isEmpty ? c.ask : c.yes].filter { !$0.isEmpty }.map { end(plain($0)) }.joined(separator: " ") }
            guard let r = c.request, r.whole else { return "\(c.title) needs a permission that I can't show in full. Open the chat to answer it." }
            if r.choices.isEmpty { return "\(c.title) needs your permission. It's on the card. Say approve, or no." }
            return "\(c.title) asks: \(end(plain(r.text))) " + end(r.choices.map(\.label).joined(separator: ", "))
        }
    }
    enum Own { case later, gotIt, again }
    /// What you say to the Desk itself, not to a chat.
    static func own(_ t: String, _ i: Item?) -> Own? {
        guard let i else { return nil }
        let p = plain(t)
        if ["later", "not now", "skip", "skip it", "skip this", "next", "next one", "maybe later", "do it later"].contains(p) { return .later }
        if ["say it again", "say that again", "repeat", "repeat that", "read it again", "what was that"].contains(p) { return .again }
        if case .finished = i, ["got it", "okay", "ok", "thanks", "thank you", "okay thanks", "ok thanks", "great", "good", "fine", "okay got it"].contains(p) { return .gotIt }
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
    /// A plain answer to the card: a clear yes or no, or one of its choices. It goes there at once; for anything else Hailback works out where.
    static func answers(_ t: String, _ i: Item?) -> Bool {
        guard case .card(let c)? = i else { return false }
        if let all = c.request?.choices, !all.isEmpty { return choice(t, in: all) != nil }
        return yesNo(t) != nil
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
