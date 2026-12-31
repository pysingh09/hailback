// Checks DeskModel.swift: the conversation, what still waits in it, and what typed words mean.
import Foundation

@main struct Check {
    static func main() async {
        var failed = 0
        func ok(_ c: Bool, _ what: String) { if !c { failed += 1; print("FAIL \(what)") } }
        func card(_ sid: String, _ kind: String = "question", view: String = "v", print: String = "", since: Double = 0, summary: String = "ready", say: String = "") -> DeskCard {
            DeskCard(sid: sid, title: sid, view: view, print: print, kind: kind, say: say, ask: "", yes: "", summary: summary, since: since, request: nil)
        }
        func news(_ c: [DeskCard], _ f: [DeskCard] = []) -> DeskNews { DeskNews(cards: c, finished: f) }
        func names(_ t: DeskThread) -> [String] { t.entries.map { $0.card?.sid ?? "-" } }
        func entry(_ c: DeskCard, finished: Bool = false) -> DeskThread.Entry { .init(id: 1, at: 0, what: finished ? .finished(c) : .waits(c)) }

        // opened at 100: what finished before is the past, what still waits isn't
        let old = card("old", "result", since: 50), fresh = card("new", "result", since: 101)
        var q = DeskThread(finished: [old, fresh], opened: 100)
        q.update(news([card("b", since: 20), card("a", "approval", since: 10)], [old, fresh]), now: 101)
        ok(names(q) == ["a", "b", "new"], "starts with what waits, not with what had finished; oldest first")
        ok(!q.ready(101.3) && q.ready(101.7), "buttons wait a moment")
        ok(q.only == nil && q.waiting.count == 2, "two wait: a bare yes means neither")
        q.done(q.entries[0].id, "You said yes"); ok(names(q).count == 3 && !q.entries[0].waiting && q.only?.card?.sid == "b", "answered: it stays in the conversation, closed")
        q.update(news([card("a", "approval", since: 10), card("b", since: 20)], [old, fresh]), now: 103); ok(q.entries.count == 3 && !q.entries[0].waiting, "and stays closed while the server's list is old")
        q.update(news([card("a", "approval", print: "p2", since: 10), card("b", since: 20)], [old, fresh]), now: 104)
        ok(names(q) == ["a", "b", "new", "a"] && q.entries[3].waiting && !q.ready(104.2), "it asks something new: a new message")
        q.update(news([card("a", "approval", print: "p3"), card("b", since: 20)]), now: 105)
        ok(!q.entries[3].waiting && q.entries[3].over == "It moved on" && q.entries[4].waiting, "it changed by itself: the old one can't be answered any more")
        q.update(news([card("a", "approval", print: "p3")]), now: 106); ok(q.entries[1].over == "No longer waiting" && q.entries.count == 5, "answered somewhere else")
        q.update(news([card("a", "approval", print: "p3"), card("b", since: 20)]), now: 107); ok(q.entries[1].waiting && q.entries.count == 5 && !q.ready(107.1), "gone for a moment only: the same message again")
        q.update(news([], [fresh]), now: 108); ok(q.entries.count == 5 && q.waiting.isEmpty, "a finished one comes in once")
        q.update(news([], []), now: 109); ok(q.entries.count == 5 && q.entries[2].over.isEmpty, "seen: it stays in the conversation")
        q.add(.me("hi", to: "b"), now: 110); ok(q.entries.count == 6 && DeskThread().entries.isEmpty, "your words are in it too, and a new one is empty")

        // the summary comes later: the same message
        var m = DeskThread(); m.update(news([], [card("s", "result", since: 1, summary: "making")]), now: 1)
        ok(m.toRead(talking: false) == nil, "not read before its summary is there")
        m.update(news([], [card("s", "result", since: 1, say: "Done")]), now: 2)
        ok(m.entries.count == 1 && DeskThread.aloud(m.toRead(talking: false)) == "Done.", "then it is")
        m.wasRead(1); ok(m.toRead(talking: false) == nil && m.focus == nil && m.about(5)?.id == 1, "once; and what you say next is about it")

        // the microphone in the box writes; it never sends, and your own typing wins
        var sp = SpokenDraft("")
        ok(sp.with("fix the", box: "") == "fix the" && sp.with(" fix the header ", box: "fix the") == "fix the header", "spoken words replace the earlier guess of the same words")
        ok(sp.with("fix the header now", box: "fix the footer") == nil, "what you corrected by hand stays")
        sp = SpokenDraft("fix the header"); ok(sp.with("and the footer", box: "fix the header") == "fix the header and the footer", "speaking again adds to the draft")
        ok(sp.with("", box: "fix the header and the footer") == "fix the header and the footer", "nothing heard changes nothing")

        // what you say next is about the last finished answer; an old one still goes along, so the server can refuse a stray "yes"
        var g = DeskThread(); g.update(news([], [card("w", "result")]), now: 1)
        g.update(DeskNews(chats: [DeskChat(sid: "w", title: "w", view: "newer")]), now: 10)
        ok(g.about(14)?.card?.view == "v", "the server is told which answer you saw, also when its chat has moved on")
        var cp = DeskThread(); cp.add(.me("fix it", to: "docs"), now: 1); cp.add(.hailback("Two are working."), now: 1); cp.add(.finished(card("w", "result", say: "Fixed.")), now: 1)
        ok(cp.text(of: [1, 3]) == "You, to docs: fix it\n\nw: Fixed." && cp.text(of: []) == "", "selected messages are copied in order, with who said what")

        // finished, and its summary turns out to be a question: the same message changes, no second one beside a spinner
        var one = DeskThread(); one.update(news([], [card("w", "result", summary: "making")]), now: 1)
        one.update(news([card("w", "question")], []), now: 5)
        ok(one.entries.count == 1 && one.waiting.count == 1 && one.entries[0].card?.summary == "ready", "one answer is one message, also when it turns out to ask something")
        ok(!one.ready(5.1) && one.ready(6), "and its buttons wait a moment, as for anything new")

        // the server stops listing it before its summary came: no spinner for ever
        var o = DeskThread(); o.update(news([card("w", summary: "making")], [card("s", "result", summary: "making")]), now: 1)
        ok(o.orphans.isEmpty, "a summary that's on its way is waited for")
        o.update(news([], []), now: 2); ok(o.orphans.count == 2, "one that can't come any more is noticed, waiting or finished")
        for e in o.orphans { o.fill(e.id, "Its own words") }
        ok(o.orphans.isEmpty && o.entries.allSatisfy { $0.card?.say == "Its own words" && $0.card?.summary != "making" }, "and shows the chat's own words")

        // aloud, one at a time
        var v = DeskThread(); v.update(news([card("a", since: 1), card("b", since: 2)]), now: 0)
        v.wasRead(v.toRead(talking: true)!.id); ok(v.about(1)?.card?.sid == "a" && v.toRead(talking: true) == nil && v.toRead(talking: false)?.card?.sid == "b", "in a conversation the next waits for your answer")
        v.putOff(); ok(v.toRead(talking: true)?.card?.sid == "b" && v.about(1) == nil, "later: the next one, and no yes for the first by accident")
        v.wasRead(2); v.done(sid: "b"); ok(v.focus == nil && v.waiting.map { $0.card!.sid } == ["a"] && v.about(1) == nil, "answered aloud; the one put off isn't answered by a stray yes")
        v.again(); ok(v.toRead(talking: true) != nil, "say it again")
        var many = DeskThread(); many.update(news([card("w")]), now: 0); for i in 0..<300 { many.add(.hailback("\(i)"), now: 1) }
        ok(many.entries.count == DeskThread.most && many.waiting.count == 1, "a long one drops the oldest, never one that waits")

        // what a typed yes answers
        var t2 = DeskThread(); t2.update(news([card("a", "approval", print: "p1")]), now: 0)
        let first = t2.entries[0], seen: Set<Int> = [first.id]
        func refused(_ r: DeskThread.Route) -> Bool { if case .refuse = r { return true }; return false }
        ok(t2.route("yes", to: nil, meant: seen, replied: nil, asking: nil) == .entry(first), "a yes for the only one")
        ok(refused(t2.route("yes", to: nil, meant: seen.union([9]), replied: nil, asking: 9)), "never for a chat while Hailback's own question is open")
        ok(DeskThread().route("yes", to: nil, meant: [9], replied: nil, asking: 9) == .confirm(true) && DeskThread().route("no", to: nil, meant: [9], replied: nil, asking: 9) == .confirm(false), "with nothing else waiting it answers that question")
        ok(refused(t2.route("yes", to: nil, meant: [], replied: nil, asking: nil)) && refused(t2.route("yes", to: "a", meant: [], replied: nil, asking: nil)), "not for one that came while you typed, also when you picked the chat")
        t2.update(news([card("a", "approval", print: "p2")]), now: 1)
        ok(refused(t2.route("yes", to: "a", meant: [2], replied: first.id, asking: nil)) && t2.route("yes", to: "a", meant: [2], replied: 2, asking: nil) == .entry(t2.entries[1]), "Reply is for that message, not the chat's next one")
        ok(refused(DeskThread().route("yes", to: nil, meant: [], replied: nil, asking: 9)), "nor for a question Hailback asked while you typed")
        var t3 = DeskThread(); t3.update(news([card("a", "approval")], [card("d", "result", since: 1)]), now: 0); let ids = t3.entries.map(\.id)
        let wasA = t3.entries.first { $0.card?.sid == "a" }!.id, doneD = t3.entries.first { $0.card?.sid == "d" }!.id
        t3.update(news([card("d", "approval", view: "v2")], [card("d", "result", since: 1)]), now: 1)
        ok(refused(t3.route("yes", to: "a", meant: Set(ids), replied: wasA, asking: nil)), "Reply on one that's no longer waiting sends nothing")
        ok(refused(t3.route("yes", to: "d", meant: Set(t3.entries.map(\.id)), replied: doneD, asking: nil)), "Reply on finished work can't answer what that chat asks next")
        t3.update(news([], [card("d", "result", since: 1)]), now: 2); ok(t3.route("go on", to: "d", meant: [], replied: doneD, asking: nil) == .free, "but it's a follow-up while nothing else is asked")
        t2.update(news([card("a", "approval", print: "p2"), card("b")]), now: 2)
        ok(refused(t2.route("yes", to: nil, meant: [2, 3], replied: nil, asking: nil)) && t2.route("yes", to: "b", meant: [2, 3], replied: nil, asking: nil) == .entry(t2.entries[2]), "two wait: only when you say which")
        ok(t2.route("what is docs doing", to: nil, meant: [2, 3], replied: nil, asking: nil) == .free && t2.route("hi", to: "z", meant: [], replied: nil, asking: nil) == .free, "anything else is no answer")

        // tasks: your words start a thread; what that chat brings goes into it
        do {
        func work(_ w: [String] = [], _ c: [DeskCard] = [], _ f: [DeskCard] = [], q: [String: Int]? = nil) -> DeskNews { DeskNews(cards: c, finished: f, working: w.map { DeskChat(sid: $0, title: $0, view: "v") }, chats: [], queued: q) }
        var t = DeskThread(); let a1 = t.add(.me("fix the header", to: "docs"), now: 10); t.begin(a1, "Fix the header", sid: "docs", now: 10)
        t.update(work(["docs"]), now: 11); ok(t.status(a1) == .working && t.timeline.count == 1, "a task is in progress")
        t.update(work([], [], [card("docs", "result", view: "old", since: 5)]), now: 12); ok(t.status(a1) == .working && t.timeline.count == 2, "an answer from before it isn't its answer")
        t.update(work([], [card("docs", "approval", print: "p", since: 14)]), now: 14)
        ok(t.status(a1) == .needs && t.thread(a1).count == 1 && t.timeline.last?.id == a1 && t.only?.root == a1, "its question goes into its thread, and it comes to the end of the list")
        t.done(t.thread(a1)[0].id, "You said yes", now: 15); ok(t.status(a1) == .working, "answered: in progress again")
        t.update(work([], [], [card("docs", "result", view: "n", since: 20, summary: "making")]), now: 20); ok(t.status(a1) == .answered && t.thread(a1).count == 2, "finished: done")
        t.update(work([], [card("docs", "question", view: "n", since: 20)]), now: 21); ok(t.status(a1) == .needs && t.thread(a1).count == 2, "its summary says it asks something: needs you")
        let f1 = t.add(.me("the blue one", to: "docs"), root: a1, now: 22); t.done(sid: "docs"); t.follow([f1], a1, now: 22); ok(t.status(a1) == .working && t.timeline.filter { $0.job != nil }.count == 1, "what you add stays in the thread")
        // two for one chat, the second still queued
        let b1 = t.add(.me("and the footer", to: "docs"), now: 30); t.begin(b1, "Footer", sid: "docs", now: 30)
        t.update(work(["docs"], q: ["docs": 1]), now: 31); ok(t.status(b1) == .queued && t.status(a1) == .working, "a queued one says so")
        t.update(work([], [], [card("docs", "result", view: "x", since: 33)], q: ["docs": 1]), now: 33); ok(t.status(a1) == .answered && t.status(b1) == .queued, "the first answer is for the first")
        t.update(work(["docs"]), now: 34); t.update(work([], [], [card("docs", "result", view: "y", since: 40)]), now: 40); ok(t.status(b1) == .answered && t.thread(b1).count == 1, "the next for the second")
        var u = DeskThread(); for (i, n) in ["one", "two"].enumerated() { let k = u.add(.me(n, to: "d"), now: Double(i)); u.begin(k, n, sid: "d", now: Double(i)) }
        u.update(work([], [], [card("d", "result", since: 9)]), now: 9); ok(u.status(1) == .answered && u.status(2) == .answered && u.thread(2).count == 1 && u.thread(1).count == 1, "both given, one answer: both done, the first says where")
        // the first asks for a permission while the second is queued: your yes doesn't put it behind that one
        var y = DeskThread(); for i in 1...2 { let k = y.add(.me("job \(i)", to: "d"), now: Double(i)); y.begin(k, "Job \(i)", sid: "d", now: Double(i)) }
        y.update(work([], [card("d", "approval", print: "p", since: 3)], q: ["d": 1]), now: 3); ok(y.status(1) == .needs && y.status(2) == .queued, "the first asks, the second waits")
        let yes = y.add(.me("Yes", to: "d"), root: 1, now: 4); y.done(y.thread(1)[0].id, "You said yes", now: 4); y.follow([], 1, now: 4)
        y.update(work(["d"], q: ["d": 1]), now: 5); ok(y.status(1) == .working && y.status(2) == .queued && y.entry(yes)?.words == false, "answered: the first goes on, the second still waits")
        let more = y.add(.me("in blue", to: "d"), root: 1, now: 6); y.follow([more], 1, now: 6)
        y.update(work([], [], [card("d", "result", view: "r1", since: 8)], q: ["d": 2]), now: 8)
        ok(y.thread(1).last?.card != nil && y.status(1) == .queued && y.status(2) == .queued, "its answer is in its thread, and what you added is still to come")
        y.update(work([], [], [card("d", "result", view: "r2", since: 12)], q: ["d": 1]), now: 12); ok(y.status(2) == .answered && y.status(1) == .queued, "then the second")
        y.update(work([], [], [card("d", "result", view: "r3", since: 15)]), now: 15); ok(y.status(1) == .answered && y.thread(1).filter { $0.card?.kind == "result" }.count == 2, "then what you added")
        // in a thread your voice is only for what's in it, and not for what only just came
        var v = DeskThread(); let v1 = v.add(.me("job", to: "d"), now: 1); v.begin(v1, "Job", sid: "d", now: 1)
        v.update(work(["d"], [card("other", "approval", print: "p", since: 2)]), now: 2)
        ok(v.about(5)?.card?.sid == "other" && v.about(5, inside: v1) == nil && v.toRead(talking: true, inside: v1) == nil, "another chat's permission isn't what a yes in this thread is for")
        v.update(work([], [card("other", "approval", print: "p", since: 2), card("d", "approval", print: "q", since: 6)]), now: 6)
        ok(v.about(6.2, inside: v1) == nil && v.about(7, inside: v1)?.card?.sid == "d", "its own is, a moment after it came")
        let nj = DeskThread.Job(title: "n", sid: nil, tty: "t1", asked: 100)
        ok(nj.isIt(tty: "t1", started: 101, now: 110) && !nj.isIt(tty: "t1", started: 40, now: 110) && !nj.isIt(tty: "t1", started: 500, now: 505) && !nj.isIt(tty: "t1", started: nil, now: 110) && !nj.isIt(tty: "t2", started: 101, now: 110), "a new chat is only the one that began just after you asked")
        // by hand, across openings, and a chat that brings nothing
        t.mark(b1, done: false, now: 50); ok(t.status(b1) == .working, "you can say it isn't done"); t.mark(b1, done: true, now: 51); ok(t.status(b1) == .marked, "or that it is")
        var o = DeskThread(); let o1 = o.add(.me("build it", to: "d"), now: 1); o.begin(o1, "Build", sid: "d", now: 1); o.add(.hailback("hi"), now: 1)
        var n2 = DeskThread(finished: [card("d", "result", since: 5), card("e", "result", since: 5)], opened: 9, from: o); n2.update(work([], [], [card("d", "result", since: 5), card("e", "result", since: 5)]), now: 9)
        ok(n2.timeline.count == 1 && n2.status(o1) == .answered, "opened again: only tasks not done are kept, with what came of them meanwhile")
        ok(DeskThread(from: n2).entries.isEmpty && DeskThread(kept: o.kept).status(1) == .working, "a done one is gone next time; one that isn't outlives a restart")
        o.update(work(["d"]), now: 60); ok(o.quiet(60).isEmpty, "busy isn't quiet"); o.update(work(), now: 61); ok(o.quiet(61).map(\.id) == [o1], "answered elsewhere: noticed")
        // one place for each chat: news never starts another thread
        var h = DeskThread(); h.update(work([], [card("d", "approval", print: "p1", since: 1), card("e", "question", since: 2)]), now: 2)
        h.update(work([], [card("d", "approval", print: "p2", since: 3), card("e", "question", since: 2)]), now: 3)
        h.update(work([], [card("e", "question", since: 2)], [card("d", "result", view: "r", since: 5)]), now: 5)
        ok(h.timeline.map(\.chat) == ["e", "d"] && h.thread(1).count == 2 && h.newest(1)?.card?.view == "r" && h.status(1) == nil, "three from one chat without a task: one row, its newest shown, no status")
        ok(h.about(9, inside: 1)?.card?.sid == "d" && h.about(9, inside: 2)?.id == 2 && h.toRead(talking: true, inside: 2)?.id == 2, "in its thread, the first message counts too")
        let h1 = h.add(.me("now fix the footer too", to: "d"), root: 1, now: 10); h.follow([h1], 1, now: 10); h.promote(1, "Fix the footer", by: h1, sid: "d", now: 10)
        h.update(work(["d"], [card("e", "question", since: 2)]), now: 11); ok(h.status(1) == .working && h.timeline.count == 2, "answered with work: that thread is the task")
        h.update(work([], [card("e", "question", since: 2)], [card("d", "result", view: "r2", since: 15)]), now: 15); ok(h.status(1) == .answered && h.thread(1).last?.card?.view == "r2" && h.timeline.count == 2, "and its result comes there")
        h.mark(1, done: true, now: 16); h.update(work([], [], [card("d", "result", view: "r3", since: 17)]), now: 17); ok(h.status(1) == .marked && h.thread(1).last?.card?.view == "r3", "more after you marked it done: same thread, still done")
        h.update(work([], [card("d", "approval", print: "p9", since: 18)]), now: 18); ok(h.status(1) == .needs && h.timeline.count == 2, "it asks after all: same thread, needs you")
        ok(h.kept.map(\.text) == ["now fix the footer too"] && DeskThread(from: h).entries.contains { $0.id == h1 }, "such a task is kept as well, by your words")
        var g = DeskThread(); let g1 = g.add(.me("how far is it?", to: "d"), now: 1); g.talk(g1, "d"); ok(g.home("d") == g1, "a question isn't a task")
        g.update(work([], [], [card("d", "result", since: 4)]), now: 4); ok(g.timeline.count == 1 && g.thread(g1).count == 1 && g.status(g1) == nil, "but its answer comes under it")
        var m = DeskThread(); for i in 1...260 { m.update(work([], [], [card("d", "result", view: "\(i)", since: Double(i))]), now: Double(i)) }
        ok(m.timeline.count == 1 && m.entries.count == DeskThread.most && m.newest(1)?.card?.view == "260", "a long one loses its oldest, never the row")
        // merged by hand: one thread, the older words first, still going on if either was
        var k = DeskThread(); for (i, n) in ["header", "footer"].enumerated() { let z = k.add(.me(n, to: "d"), now: Double(i * 10 + 1)); k.begin(z, n, sid: "d", now: Double(i * 10 + 1)); if i == 0 { k.update(work([], [], [card("d", "result", view: "h", since: 5)]), now: 5) } }
        let other = k.add(.me("deploy", to: "e"), now: 12); k.begin(other, "deploy", sid: "e", now: 12); k.update(work(["d", "e"]), now: 13)
        let foot = k.entries.first { $0.job?.title == "footer" }!.id
        ok(k.alike(1).map(\.id) == [foot] && k.merge(1, into: other, now: 14) == nil && k.merge(1, into: 1, now: 14) == nil, "only threads of the same chat")
        ok(k.brief.map { $0["title"] as? String } == ["header", "footer", "deploy"] && k.brief[0]["state"] as? String == "done", "what Hailback sees of them")
        ok(k.merge(1, into: foot, now: 14) == 1 && k.timeline.count == 2 && k.entry(1)?.job?.title == "footer" && k.status(1) == .working && k.thread(1).count == 2, "a done one into one in progress: one thread, in progress")
        k.update(work(["e"], [], [card("d", "result", view: "f", since: 20)]), now: 20); ok(k.status(1) == .answered && k.thread(1).last?.card?.view == "f", "its answer comes there")
        let on = k.add(.me("and make it blue", to: "d"), now: 21); k.follow([on], 1, now: 21); ok(k.status(1) == .working && k.timeline.count == 2, "related words go on with a done one")
        ok(DeskThread.work("yes do it") == nil && DeskThread.work("fix the header on pricing") != nil, "a word or three isn't work")

        }

        // how a task ended: an answer, a stop, a closed chat and your own mark are four different things, and none says "verified"
        do {
            func one(_ id: String) -> DeskThread { var t = DeskThread(); let i = t.add(.me("fix it", to: id), now: 1); t.begin(i, "Fix it", sid: id, now: 1); return t }
            var a = one("d"); a.update(news([], [card("d", "result", since: 5)]), now: 5); ok(a.status(1) == .answered, "it answered")
            var quiet = card("d", "result", view: "s", since: 5); quiet.silent = true
            var b = one("d"); b.update(news([], [quiet]), now: 5); ok(b.status(1) == .stopped && DeskThread.announce(b.thread(1)[0]) == "d stopped without an answer", "it stopped without an answer: that isn't an answer")
            var c = one("d"); c.over(1, .gone, .note("closed"), now: 9); ok(c.status(1) == .gone, "its chat was closed")
            var d = one("d"); d.mark(1, done: true, now: 9); ok(d.status(1) == .marked, "you said so")
            b.follow([b.add(.me("go on", to: "d"), root: 1, now: 10)], 1, now: 10); b.update(DeskNews(working: [DeskChat(sid: "d", title: "d", view: "v")]), now: 11); ok(b.status(1) == .working, "and it goes on when you do")
            for s in DeskThread.Status.allCases { ok(!(s.name + s.counted(2)).lowercased().contains("verif") && !s.means.isEmpty, "\(s) never says it was verified") }
            ok(DeskThread.Status.answered.means.contains("Nobody has checked") && DeskThread.Status.allCases.filter(\.over).count == 4, "an answer says that nobody checked it")
            let old = #"{"title":"t","asked":1,"touched":1,"open":true,"marked":false}"#
            ok((try? JSONDecoder().decode(DeskThread.Job.self, from: Data(old.utf8)))?.title == "t", "tasks kept by an older version are still read")
        }

        // where it goes, before and after
        do {
            var t = DeskThread(); let w = t.add(.me("a", to: ""), sent: .going, now: 1), g = t.add(.hailback("x"), now: 1)
            t.sent(w, .unsure("?", again: true)); t.add(.me("in a thread", to: ""), sent: .unsure("?", again: false), root: g, now: 2)
            let n = DeskThread(from: t); ok(n.entries.count == 2 && n.timeline.count == 2, "words nobody knows the fate of are still there when it's opened again")
            func pre(_ r: DeskThread.Route, _ name: String? = nil, busy: Bool = false, main: Bool = false) -> String { DeskThread.preview(r, card: nil, to: name, busy: busy, main: main) }
            ok(pre(.free).hasPrefix("Hailback picks the chat") && pre(.free, "docs") == "Enter sends this to docs" && pre(.free, "docs", busy: true).contains("queue"), "said before you press Enter")
            ok(pre(.free, main: true) == "Enter starts the main chat with this" && pre(.refuse("Why.")) == "Enter won't send this. Why.", "also when it starts the main chat, or nothing will go")
            let p = DeskCard(sid: "p", title: "docs", view: "v", print: "1", kind: "approval", say: "", ask: "", yes: "", summary: "none", since: 0, request: .init(text: "ls", whole: true, choices: []))
            ok(pre(.entry(entry(p))) == "Enter answers the permission request of docs" && pre(.entry(entry(card("b")))) == "Enter answers b", "an answer to a permission says so")
            let r = DeskThread.route
            ok(r("api/voice/send", "docs", false, false, "") == "Sent to docs" && r("api/voice/send", "docs", true, false, "").hasPrefix("Queued for docs"), "queued isn't sent")
            ok(r("api/voice/main", "", false, true, "it's about older chats") == "Started the main chat for this: it's about older chats" && r("api/voice/main", "", false, false, "") == "Passed to the main chat", "the main chat, and why")
            // what waits, all of it, the most urgent first
            var q = DeskThread(); q.update(news([card("s", "stuck", since: 1), card("b", since: 2), card("a", "approval", print: "p", since: 9)]), now: 9)
            ok(q.urgent?.card?.sid == "a" && q.waits == "1 permission, 1 question, 1 chat may be stuck", "a permission before a question that waited longer")
            q.update(news([card("b", since: 2)]), now: 10); ok(q.waits == "1 question" && q.urgent?.card?.sid == "b", "one is counted too")
            ok(DeskThread().urgent == nil && DeskThread().waits.isEmpty, "none: nothing")
        }

        // sent once: every try has the same key, and nothing goes again that may have arrived
        do {
            final class Fake { var posts: [String] = [], looks = 0; var fates: [Delivery.Fate?] = []; var fails: [Error] = [] }
            func delivery(_ f: Fake) -> Delivery {
                Delivery(post: { k in f.posts.append(k); if !f.fails.isEmpty { throw f.fails.removeFirst() }; return ["ok": true] },
                         look: { _ in f.looks += 1; guard let x = f.fates.isEmpty ? nil : f.fates.removeFirst() else { throw URLError(.timedOut) }; return x }, pause: { _ in })
            }
            func opened(_ e: Delivery.End) -> (Delivery.Try, String, Bool)? { if case .open(let t, let w, let a) = e { return (t, w, a) }; return nil }
            func answered(_ e: Delivery.End) -> Bool { if case .answered(let r) = e { return r["ok"] as? Bool == true }; return false }
            func refused(_ e: Delivery.End) -> Bool { if case .refused = e { return true }; return false }
            var f = Fake(); var e = await delivery(f).send(); ok(answered(e) && f.looks == 0 && f.posts.count == 1, "an answer is an answer")
            f = Fake(); f.fails = [URLError(.timedOut)]; f.fates = [.working, .done(["ok": true])]; e = await delivery(f).send(); ok(answered(e) && f.posts.count == 1, "only the answer was lost: found out by itself, nothing sent twice")
            f = Fake(); f.fails = [URLError(.networkConnectionLost)]; e = await delivery(f).send()
            let lost = opened(e); ok(lost?.2 == true && f.posts.count == 1 && f.looks == 3, "nobody answers: it says so, and can be tried again")
            f.fates = [.unknown]; e = await delivery(f).send(lost!.0); ok(answered(e) && f.posts.count == 2 && f.posts[0] == f.posts[1], "tried again: with the same key")
            f.fates = [.done(["ok": true])]; e = await delivery(f).send(lost!.0); ok(answered(e) && f.posts.count == 2, "it had arrived after all: not posted again")
            for x in [Delivery.Fate.cut, .expired] { f.fates = [x]; let o = opened(await delivery(f).send(lost!.0)); ok(o?.2 == false && f.posts.count == 2 && o?.1.contains("may have arrived") == true, "it may have arrived: never sent again by itself") }
            f.fates = [nil]; ok(opened(await delivery(f).send(lost!.0))?.2 == true && f.posts.count == 2, "a server that can't say: nothing is posted")
            f.fates = [.working]; ok(opened(await delivery(f).send(lost!.0))?.2 == true && f.posts.count == 2, "still at it: waited for")
            f = Fake(); f.fails = [URLError(.cannotConnectToHost)]; ok(refused(await delivery(f).send()) && f.looks == 0, "no server at all: surely not sent")
            f = Fake(); f.fails = [NSError(domain: "Hailback", code: 403)]; ok(refused(await delivery(f).send()), "turned away: not sent")
            f = Fake(); f.fails = [NSError(domain: "Hailback", code: 500)]; f.fates = [.cut]; ok(opened(await delivery(f).send())?.2 == false, "it broke on the way: may have arrived")
            ok(Delivery.fate(["state": "huh"]) == nil && Delivery.fate([:]) == nil, "an answer it doesn't know isn't a yes")
        }

        // heard twice: Whisper's words, unless they can't be the same sentence
        let hv = HeardTwice.better
        ok(hv("ask the hell back chat about netify", "Ask the Hailback chat about Netlify.") == "Ask the Hailback chat about Netlify.", "Whisper's words are used")
        ok(hv("yes", "Yes, thank you for watching.") == "yes" && !HeardTwice.worthIt("stop it") && hv("send it to docs", nil) == "send it to docs", "not for one or two words, nor without an answer")
        ok(hv("fix the header now", "Thank you.") == "fix the header now" && hv("open the shop", "Open the shop and then tell me everything about all of the others too") == "open the shop", "nor when it's much shorter or longer")
        ok(hv("no don't send that one", "Now do send that one.") == "no don't send that one", "a no that was heard is never lost")
        for (l, w) in [("end all of them except the docs chat", "End all of them and the docs chat."), ("deploy it but only after the tests", "Deploy it after the tests."), ("no do not send it now", "No, do send it now."),
                       ("dont delete the old folder", "Delete the old folder."), ("the shop chat can proceed", "Approve the shop chat, yes.")] { ok(hv(l, w) == l, "kept as heard: \(l)") }
        ok(hv("don't send it to netify", "Do not send it to Netlify.") == "Do not send it to Netlify." && hv("i can't open the hell back app", "I cannot open the Hailback app.") == "I cannot open the Hailback app.", "another spelling of the same no is fine")

        // what happens with what Hailback made of your words
        func nx(_ confirm: String = "", trust: Bool = true, wait: Double? = 0, path: String = "api/voice/send", sid: String = "b") -> DeskThread.Next { t2.next(confirm: confirm, trust: trust, wait: wait, say: "Sending.", text: "", path: path, sid: sid) }
        ok(nx() == .now && nx(wait: nil) == .now && nx(wait: 1.5) == .soon(3) && nx(wait: 14) == .soon(5), "clear: at once; a guess: a few seconds to stop it")
        ok(nx("Send it to b? It pays.") == .ask("Send it to b? It pays.") && nx(trust: false) == .ask("Sending. Go ahead?"), "real doubt asks, and so does everything without voice_trust")
        ok({ if case .refuse = nx(path: "api/voice/answer", sid: "zz") { return true }; return false }(), "never a permission you can't see")
        var pr = DeskThread(); let rq = DeskCard(sid: "p", title: "p", view: "v", print: "p1", kind: "approval", say: "", ask: "", yes: "", summary: "ready", since: 0, request: .init(text: "ls", whole: true, choices: []))
        pr.update(news([rq]), now: 1)
        func px(_ print: String, _ wait: Double) -> DeskThread.Next { pr.next(confirm: "", trust: true, wait: wait, say: "Allowing.", text: "", path: "api/voice/answer", sid: "p", print: print) }
        ok(px("p1", 12) == .soon(12), "a permission in view goes ahead, with all the time to stop it")
        ok({ if case .refuse = px("p2", 12) { return true }; return false }() && !pr.shows("p", "") && !pr.shows("p", "p2"), "not another request of the same chat")

        for (t, w) in [("yes", true), ("Yes pls", true), ("go ahead.", true), ("OK", true), ("no", false), ("Don’t", false)] as [(String, Bool)] { ok(DeskThread.yesNo(t) == w, "\(t) is \(w)") }
        for t in ["yes but check it first", "yes?", "okay what does it do", "", "not yet", "yes no", "approve everything", "now"] { ok(DeskThread.yesNo(t) == nil, "\(t) isn't a plain yes or no") }
        let c = [DeskChoice(label: "Swift Charts"), DeskChoice(label: "DGCharts (older)"), DeskChoice(label: "Swift Charts Pro")]
        ok(DeskThread.choice("2", in: c) == 1 && DeskThread.choice("swift charts", in: c) == 0 && DeskThread.choice("dgcharts", in: c) == 1, "a choice by number, name or start")
        ok(DeskThread.choice("4", in: c) == nil && DeskThread.choice("swift", in: c) == nil && DeskThread.choice("the blue one", in: c) == nil, "not a guess")
        let chats = [DeskChat(sid: "1", title: "Docs site", view: ""), DeskChat(sid: "2", title: "API server", view: ""), DeskChat(sid: "3", title: "Docs archive", view: "")]
        let a = DeskThread.addressed("API: run the tests: all", chats)
        ok(a?.sid == "2" && a?.text == "run the tests: all", "a chat named first")
        ok(DeskThread.addressed("docs site: go", chats)?.sid == "1", "its whole name")
        for t in ["docs: go", "note: go", "ap: go", "API:", "run the api: now", "just go"] { ok(DeskThread.addressed(t, chats) == nil, "\(t) names no single chat") }
        let links = DeskText.marks("[a](https://example.com) [b](file:///etc/hosts) [c](x-app://run) [d](HTTP://example.com) [e](/etc/hosts) **f**")
        ok(links.runs.compactMap { $0.link?.absoluteString } == ["https://example.com", "HTTP://example.com"] && String(links.characters) == "a b c d e f", "only web links can be clicked")
        func ask(_ r: DeskRequest) -> DeskThread.Entry { entry(DeskCard(sid: "s", title: "Shop", view: "", print: "", kind: "approval", say: "", ask: "", yes: "", summary: "none", since: 0, request: r)) }
        let rm = DeskThread.aloud(ask(DeskRequest(text: "rm secret", whole: true, choices: [])))
        ok(rm == "A permission is needed. It's on the screen. Say approve, or no.", "neither a command nor the chat's name is read aloud")
        ok(DeskThread.aloud(ask(DeskRequest(text: "ls", whole: false, choices: []))).contains("Open the chat"), "one that isn't whole asks for no yes")
        func sum(_ say: String, _ how: String) -> DeskCard { DeskCard(sid: "s", title: "s", view: "v", print: "", kind: "result", say: say, ask: "", yes: "", summary: how, since: 0, request: nil) }
        ok(sum("It's installed.\nCall Sam.", "ready").points == ["It's installed.", "Call Sam."] && sum("Its own\nwords", "none").points == ["Its own\nwords"], "a summary shows as points, a chat's own words as they are")
        ok(DeskThread.aloud(ask(DeskRequest(text: "Which **colour**?", whole: true, choices: [DeskChoice(label: "Blue"), DeskChoice(label: "Red")]))) == "Which colour? Blue, Red.", "choices are read")
        let a1 = entry(card("a")), f1 = entry(card("a"), finished: true)
        ok(DeskThread.own("Later.", a1) == .later && DeskThread.own("got it", f1) == .gotIt, "said to the Desk itself")
        ok(DeskThread.own("okay", a1) == nil && DeskThread.own("next add tests", a1) == nil && DeskThread.own("later", nil) == nil, "said to a chat")
        let j = #"{"cards":[{"sid":"a","title":"t","view":"v","print":"p","since":1.5,"kind":"approval","say":"","ask":"","yes":"","summary":"none","request":{"text":"ls","whole":true,"note":"","choices":[{"label":"Yes","about":"","index":0}]}}],"finished":[],"working":[{"sid":"w","title":"x","view":"y"}],"chats":[]}"#
        ok((try? JSONDecoder().decode(DeskNews.self, from: Data(j.utf8)))?.cards.first?.request?.choices.first?.index == 0, "reads the server's answer")
        let pick = ask(DeskRequest(text: "Which colour?", whole: true, choices: [DeskChoice(label: "Blue"), DeskChoice(label: "Red")]))
        ok(DeskThread.answers("yes", a1) && DeskThread.answers("blue", pick) && DeskThread.answers("2", pick), "a plain answer is for the card")
        ok(!DeskThread.answers("yes but check it first", a1) && !DeskThread.answers("tell docs to add tests", a1) && !DeskThread.answers("yes", pick)
           && !DeskThread.answers("yes", f1) && !DeskThread.answers("yes", nil), "for anything else Hailback decides")
        let z = DeskSize(), at = CGSize(width: 480, height: 320)
        ok(z.window(room: 2000, tallest: 900) == DeskSize.usual, "size: automatic until you drag it")
        ok(DeskSize.dragged(z, from: at, by: CGSize(width: 120, height: 0), room: 2000, tallest: 900) == DeskSize(width: 600, height: 0), "an edge changes only its own side")
        ok(DeskSize.dragged(z, from: at, by: CGSize(width: -900, height: 5000), room: 2000, tallest: 900) == DeskSize(width: 380, height: 900), "never too small, never past the screen")
        ok(DeskSize(width: 900, height: 800).window(room: 500, tallest: 600) == CGSize(width: 500, height: 600), "a smaller screen gets a smaller card")
        let screen = CGRect(x: 0, y: 0, width: 1400, height: 900)
        let low = DeskSpot(CGRect(x: 100, y: -50, width: 464, height: 300), in: screen), far = DeskSpot(CGRect(x: 1300, y: 700, width: 464, height: 300), in: screen)
        ok(low.at == CGPoint(x: 100, y: 8) && low.corner == .bottomLeading && low.origin(DeskSize.usual) == CGPoint(x: 92, y: 0), "moved: kept on the screen, grows up from the bottom")
        ok(far.at == CGPoint(x: 1392, y: 892) && far.corner == .topTrailing && DeskSpot(saved: far.saved) == far && DeskSpot(saved: [1]) == nil, "moved: grows away from the corner, and is remembered")
        // one at a time: a yes is only ever for the card on the screen
        var f = DeskThread(); f.focused = true
        f.update(news([card("q1", since: 5), card("q2", since: 9)]), now: 10)
        func top(_ t: DeskThread) -> String { t.entry(t.front)?.card?.sid ?? "-" }
        ok(top(f) == "q1" && f.only?.card?.sid == "q1" && f.about(11)?.card?.sid == "q1", "the one that waits longest is in front, and it's what you talk about")
        let both = Set(f.waiting.map(\.id)), one1 = f.front!
        ok(f.route("yes", to: nil, meant: both, replied: nil, asking: nil) == .entry(f.entry(one1)!), "two wait, one is on the screen: yes is for that one")
        ok(refused(f.route("yes", to: nil, meant: both.subtracting([one1]), replied: nil, asking: nil)), "it took another's place while you typed: nothing is sent")
        f.update(news([card("ok", "approval", print: "p", since: 11), card("q1", since: 5), card("q2", since: 9)]), now: 20)
        ok(top(f) == "q1" && f.queue.map { $0.card!.sid } == ["ok", "q1", "q2"], "a more urgent one doesn't take its place under your pointer")
        ok(refused(f.route("yes", to: "ok", meant: Set(f.waiting.map(\.id)), replied: nil, asking: nil)) && !f.shows("ok", "p"), "a permission you can't see can't be given")
        f.step(-1, now: 30); ok(top(f) == "ok" && !f.ready(30.3) && f.ready(31), "looking at another: its buttons wait a moment")
        f.putOff(now: 40); ok(top(f) == "q1" && f.aside == 1 && f.waiting.count == 3, "later: the next one comes, and it still waits")
        f.done(f.front!, "You said yes", now: 50); ok(top(f) == "q2" && !f.ready(50.2), "answered: the next one")
        f.putOff(now: 60); ok(f.front == nil && f.only == nil && f.aside == 2 && f.about(61) == nil, "all put off: a yes is for nobody")
        f.bringBack(now: 70); ok(top(f) == "ok", "and back")
        let hb = f.add(.hailback("Two are working."), now: 80); f.say(hb)
        ok(f.cover?.id == hb && f.only == nil && f.about(90) == nil, "Hailback's answer is in front of the card: a yes isn't for the card behind it")
        f.add(.me("and now?", to: ""), now: 91); ok(f.cover == nil, "your next words close it")
        let cf = f.add(.confirm("Shall I?"), now: 92); ok(f.cover?.id == cf && f.route("yes", to: nil, meant: [cf], replied: nil, asking: cf) == .confirm(true), "a question back is what your yes answers")

        // Yes and No on a summary: only when nothing else could be the answer, and the question goes along
        func asks(_ a: String, kind: String = "question", summary: String = "ready") -> DeskCard { DeskCard(sid: "s", title: "s", view: "v", print: "", kind: kind, say: "", ask: a, yes: "", summary: summary, since: 0, request: nil) }
        ok(asks("Move the site to the new server and publish it?").plain && asks("Rebuild the index now?").reply(true) == "Yes, go ahead. (My answer to: “Rebuild the index now?”)", "a plain question has a Yes that says what it's for")
        ok(!asks("Netlify or Vercel?").plain && !asks("Which day?").plain && !asks("Publish it? And delete the old one?").plain && !asks("At the Mac: log in").plain && !asks("Go?", summary: "failed").plain && !asks("Go?", kind: "result").plain, "a choice, an open question, two at once or no summary: no Yes")

        ok(!asks("Delete the **old** one?").plain && !asks("Send it\u{202E} now?").plain && !asks("Send it\u{200B} now?").plain, "nor when what you'd read isn't exactly what would be sent")
        // a permission behind Hailback's answer
        var hid = DeskThread(); hid.focused = true
        let perm = DeskCard(sid: "p", title: "p", view: "v", print: "p1", kind: "approval", say: "", ask: "", yes: "", summary: "none", since: 1, request: DeskRequest(text: "rm x", whole: true, choices: []))
        hid.update(news([perm]), now: 10); let pid = hid.front!
        ok(hid.shows("p", "p1") && hid.route("yes", to: "p", meant: [pid], replied: nil, asking: nil) == .entry(hid.entry(pid)!), "a permission you see can be given")
        let over = hid.add(.hailback("Two are working."), now: 11); hid.say(over, now: 11)
        ok(!hid.shows("p", "p1") && refused(hid.route("yes", to: "p", meant: [pid], replied: nil, asking: nil)), "not while an answer is in front of it, also when you named the chat")
        hid.say(nil, now: 20); ok(hid.shows("p", "p1") && !hid.ready(20.3) && hid.ready(21), "seen again: its buttons wait a moment")
        let lost = hid.add(.me("hi", to: "z"), sent: .unsure("?", again: true), now: 30); ok(!hid.shows("p", "p1"), "nor behind words nobody knows the fate of")
        hid.sent(lost, .failed("closed"), now: 40); ok(hid.shows("p", "p1") && !hid.ready(40.3), "and it waits a moment after those too")
        hid.add(.confirm("Shall I?"), now: 50); ok(hid.shows("p", "p1"), "a question back leaves the card in view")

        ok(!asks("Send it\u{FE0F} now?").plain && !asks("Send it\u{3164} now?").plain && !asks("Send it\u{2800} now?").plain && !asks("Send it\u{E0041} now?").plain && asks("Send the café page, 2 of 3?").plain, "no character you can't see")
        ok(DeskThread.mayPress("api/key", "p", "p1", card: perm) && !DeskThread.mayPress("api/key", "p", "p2", card: perm) && !DeskThread.mayPress("api/voice/answer", "other", "p1", card: perm), "Hailback presses only for the very card you saw")
        ok(!DeskThread.mayPress("api/screen-choose", "p", "p1", card: nil) && DeskThread.mayPress("api/voice/send", "x", "", card: nil), "never when another card took its place while you typed; a message still goes")

        // what came of an answer: followed until you've seen it, and never more certain than is known
        func busy(_ sid: String, _ d: String = "") -> DeskChat { DeskChat(sid: sid, title: sid, view: "v", busy: true, doing: d, since: 101) }
        let idle = DeskChat(sid: "w", title: "w", view: "v")
        var fo = DeskThread(); fo.focused = true
        fo.update(DeskNews(cards: [card("w", since: 50)], chats: [idle]), now: 60)
        fo.done(fo.front!, "You said yes", now: 100); fo.track(sid: "w", tty: nil, title: "w", words: "Yes", at: 100)
        func st(_ n: Double) -> DeskThread.Step { fo.step(fo.follows[0], now: n) }
        ok(st(101) == .sent, "just sent")
        fo.update(DeskNews(cards: [card("w", since: 50)], chats: [idle]), now: 102); ok(st(102) == .sent, "the server's list is still from before: it doesn't ask again")
        fo.update(DeskNews(working: [busy("w", "Run the tests")], chats: [idle]), now: 103); ok(st(103) == .working("Run the tests", 101), "it works, and on what")
        fo.update(DeskNews(chats: [idle]), now: 110); ok(st(110) == .sent && st(121) == .quiet, "not working and no answer: that's what is said, not that it's done")
        fo.update(news([], [card("w", "result", since: 40, say: "Old.")]), now: 111); ok(fo.outcome(fo.follows[0]) == nil, "an answer from before yours isn't its outcome")
        fo.update(news([card("x", since: 1)], [card("w", "result", since: 120, summary: "making")]), now: 121)
        ok(st(121) == .ended(.answered) && fo.reading == nil && fo.follows[0].said.isEmpty, "answered; another chat still waits, so that one stays in front")
        fo.update(news([card("x", since: 1)], [card("w", "result", since: 120, say: "All\nbuilt.")]), now: 122); ok(fo.follows[0].said == ["All", "built."], "and what it said")
        let was = fo.front!, out = fo.outcome(fo.follows[0])!.id; fo.read(out, now: 130)
        ok(fo.reading?.id == out && fo.only == nil && fo.about(140)?.id == out && fo.facing == out, "you look at it: a yes isn't for the card behind it")
        fo.read(nil, now: 150); ok(fo.front == was && !fo.ready(150.3), "back: its buttons wait a moment")
        fo.done(was, "You said yes", now: 160); ok(fo.reading?.id == out, "nothing waits any more: the outcome is what you see")
        var re = DeskThread(finished: [card("w", "result", since: 120, say: "All")], opened: 200, from: fo); re.update(news([], [card("w", "result", since: 120, say: "All")]), now: 201)
        ok(re.follows.count == 1 && re.reading != nil, "opened again: still there until you've seen it")
        let seenIt = re.reading!.id; re.drop("w", now: 210); ok(re.follows.isEmpty && re.reading == nil && re.closed == [seenIt], "seen: gone, also from what finished")
        fo.update(DeskNews(cards: [card("w", view: "v2", since: 170)], chats: [idle]), now: 171); ok({ if case .asks = st(171) { return true }; return false }(), "it asks something new")
        fo.track(sid: "w", tty: nil, title: "w", words: "No", at: 180); ok(fo.follows.count == 1 && fo.follows[0].words == "No", "one line for each chat: your last words")
        fo.track(sid: nil, tty: "t1", title: "New chat", words: "build it", at: 190); fo.began("t1", sid: "n", title: "Builder"); ok(fo.follows.last?.sid == "n" && fo.step(fo.follows.last!, now: 230) == .ended(.gone), "a new chat gets its name; closed: nobody knows what came of it")
        fo.update(DeskNews(chats: [idle], queued: ["w": 1]), now: 231); ok(fo.step(fo.follows[0], now: 231) == .queued, "queued")

        // an outcome never hides a question back
        var hc = DeskThread(); hc.focused = true
        hc.update(news([], [card("d", "result", since: 5, say: "Done")]), now: 6); let fin = hc.entries.last!.id
        let sure = hc.add(.confirm("Shall I send it?"), now: 10); hc.read(fin, now: 11); hc.list(true, now: 11)
        ok(hc.cover?.id == sure && hc.open == nil && !hc.listing, "with a question back open, neither an outcome nor the list comes in front of it")
        var hd = DeskThread(); hd.focused = true; hd.update(news([], [card("d", "result", since: 5, say: "Done")]), now: 6); hd.read(hd.entries.last!.id, now: 7)
        let sure2 = hd.add(.confirm("Shall I?"), now: 10); ok(hd.cover?.id == sure2 && hd.reading == nil, "one that comes later shows above it")
        // all chats in a list
        var li = DeskThread(); li.focused = true
        li.update(DeskNews(cards: [perm, card("q", since: 5), card("z", since: 2)], finished: [card("f", "result", since: 90, say: "Built.")], working: [DeskChat(sid: "w", title: "w", view: "v", doing: "Tests", since: 50)],
                           chats: ["q", "z", "f", "w", "i"].map { DeskChat(sid: $0, title: $0, view: "v", busy: $0 == "w", since: 95) }), now: 100)
        li.putOff(li.waiting.first { $0.card?.sid == "z" }!.id, now: 100)
        func order(_ o: DeskThread.Order) -> String { DeskThread.sorted(li.rows, by: o).map(\.sid).joined() }
        ok(li.rows.count == 6 && li.rows.first { $0.sid == "z" }?.place == .later && li.rows.first { $0.sid == "i" }?.place == .idle, "each chat once, also what you put aside and the idle ones")
        ok(order(.urgent) == "pqzwfi" && order(.longest) == "pzqwfi" && order(.latest) == "ifwqzp" && order(.name) == "fipqwz", "sorted: \(order(.urgent)) \(order(.longest)) \(order(.latest)) \(order(.name))")
        let f0 = li.front!; li.list(true, now: 101)
        ok(li.only == nil && li.about(102) == nil && li.facing == nil && !li.shows("p", "p1") && refused(li.route("yes", to: "p", meant: [f0], replied: nil, asking: nil)), "a yes in the list is for none of them")
        li.list(false, now: 110); ok(li.front == f0 && !li.ready(110.3) && li.ready(111), "closed: the same card, its buttons wait a moment")
        li.list(true, now: 120); li.add(.me("hello"  , to: ""), now: 121); ok(!li.listing, "you say something: you see what comes of it")

        // read out once
        var rd = DeskThread(); rd.focused = true
        rd.update(news([card("a1", since: 1, say: "One."), card("a2", since: 2, say: "Two.")]), now: 10)
        ok(rd.toRead(talking: false)?.card?.sid == "a1" && rd.greeting == nil, "something new: it's read, no count")
        rd.wasRead(rd.front!); ok(rd.toRead(talking: false) == nil, "the one behind it isn't, until it's in front")
        rd.putOff(now: 20); ok(rd.toRead(talking: false)?.card?.sid == "a2", "then it is")
        var back = DeskThread(from: rd); back.update(news([card("a1", since: 1), card("a2", since: 2)]), now: 30); back.knew(after: 0) { _ in true }
        ok(back.toRead(talking: false) == nil && back.greeting == "Two chats are waiting for you.", "opened again: only how many")
        back.sayFront(); ok(back.toRead(talking: true)?.card?.sid == "a1", "a live conversation begins with the card on the screen")
        rd.wasRead(rd.front!); rd.update(news([card("a1", since: 1), card("a2", since: 2)], [card("z", "result", since: 40, say: "Built.")]), now: 41); ok(rd.toRead(talking: false)?.card?.sid == "z", "what finishes is read as well")

        print(failed == 0 ? "desk: ok" : "desk: \(failed) failed"); exit(failed == 0 ? 0 : 1)
    }
}
