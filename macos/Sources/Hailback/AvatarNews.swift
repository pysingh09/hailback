import Foundation

/// One chat's update beside the avatar.
struct AvatarRow: Identifiable, Equatable {
    enum Kind: Int { case approval, needs, done }
    let id: String, kind: Kind
    var at = 0.0
}

/// Which chats are news: waiting for you (until answered) or just finished (for a while). Seen or dismissed ones go, and working ones never show: the figure itself shows work.
struct AvatarNews {
    static let doneFor = 600.0
    private var before: [String: String]?
    private var news: [String: AvatarRow] = [:]
    private var dismissed: [String: String] = [:]  // chat: the state it was dismissed in

    /// `open`: the chat you're looking at in Hailback; it needs no update.
    mutating func update(_ chats: [AvatarChat], now: Double, open: String?) -> [AvatarRow] {
        let states = Dictionary(chats.map { ($0.id, $0.state) }, uniquingKeysWith: { $1 })
        for c in chats {
            let was = before?[c.id]
            if dismissed[c.id] != nil, dismissed[c.id] != c.state { dismissed[c.id] = nil }
            switch c.state {
            case "approval": if was != c.state { news[c.id] = AvatarRow(id: c.id, kind: .approval, at: now) }  // also one that was open before the avatar was
            case "needs_you": if before != nil, was != c.state { news[c.id] = AvatarRow(id: c.id, kind: .needs, at: now) }
            case "done": if let was, was != c.state { news[c.id] = was == "working" ? AvatarRow(id: c.id, kind: .done, at: now) : nil }
            default: news[c.id] = nil
            }
        }
        before = states
        news = news.filter { states[$0.key] != nil && !($0.value.kind == .done && now - $0.value.at > Self.doneFor) }
        dismissed = dismissed.filter { states[$0.key] != nil }
        if let open, let r = news[open], r.kind != .approval { news[open] = nil }  // you've seen it
        return news.values.filter { $0.id != open && dismissed[$0.id] == nil }
            .sorted { ($0.kind.rawValue, -$0.at, $0.id) < ($1.kind.rawValue, -$1.at, $1.id) }
    }
    /// Gone until the chat's state changes.
    mutating func dismiss(_ id: String) { dismissed[id] = before?[id] }
}

extension AvatarNews {
    /// What an update says of an answer: no quoted notes or Markdown marks, never from the middle of a sentence, and the question itself when it asks one.
    /// `reply` is the end of the answer; the server cuts it at 300 characters.
    static func line(_ reply: String, asks: Bool) -> String {
        var t = reply.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(">") }.joined(separator: " ")
        t = t.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "[*`#]+", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        var parts: [String] = []
        t.enumerateSubstrings(in: t.startIndex..., options: .bySentences) { p, _, _, _ in if let p = p?.trimmingCharacters(in: .whitespaces), !p.isEmpty { parts.append(p) } }
        if reply.count >= 300, parts.count > 1 { parts.removeFirst() }  // its start was cut off
        if asks, let q = parts.last(where: { $0.hasSuffix("?") }) { return q }
        return parts.joined(separator: " ")
    }
}
