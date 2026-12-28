// Checks AvatarNews.swift: which chats get an update beside the avatar, in what order, and when it goes.
import Foundation

@main struct Check {
    static func main() {
        var failed = 0, n = AvatarNews()
        func c(_ id: String, _ s: String, _ tool: String? = nil) -> AvatarChat { AvatarChat(id: id, state: s, tool: tool) }
        func check(_ now: Double, _ chats: [AvatarChat], open: String? = nil, _ want: [String], _ what: String) {
            let got = n.update(chats, now: now, open: open).map { "\($0.id):\($0.kind)" }
            if got != want { failed += 1; print("FAIL \(what): \(got), wanted \(want)") }
        }
        check(0, [c("a", "needs_you"), c("b", "done"), c("w", "working")], [], "chats that were waiting already aren't news")
        check(1, [c("a", "needs_you"), c("b", "working"), c("w", "working")], [], "working ones never show")
        check(2, [c("a", "needs_you"), c("b", "done"), c("w", "needs_you")], ["w:needs", "b:done"], "finished and needs you, the waiting one first")
        check(3, [c("a", "approval"), c("b", "done"), c("w", "needs_you")], ["a:approval", "w:needs", "b:done"], "an approval is first")
        check(4, [c("a", "approval"), c("b", "done"), c("w", "done")], ["a:approval", "b:done"], "answered without working: no \"finished\"")
        check(5, [c("a", "working"), c("b", "done")], open: "b", [], "the open chat needs no update")
        check(6, [c("a", "working"), c("b", "done")], [], "and doesn't come back when you leave it")
        check(7, [c("a", "working"), c("b", "done")], [], "nothing new")
        check(8, [c("a", "done"), c("b", "done")], ["a:done"], "finished")
        n.dismiss("a"); check(8.1, [c("a", "done"), c("b", "done")], [], "dismissed"); check(8.2, [c("a", "working")], [], "and working"); check(8.3, [c("a", "done")], ["a:done"], "finished again: news again")
        check(9, [c("a", "approval")], open: "a", [], "an approval in the open chat"); check(10, [c("a", "approval")], ["a:approval"], "stays until it's answered")
        check(11, [c("a", "working")], [], "answered"); check(12, [c("a", "done")], ["a:done"], "done")
        check(13 + AvatarNews.doneFor, [c("a", "done")], [], "a finished one goes after a while")
        check(700, [], [], "ended"); check(701, [c("z", "approval")], ["z:approval"], "new chat that asks")
        var first = AvatarNews(); if first.update([c("q", "approval")], now: 0, open: nil).map(\.id) != ["q"] { failed += 1; print("FAIL an approval already open when it starts") }
        func says(_ r: String, _ asks: Bool, _ want: String) { let got = AvatarNews.line(r, asks: asks); if got != want { failed += 1; print("FAIL says \(got), wanted \(want)") } }
        says("> **Coach** 7/10\n> Tighter", false, ""); says("All **14** tests pass. See [the log](http://x.y/z).", false, "All 14 tests pass. See the log.")
        says("I can use either. Which library should I use? Both are free.", true, "Which library should I use?")
        says("//example.com/license)? " + String(repeating: "It is needed first. ", count: 15) + "Shall I go on?", true, "Shall I go on?")
        says(String(repeating: "x", count: 290) + " end of it. The build is live.", false, "The build is live.")
        print(failed == 0 ? "avatar news: ok" : "avatar news: \(failed) failed"); exit(failed == 0 ? 0 : 1)
    }
}
