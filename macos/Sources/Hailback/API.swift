import Foundation

/// One chat as the Hailback server lists it (GET /api/sessions). Only the fields the app uses.
struct Session: Decodable, Identifiable, Hashable {
    let session_id: String
    var id: String { session_id }
    let name: String?
    let agent: String?
    let agent_label: String?
    let state: String?
    let tty: String?
    let cwd: String?
    let term: Bool?
    let last_activity: Double?
    let pinned: Bool?
    let archived: Bool?

    var title: String { (name?.isEmpty == false ? name : nil) ?? agent_label ?? "Chat" }
    var needsYou: Bool { state == "approval" || state == "needs_you" }
    var working: Bool { state == "working" }
    var hasTerminal: Bool { term == true }
    var folder: String {
        guard let cwd else { return "" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return cwd.hasPrefix(home) ? "~" + cwd.dropFirst(home.count) : cwd
    }
}

private struct SessionsResponse: Decodable { let sessions: [Session] }

/// Talks to the Hailback server on this computer. Local requests count as "this computer"; every POST carries
/// X-Dash (the server's guard) and a one-time X-Hb-Req key, so a retried request is never done twice.
final class HailbackAPI: @unchecked Sendable {
    static let shared = HailbackAPI()

    var base: URL {
        URL(string: UserDefaults.standard.string(forKey: "serverURL") ?? "http://127.0.0.1:7788")!
    }

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    func sessions() async throws -> [Session] {
        let (data, resp) = try await session.data(from: base.appendingPathComponent("api/sessions"))
        try check(resp)
        return try JSONDecoder().decode(SessionsResponse.self, from: data).sessions
    }

    @discardableResult
    func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "X-Dash")
        req.setValue("req-" + UUID().uuidString, forHTTPHeaderField: "X-Hb-Req")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        try check(resp)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// The live Server-Sent Events stream of a chat's terminal (GET /api/term/stream).
    func termStreamRequest(sid: String, cols: Int, rows: Int) -> URLRequest {
        var c = URLComponents(url: base.appendingPathComponent("api/term/stream"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "sid", value: sid), .init(name: "cols", value: String(cols)), .init(name: "rows", value: String(rows))]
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

    private func check(_ resp: URLResponse) throws {
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw NSError(domain: "Hailback", code: h.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "The server answered \(h.statusCode)"])
        }
    }
}
