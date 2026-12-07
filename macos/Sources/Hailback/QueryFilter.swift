import Foundation

/// tmux asks its outer terminal about itself (device attributes, modes, colours, cursor position) and turns mouse
/// and focus reporting on for itself. A terminal answers those by "typing" the reply, and input here goes straight
/// into the pane, so the replies would land in the agent as text. Like the web Terminal view, the app removes
/// those requests from the incoming bytes before the terminal sees them. Keeps state across chunks.
final class QueryFilter {
    private var pending: [UInt8] = []
    private static let mouseModes: Set<Int> = [9, 1000, 1001, 1002, 1003, 1004, 1005, 1006, 1015, 1016]

    func filter(_ chunk: [UInt8]) -> [UInt8] {
        var buf = pending + chunk
        pending = []
        var out: [UInt8] = []
        out.reserveCapacity(buf.count)
        var i = 0
        while i < buf.count {
            let b = buf[i]
            guard b == 0x1B, i + 1 < buf.count else {
                if b == 0x1B { pending = Array(buf[i...]); break }  // a lone ESC at the end: wait for the rest
                out.append(b); i += 1; continue
            }
            let kind = buf[i + 1]
            if kind == 0x5B {  // CSI
                guard let end = csiEnd(buf, i + 2) else { pending = Array(buf[i...]); break }
                out.append(contentsOf: rewriteCSI(Array(buf[i...end])))
                i = end + 1
            } else if kind == 0x5D || kind == 0x50 {  // OSC or DCS: up to BEL or ESC \
                guard let (end, termLen) = stringEnd(buf, i + 2, allowBEL: kind == 0x5D) else {
                    if buf.count - i > 65536 { out.append(contentsOf: buf[i...]); i = buf.count; break }  // runaway: pass on
                    pending = Array(buf[i...]); break
                }
                let body = Array(buf[(i + 2)..<end])
                if !(kind == 0x5D ? dropOSC(body) : dropDCS(body)) { out.append(contentsOf: buf[i..<(end + termLen)]) }
                i = end + termLen
            } else {
                out.append(b); i += 1
            }
        }
        buf.removeAll()
        return out
    }

    private func csiEnd(_ b: [UInt8], _ start: Int) -> Int? {
        var j = start
        while j < b.count {
            if (0x40...0x7E).contains(b[j]) { return j }
            if !(0x20...0x3F).contains(b[j]) { return j }  // malformed: end here, passed through unchanged
            j += 1
        }
        return nil
    }

    private func stringEnd(_ b: [UInt8], _ start: Int, allowBEL: Bool) -> (Int, Int)? {
        var j = start
        while j < b.count {
            if allowBEL && b[j] == 0x07 { return (j, 1) }
            if b[j] == 0x1B { if j + 1 < b.count { if b[j + 1] == 0x5C { return (j, 2) } } else { return nil } }
            j += 1
        }
        return nil
    }

    /// The CSI sequence to pass on: empty to drop a request, or mode switches without the mouse/focus modes.
    private func rewriteCSI(_ seq: [UInt8]) -> [UInt8] {
        let body = seq.dropFirst(2)
        guard let final = body.last else { return seq }
        let inner = Array(body.dropLast())
        let prefix: UInt8? = inner.first.flatMap { (0x3C...0x3F).contains($0) ? $0 : nil }
        let rest = prefix == nil ? inner : Array(inner.dropFirst())
        let inters = rest.filter { (0x20...0x2F).contains($0) }
        let params = rest.filter { !(0x20...0x2F).contains($0) }
        let f = Character(UnicodeScalar(final))
        let p = prefix.map { Character(UnicodeScalar($0)) }
        if f == "c" && (p == nil || p == ">" || p == "=") && inters.isEmpty { return [] }        // device attributes
        if f == "p" && inters == [0x24] && (p == nil || p == "?") { return [] }                  // DECRQM
        if f == "n" && (p == nil || p == "?") && inters.isEmpty { return [] }                    // status / cursor report
        if f == "q" && p == ">" { return [] }                                                    // XTVERSION
        if f == "t" && p == nil && inters.isEmpty { return [] }                                  // window size/title reports
        if f == "u" && p == "?" { return [] }                                                    // keyboard protocol query
        if (f == "h" || f == "l") && p == "?" && inters.isEmpty {
            let nums = String(decoding: params, as: UTF8.self).split(separator: ";").map { Int($0) ?? -1 }
            let keep = nums.filter { !Self.mouseModes.contains($0) }
            if keep.count == nums.count { return seq }
            if keep.isEmpty { return [] }
            return Array("\u{1B}[?\(keep.map(String.init).joined(separator: ";"))\(f)".utf8)
        }
        return seq
    }

    private func dropOSC(_ body: [UInt8]) -> Bool {  // colour queries: OSC 4/10/11/12 with "?"
        let s = String(decoding: body, as: UTF8.self)
        guard let n = Int(s.prefix { $0.isNumber }) else { return false }
        return [4, 10, 11, 12].contains(n) && s.contains("?")
    }

    private func dropDCS(_ body: [UInt8]) -> Bool { body.starts(with: [0x24, 0x71]) }  // DECRQSS "$q"
}
