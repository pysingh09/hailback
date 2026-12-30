import Foundation

/// Sending something exactly once, also when no answer comes back. Every try of the same words has the same key (X-Hb-Req), the
/// server never does one key twice, and it can say what became of it, also after a restart. No views and no network here:
/// tools/desk_check tests it.
struct Delivery {
    struct Try: Equatable { let key: String, at: Double }
    enum End {
        case answered([String: Any])   // the server did it, or said why not
        case refused(String)           // it surely never got there
        case open(Try, String, again: Bool)  // nobody can tell yet; again: trying once more can't do it twice
    }
    /// What became of it, as the server says (GET /api/delivered).
    enum Fate { case done([String: Any]), working, cut, unknown, expired }
    var post: (_ key: String) async throws -> [String: Any]
    var look: (Try) async throws -> Fate
    var pause: (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }

    static let lost = "Not sent: it didn't reach Hailback's server."
    static let slow = "Hailback's server is still busy with it."
    static let silent = "Hailback's server doesn't answer, so I can't tell if it went."
    static let cut = "It may have arrived: Hailback's server stopped in the middle, and can't tell. Open the chat and look before you send it again."
    static let old = "It may have arrived, and it's too long ago to find out. Open the chat and look before you send it again."
    static let down = "Hailback's server isn't running, so nothing was sent."

    /// Sent for the first time, or once more (`again`). A repeat first asks what became of it.
    func send(_ again: Try? = nil, now: Double = Date().timeIntervalSince1970) async -> End {
        let t = again ?? Try(key: "req-" + UUID().uuidString, at: now)
        if again != nil {
            guard let f = try? await look(t) else { return .open(t, Self.silent, again: true) }  // also a server too old to say: then a repeat could be done twice
            if case .unknown = f {} else { return Self.end(f, t) }
        }
        do {
            let r = try await post(t.key)
            return r["unsure"] as? Bool == true ? .open(t, Self.cut, again: false) : .answered(r)
        } catch {
            let e = error as NSError
            if e.domain == NSURLErrorDomain, [NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost].contains(e.code) { return again == nil ? .refused(Self.down) : .open(t, Self.down, again: true) }
            if e.domain != NSURLErrorDomain, (400..<500).contains(e.code) { return .refused("Hailback's server refused it (\(e.code)). Nothing was sent.") }
            var last: Fate?
            for wait in [0.5, 1.5, 3] {  // mostly it did arrive, and only the answer got lost
                await pause(wait)
                last = try? await look(t)
                switch last { case .done, .cut, .expired: return Self.end(last!, t); default: break }
            }
            return last.map { Self.end($0, t) } ?? .open(t, Self.silent, again: true)
        }
    }
    static func end(_ f: Fate, _ t: Try) -> End {
        switch f {
        case .done(let r): return .answered(r)
        case .working: return .open(t, slow, again: true)
        case .unknown: return .open(t, lost, again: true)
        case .cut: return .open(t, cut, again: false)
        case .expired: return .open(t, old, again: false)
        }
    }
    static func fate(_ r: [String: Any]) -> Fate? {
        switch r["state"] as? String {
        case "done": return .done(r["resp"] as? [String: Any] ?? [:])
        case "working": return .working
        case "cut": return .cut
        case "unknown": return .unknown
        case "expired": return .expired
        default: return nil
        }
    }
}
