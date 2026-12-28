// Checks AvatarMood.swift: three chats changing at once must always give the right single mood.
import Foundation

@main struct Check {
    static func main() {
        var t = 1000.0, m = AvatarMind(), failed = 0
        func chats(_ a: (String, String?), _ b: (String, String?), _ c: (String, String?)) -> [AvatarChat] {
            zip(["A", "B", "C"], [a, b, c]).map { AvatarChat(id: $0, state: $1.0, tool: $1.1) }
        }
        func want(_ mood: AvatarMood, _ chat: String?, _ l: [AvatarChat], after: Double = 2, _ note: String) {
            t += after
            let s = m.update(l, now: t)
            if s.mood != mood || s.chat != chat { failed += 1; print("FAIL \(note): want \(mood) \(chat ?? "-"), got \(s.mood) \(s.chat ?? "-")") }
        }
        let W = "working", D = "done", N = "needs_you", Q = "approval"
        want(.idle, nil, chats((D, nil), (D, nil), (D, nil)), "first list: old finished chats don't celebrate")
        want(.focus, "A", chats((W, "Bash"), (D, nil), (D, nil)), "running")
        want(.read, "A", chats((W, "Read"), (D, nil), (D, nil)), "reading")
        want(.think, "A", chats((W, nil), (D, nil), (D, nil)), "thinking")
        var l = chats((W, nil), (D, nil), (D, nil)); l[0].toolFailedAt = t + 1
        want(.fail, "A", l, "a tool just failed")
        want(.think, "A", l, after: 7, "the failure passes")
        want(.busy, "A", chats((W, "Bash"), (W, "Edit"), (W, nil)), "three working")
        want(.happy, "B", chats((W, "Bash"), (D, nil), (W, nil)), "one finished")
        want(.need, "C", chats((W, "Bash"), (D, nil), (N, nil)), "one needs you: beats finished")
        want(.need, "A", chats((Q, nil), (D, nil), (N, nil)), "approval beats everything")
        want(.need, "A", chats((Q, nil), (D, nil), (N, nil)), after: 600, "approval stays until answered")
        want(.focus, "A", chats((W, "Bash"), (D, nil), (N, nil)), "answered: back to work")
        want(.happy, "A", chats((D, nil), (D, nil), (N, nil)), "finished")
        want(.wait, "C", chats((D, nil), (D, nil), (N, nil)), after: 7, "quiet, one waits on you")
        want(.idle, nil, [], "no chats")
        want(.think, "B", chats((D, nil), (W, nil), (D, nil)), "new chats after an empty list")
        want(.need, "B", chats((D, nil), (N, nil), (D, nil)), "asks you")
        want(.think, "B", chats((D, nil), (W, nil), (D, nil)), "you answered: stops asking at once")

        var f = chats((W, nil), (D, nil), (D, nil))
        f[0].feeling = "curious"; f[0].strength = 0.8; f[0].feltAt = t
        f[1].feeling = "warm"; f[1].strength = 1; f[1].feltAt = t - 60
        var s = m.update(f, now: t)
        if s.feeling != "curious" || abs(s.strength - 0.8) > 0.001 { failed += 1; print("FAIL newest feeling wins", s) }
        s = m.update(f, now: t + 120)
        if abs(s.strength - 0.4) > 0.001 { failed += 1; print("FAIL half faded after 2 minutes", s) }
        s = m.update(f, now: t + 241)
        if s.feeling != nil { failed += 1; print("FAIL gone after 4 minutes", s) }
        print(failed == 0 ? "avatar mood: ok" : "avatar mood: \(failed) failed"); exit(failed == 0 ? 0 : 1)
    }
}
