import Foundation

/// What the avatar needs to know about one Claude chat.
struct AvatarChat {
    var id: String
    var state: String              // the server's: working, approval, needs_you, done, waiting_others
    var tool: String? = nil        // the tool running now
    var toolFailedAt: Double? = nil
    var lastActivity: Double = 0
    var feeling: String? = nil
    var strength: Double = 0
    var feltAt: Double = 0
}

enum AvatarMood: String, CaseIterable { case idle, listen, talk, wait, think, read, focus, busy, fail, happy, need }

struct AvatarState: Equatable {
    var mood: AvatarMood = .idle
    var jobs = 0                   // chats working now
    var feeling: String? = nil     // the newest one any chat set
    var strength = 0.0             // fades to 0 over 4 minutes
    var chat: String? = nil        // the chat behind the mood: a click opens it
}

/// Turns every Claude chat into the one mood the avatar shows. Keeps the last list, to notice changes.
struct AvatarMind {
    static let happyFor = 6.0, needFor = 12.0, failFor = 6.0, fadeOver = 240.0
    private static let reading: Set<String> = ["Read", "Grep", "Glob", "WebFetch", "WebSearch"]
    private var before: [String: String]?
    private var event: (mood: AvatarMood, chat: String, until: Double)?

    mutating func update(_ chats: [AvatarChat], now: Double) -> AvatarState {
        for c in chats {
            guard let was = before?[c.id], was != c.state else { continue }
            if c.state == "needs_you" { event = (.need, c.id, now + Self.needFor) }
            else if was == "working" && c.state == "done" && event?.mood != .need { event = (.happy, c.id, now + Self.happyFor) }
        }
        before = Dictionary(chats.map { ($0.id, $0.state) }, uniquingKeysWith: { $1 })
        // over, answered, or working again
        if let e = event, now >= e.until || before?[e.chat] != (e.mood == .need ? "needs_you" : "done") { event = nil }

        let working = chats.filter { $0.state == "working" }.sorted { $0.lastActivity > $1.lastActivity }
        var s = AvatarState(jobs: working.count)
        if let f = chats.filter({ $0.feeling != nil }).max(by: { $0.feltAt < $1.feltAt }) {
            let k = min(1, f.strength) * min(1, max(0, 1 - (now - f.feltAt) / Self.fadeOver))
            if k > 0 { s.feeling = f.feeling; s.strength = k }
        }
        if let c = chats.first(where: { $0.state == "approval" }) { s.mood = .need; s.chat = c.id }
        else if let e = event { s.mood = e.mood; s.chat = e.chat }
        else if let c = working.first(where: { c in c.toolFailedAt.map { now - $0 < Self.failFor } ?? false }) { s.mood = .fail; s.chat = c.id }
        else if working.count > 2 { s.mood = .busy; s.chat = working[0].id }
        else if let c = working.first {
            let tools = working.compactMap(\.tool)
            s.mood = tools.isEmpty ? .think : tools.allSatisfy(Self.reading.contains) ? .read : .focus
            s.chat = c.id
        } else if let c = chats.filter({ $0.state == "needs_you" }).max(by: { $0.lastActivity < $1.lastActivity }) { s.mood = .wait; s.chat = c.id }
        return s
    }
}
