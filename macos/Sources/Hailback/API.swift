import Foundation

/// One chat as the Hailback server lists it (GET /api/sessions). Only the fields the app uses.
struct Session: Decodable, Identifiable, Hashable {
    let session_id: String
    var id: String { session_id }
    let name: String?
    let tab_title: String?
    let agent: String?
    let agent_label: String?
    let state: String?
    let tty: String?
    let cwd: String?
    let term: Bool?
    let last_activity: Double?
    let last_reply: String?  // the end of its newest answer
    let pinned: Bool?
    let archived: Bool?
    let starting: Bool?
    var started: Double? = nil  // when its program was started
    let pending_tool: PendingTool?
    let pending_print: String?  // which request is open: sent back with an answer, so it can't land on another one
    let entrypoint: String?
    let main: Bool?  // the chat that runs the others for you

    // the name you gave the chat (or the tab's title) first, like the web app
    var title: String { [tab_title, name, agent_label].compactMap { $0 }.first { !$0.isEmpty } ?? "Chat" }
    var needsYou: Bool { state == "approval" || state == "needs_you" }
    var working: Bool { state == "working" }
    var needsApproval: Bool { state == "approval" }
    var asksYou: Bool { state == "needs_you" }
    var hasTerminal: Bool { term == true }
    /// A Code chat in the Claude desktop app: Hailback sees its status and messages, but it has no terminal.
    var isDesktop: Bool { entrypoint == "claude-desktop" }
    var isClaude: Bool { agent == "claude-code" }
    var folder: String {
        guard let cwd else { return "" }
        #if os(macOS)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return cwd.hasPrefix(home) ? "~" + cwd.dropFirst(home.count) : cwd
        #else  // the server's home folder, not this phone's
        let parts = cwd.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count >= 3, parts[1] == "Users" || parts[1] == "home" { return "~" + parts.dropFirst(3).map { "/" + $0 }.joined() }
        return cwd
        #endif
    }
}

/// What a chat is asking (permission, a question, a menu on screen), as the server parses it.
struct PendingTool: Decodable, Hashable {
    struct ScreenMenu: Decodable, Hashable { let question: String?; let options: [String]; let selected: Int? }
    struct Option: Decodable, Hashable { let label: String; let description: String? }
    struct Question: Decodable, Hashable { let question: String; let options: [Option]; let multi: Bool? }
    let name: String?
    let brief: String?
    let screen_menu: ScreenMenu?
    let second: String?  // what the middle button really does; "" = there is no such option; nil = an older server
    let questions: [Question]?
}

/// A chat with messages that match a search (GET /api/search), and the matching messages, newest first.
struct SearchChat: Decodable, Identifiable, Hashable {
    struct Hit: Decodable, Hashable {
        let role: String  // "you" or "claude"
        let ts: String
        let snippet: String
        let text: String
    }
    let session_id: String
    var id: String { session_id }
    let title: String
    let cwd: String
    let open: Bool    // running now, so it can be opened as a tab
    let ts: String
    let count: Int
    let hits: [Hit]
}
private struct SearchResponse: Decodable { let results: [SearchChat] }

/// One entry of a chat's conversation (GET /api/conversation): "you", "claude", "tool" or "event".
struct Turn: Decodable { let role: String; let text: String }
private struct ConversationResponse: Decodable { let turns: [Turn] }

private struct SessionsResponse: Decodable { let sessions: [Session]; let phone_open: Bool? }

/// One address of the server (GET /api/endpoints): a direct one (Wi-Fi, Tailscale) or the public one.
struct ServerAddress: Codable, Hashable, Identifiable {
    let name: String
    let url: String
    var id: String { url }
}
private struct EndpointsResponse: Decodable { let endpoints: [ServerAddress]; let `public`: ServerAddress? }

/// Talks to the Hailback server. On the Mac that's this computer (local requests count as "this computer"); on
/// the iPhone it's a paired HTTPS address, with the device cookie from pairing. Every POST carries X-Dash and
/// Origin (the server's guard) and a one-time X-Hb-Req key, so a retried request is never done twice.
final class HailbackAPI: @unchecked Sendable {
    static let shared = HailbackAPI()

    /// The phone app was on screen at the last poll (you're using it there).
    var phoneOpen = false

    /// The iPhone app's chosen address (Wi-Fi, Tailscale or Cloudflare); nil = the paired address.
    var baseOverride: URL?

    var base: URL {
        if let baseOverride { return baseOverride }
        return URL(string: (UserDefaults.standard.string(forKey: "serverURL") ?? "").trimmingCharacters(in: .whitespaces)) ?? URL(string: "http://127.0.0.1:7788")!
    }

    /// scheme://host[:port] of the server, sent as Origin (the server checks it on remote requests)
    var origin: String {
        guard let c = URLComponents(url: base, resolvingAgainstBaseURL: false), let scheme = c.scheme, let host = c.host else { return "" }
        return "\(scheme)://\(host)" + (c.port.map { ":\($0)" } ?? "")
    }

    private func guarded(_ req: inout URLRequest, key: String? = nil) {
        req.setValue("1", forHTTPHeaderField: "X-Dash")
        req.setValue(key ?? "req-" + UUID().uuidString, forHTTPHeaderField: "X-Hb-Req")
        req.setValue(origin, forHTTPHeaderField: "Origin")
    }

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    func sessions() async throws -> [Session] {
        var req = URLRequest(url: base.appendingPathComponent("api/sessions"))
        #if os(macOS)
        req.setValue("mac-app", forHTTPHeaderField: "X-Hb-Client")  // the app shows its own notifications here
        #endif
        let (data, resp) = try await session.data(for: req)
        try check(resp)
        let r = try JSONDecoder().decode(SessionsResponse.self, from: data)
        phoneOpen = r.phone_open ?? false
        return r.sessions
    }

    #if os(macOS)
    /// The Desk's cards. Asking for them is what makes the server write the summaries.
    func desk() async throws -> DeskNews {
        let (data, resp) = try await session.data(from: base.appendingPathComponent("api/desk"))
        try check(resp)
        return try JSONDecoder().decode(DeskNews.self, from: data)
    }

    /// All of the answer a Desk card is about, not the chat's newest one. Throws why not.
    func deskAnswer(_ sid: String, reply: String) async throws -> String {
        var c = URLComponents(url: base.appendingPathComponent("api/desk/answer"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "sid", value: sid), .init(name: "reply", value: reply)]
        let (data, resp) = try await session.data(from: c.url!)
        try check(resp)
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let t = j["text"] as? String else { throw NSError(domain: "HailbackAnswer", code: 0, userInfo: [NSLocalizedDescriptionKey: j["error"] as? String ?? "The server gave no reason."]) }
        return t
    }
    /// What became of a request that got no answer.
    func fate(_ t: Delivery.Try) async throws -> Delivery.Fate {
        var c = URLComponents(url: base.appendingPathComponent("api/delivered"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "key", value: t.key), .init(name: "at", value: String(t.at))]
        var req = URLRequest(url: c.url!); req.timeoutInterval = 5
        let (data, resp) = try await session.data(for: req)
        try check(resp)
        guard let f = Delivery.fate((try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]) else { throw URLError(.badServerResponse) }
        return f
    }
    /// Posts something that must happen exactly once.
    func deliver(_ path: String, _ body: [String: Any], again: Delivery.Try? = nil) async -> Delivery.End {
        await Delivery(post: { try await self.post(path, body, key: $0) }, look: { try await self.fate($0) }).send(again)
    }

    /// Every Claude chat, for the avatar: quick to answer, so it can be asked every second.
    func avatarChats() async throws -> [AvatarChat] {
        struct Feeling: Decodable { let name: String; let strength, at: Double }
        struct Chat: Decodable { let id: String; let state: String; let tool: String?; let tool_failed_at: Double?; let last_activity: Double; let feeling: Feeling? }
        struct Response: Decodable { let chats: [Chat] }
        var req = URLRequest(url: base.appendingPathComponent("api/avatar"))
        req.timeoutInterval = 5
        let (data, resp) = try await session.data(for: req)
        try check(resp)
        return try JSONDecoder().decode(Response.self, from: data).chats.map {
            AvatarChat(id: $0.id, state: $0.state, tool: $0.tool, toolFailedAt: $0.tool_failed_at, lastActivity: $0.last_activity,
                       feeling: $0.feeling?.name, strength: $0.feeling?.strength ?? 0, feltAt: $0.feeling?.at ?? 0)
        }
    }
    #endif

    /// Your messages and Claude's replies, in every chat (running or not), that contain `q`.
    func search(_ q: String) async throws -> [SearchChat] {
        var c = URLComponents(url: base.appendingPathComponent("api/search"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "q", value: q)]
        let (data, resp) = try await session.data(from: c.url!)
        try check(resp)
        return try JSONDecoder().decode(SearchResponse.self, from: data).results
    }

    /// Claude's latest answer in a chat: its last message, with the messages just before it that came without a
    /// tool call in between (one answer written in parts). nil when it hasn't answered yet.
    func lastReply(_ sid: String) async throws -> String? {
        var c = URLComponents(url: base.appendingPathComponent("api/conversation"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "sid", value: sid), .init(name: "limit", value: "40")]
        let (data, resp) = try await session.data(from: c.url!)
        try check(resp)
        var parts: [String] = []
        for t in try JSONDecoder().decode(ConversationResponse.self, from: data).turns.reversed() {
            if t.role == "claude" { parts.insert(t.text, at: 0) } else if !parts.isEmpty || t.role == "you" { break }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// Speech for one piece of text from the natural-voice service (POST /api/tts): WAV audio.
    func tts(_ text: String, voice: String, speed: Double) async throws -> Data {
        var req = URLRequest(url: base.appendingPathComponent("api/tts"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guarded(&req)
        req.timeoutInterval = 60
        req.httpBody = try JSONSerialization.data(withJSONObject: ["text": text, "voice": voice, "speed": speed])
        let (data, resp) = try await session.data(for: req)
        try check(resp)
        return data
    }

    /// The natural voices available (GET /api/tts/voices); empty when the voice service isn't set up.
    func ttsVoices() async -> [String] {
        guard let (data, _) = try? await session.data(from: base.appendingPathComponent("api/tts/voices")),
              let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        return j["voices"] as? [String] ?? []
    }

    /// key: the one of an earlier try of the same request, so the server doesn't do it twice.
    @discardableResult
    func post(_ path: String, _ body: [String: Any], key: String? = nil) async throws -> [String: Any] {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guarded(&req, key: key)
        if path == "api/voice/end-many" { req.timeoutInterval = 90 }  // seconds for each chat
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        try check(resp)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// Uploads a file to this computer (POST /api/upload); returns the path it was saved at.
    /// A voice recording -> text (POST /api/transcribe, Whisper on the server's computer).
    func transcribe(_ audio: Data) async throws -> String {
        var req = URLRequest(url: base.appendingPathComponent("api/transcribe"))
        req.httpMethod = "POST"
        guarded(&req)
        req.setValue("audio/mp4", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 150
        let (data, resp) = try await session.upload(for: req, from: audio)
        try check(resp)
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard j["ok"] as? Bool == true, let text = j["text"] as? String else {
            throw NSError(domain: "Hailback", code: 0, userInfo: [NSLocalizedDescriptionKey: j["error"] as? String ?? "couldn't turn that into text"])
        }
        return text
    }

    func upload(_ url: URL) async throws -> String {
        var req = URLRequest(url: base.appendingPathComponent("api/upload"))
        req.httpMethod = "POST"
        guarded(&req)
        req.setValue(url.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "file", forHTTPHeaderField: "X-Filename")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 120
        let (data, resp) = try await session.upload(for: req, fromFile: url)
        try check(resp)
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let path = j["path"] as? String else {
            throw NSError(domain: "Hailback", code: 0, userInfo: [NSLocalizedDescriptionKey: j["error"] as? String ?? "upload failed"])
        }
        return path
    }

    /// The live Server-Sent Events stream of a chat's terminal (GET /api/term/stream).
    /// fg / bg (rrggbb): the view's colours, so programs in the chat that ask (Claude Code's "auto" theme) see them.
    func termStreamRequest(sid: String, cols: Int, rows: Int, fg: String? = nil, bg: String? = nil) -> URLRequest {
        var c = URLComponents(url: base.appendingPathComponent("api/term/stream"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "sid", value: sid), .init(name: "cols", value: String(cols)), .init(name: "rows", value: String(rows))]
            + (fg.map { [.init(name: "fg", value: $0)] } ?? []) + (bg.map { [.init(name: "bg", value: $0)] } ?? [])
        var req = URLRequest(url: c.url!)
        req.timeoutInterval = 3600
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return req
    }

    var streamSession: URLSession {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 3600
        c.timeoutIntervalForResource = 7 * 24 * 3600
        return URLSession(configuration: c)
    }

    /// The server's other addresses: direct ones in the configured order, and the public one.
    func endpoints() async throws -> (direct: [ServerAddress], public: ServerAddress?) {
        let (data, resp) = try await session.data(from: base.appendingPathComponent("api/endpoints"))
        try check(resp)
        let r = try JSONDecoder().decode(EndpointsResponse.self, from: data)
        return (r.endpoints, r.public)
    }

    /// The current id of a chat opened by an id it had while starting (GET /api/resolve).
    func resolve(_ sid: String) async throws -> String? {
        var c = URLComponents(url: base.appendingPathComponent("api/resolve"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "sid", value: sid)]
        let (data, resp) = try await session.data(from: c.url!)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["sid"] as? String
    }

    /// Pairs this device with a link made on the host (Settings → Paired devices): https://<address>/pair#<code>.
    /// The server answers with the device cookie, which URLSession keeps; returns the server address.
    func pair(link: String, name: String) async throws -> URL {
        guard let u = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme == "https",
              let host = u.host, let code = u.fragment, !code.isEmpty else {
            throw NSError(domain: "Hailback", code: 0, userInfo: [NSLocalizedDescriptionKey: "That isn't a pairing link (https://…/pair#…)."])
        }
        let origin = "https://\(host)" + (u.port.map { ":\($0)" } ?? "")
        var req = URLRequest(url: URL(string: origin + "/api/pair/redeem")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "X-Dash")
        req.setValue(origin, forHTTPHeaderField: "Origin")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["code": code, "name": name])
        let (data, resp) = try await session.data(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
            let msg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String
            throw NSError(domain: "Hailback", code: h.statusCode, userInfo: [NSLocalizedDescriptionKey: msg ?? "The server answered \(h.statusCode)"])
        }
        return URL(string: origin)!
    }

    private func check(_ resp: URLResponse) throws {
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw NSError(domain: "Hailback", code: h.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "The server answered \(h.statusCode)"])
        }
    }
}
