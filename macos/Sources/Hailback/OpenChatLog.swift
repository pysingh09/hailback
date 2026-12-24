import Foundation

/// Which chat is open, and since when: one line per change in ~/.config/hailback/open-chat.jsonl, on this Mac only
/// (chat id and time, no content). It's there to test voice control against real use. Off unless you turn it on:
///   defaults write com.hailback.mac recordOpenChat -bool true
@MainActor
enum OpenChatLog {
    private struct Entry: Encodable, Equatable {
        let sid: String?
        let front: Bool
        var t = 0.0
        enum CodingKeys: String, CodingKey { case t, sid, front }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(t, forKey: .t)
            try c.encode(sid, forKey: .sid)  // null when no chat is open
            try c.encode(front, forKey: .front)
        }
    }
    private static var last: Entry?

    static func note(sid: String?, front: Bool) {
        guard UserDefaults.standard.bool(forKey: Prefs.recordOpenChat) else { last = nil; return }
        var e = Entry(sid: sid, front: front)
        guard e != last else { return }
        last = e
        e.t = Date().timeIntervalSince1970
        guard var line = try? JSONEncoder().encode(e) else { return }
        line.append(10)
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/hailback")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // append in one write; made readable only by you. A failure is ignored: the app matters more than the record.
        let fd = open(dir.appendingPathComponent("open-chat.jsonl").path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { return }
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }
}
