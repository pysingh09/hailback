// Checks DeskModel.swift: which card is in front of you, that it stays there, and what typed words mean.
import Foundation

@main struct Check {
    static func main() {
        var failed = 0
        func ok(_ c: Bool, _ what: String) { if !c { failed += 1; print("FAIL \(what)") } }
        func card(_ sid: String, _ kind: String = "question", view: String = "v", print: String = "") -> DeskCard {
            DeskCard(sid: sid, title: sid, view: view, print: print, kind: kind, say: "", ask: "", yes: "", summary: "ready", since: 0, request: nil)
        }
        func news(_ c: [DeskCard], _ f: [DeskCard] = []) -> DeskNews { DeskNews(cards: c, finished: f) }

        var q = DeskQueue()
        q.update(news([]), now: 0); ok(q.item == nil && q.next == nil, "nothing needs you")
        q.update(news([card("b")], [card("e", "result")]), now: 1)
        ok(q.key == "b" && q.next?.key == "finished", "the first card, and what is next")
        ok(!q.ready(1.3) && q.ready(1.7), "its buttons wait a moment")
        q.update(news([card("a", "approval"), card("b")], [card("e", "result")]), now: 2)
        ok(q.key == "b" && q.next?.key == "a" && q.ready(2), "a more urgent one waits in Next")
        q.update(news([card("a", "approval"), card("b", view: "v2")]), now: 3)
        ok(q.key == "b" && q.movedOn && !q.ready(3.1), "the same chat asks something else: shown, and the buttons wait again")
        q.update(news([card("a", "approval")]), now: 4)
        ok(q.key == "a" && !q.movedOn && !q.ready(4.2), "answered somewhere else: the next one, and a click meant for the old one does nothing")
        q.update(news([card("a", "approval"), card("b")]), now: 5)
        q.putOff(now: 6); ok(q.key == "b" && q.items.map(\.key) == ["b", "a"], "later: to the back")
        q.putOff(now: 7); ok(q.key == "a", "both put off: the first comes round again")
        q.putOff(now: 8); q.update(news([card("a", "approval", print: "new"), card("b")]), now: 9)
        ok(q.key == "b" && q.next?.key == "a" && q.items.map(\.key) == ["a", "b"], "a put-off chat that asks something new comes forward")
        q.done(q.item!, now: 10); ok(q.key == "a" && q.items.count == 1, "answered: gone at once")
        q.update(news([card("a", "approval", print: "new"), card("b")]), now: 11); ok(q.items.count == 1, "and stays gone while the server's list is old")
        q.update(news([card("a", "approval", print: "new"), card("b", view: "v3")]), now: 12); ok(q.items.count == 2 && q.key == "a", "until it asks something new")
        q.update(news([], [card("e", "result")]), now: 13); q.update(news([], [card("e", "result"), card("f", "result")]), now: 14)
        ok(q.key == "finished" && !q.movedOn && q.ready(14), "one more finished chat joins the list")

        for (t, w) in [("yes", true), ("Yes pls", true), ("go ahead.", true), ("OK", true), ("no", false), ("Don’t", false)] as [(String, Bool)] { ok(DeskQueue.yesNo(t) == w, "\(t) is \(w)") }
        for t in ["yes but check it first", "yes?", "okay what does it do", "", "not yet", "yes no", "approve everything", "now"] { ok(DeskQueue.yesNo(t) == nil, "\(t) isn't a plain yes or no") }
        let c = [DeskChoice(label: "Swift Charts"), DeskChoice(label: "DGCharts (older)"), DeskChoice(label: "Swift Charts Pro")]
        ok(DeskQueue.choice("2", in: c) == 1 && DeskQueue.choice("swift charts", in: c) == 0 && DeskQueue.choice("dgcharts", in: c) == 1, "a choice by number, name or start")
        ok(DeskQueue.choice("4", in: c) == nil && DeskQueue.choice("swift", in: c) == nil && DeskQueue.choice("the blue one", in: c) == nil, "not a guess")
        let chats = [DeskChat(sid: "1", title: "Docs site", view: ""), DeskChat(sid: "2", title: "API server", view: ""), DeskChat(sid: "3", title: "Docs archive", view: "")]
        let a = DeskQueue.addressed("API: run the tests: all", chats)
        ok(a?.sid == "2" && a?.text == "run the tests: all", "a chat named first")
        ok(DeskQueue.addressed("docs site: go", chats)?.sid == "1", "its whole name")
        for t in ["docs: go", "note: go", "ap: go", "API:", "run the api: now", "just go"] { ok(DeskQueue.addressed(t, chats) == nil, "\(t) names no single chat") }
        let links = DeskText.marks("[a](https://example.com) [b](file:///etc/hosts) [c](x-app://run) [d](HTTP://example.com) [e](/etc/hosts) **f**")
        ok(links.runs.compactMap { $0.link?.absoluteString } == ["https://example.com", "HTTP://example.com"] && String(links.characters) == "a b c d e f", "only web links can be clicked")
        func ask(_ r: DeskRequest) -> DeskQueue.Item { .card(DeskCard(sid: "s", title: "Shop", view: "", print: "", kind: "approval", say: "", ask: "", yes: "", summary: "none", since: 0, request: r)) }
        ok(DeskQueue.aloud(ask(DeskRequest(text: "rm secret", whole: true, choices: []))) == "Shop needs your permission. It's on the card. Say approve, or no.", "a command isn't read aloud")
        ok(DeskQueue.aloud(ask(DeskRequest(text: "ls", whole: false, choices: []))).contains("Open the chat"), "one that isn't whole asks for no yes")
        ok(DeskQueue.aloud(ask(DeskRequest(text: "Which **colour**?", whole: true, choices: [DeskChoice(label: "Blue"), DeskChoice(label: "Red")]))) == "Shop asks: Which colour? Blue, Red.", "choices are read")
        ok(DeskQueue.aloud(nil) == "Nothing needs you." && DeskQueue.aloud(.finished([card("a"), card("b")])) == "2 chats finished: a, b.", "nothing, or several")
        ok(DeskQueue.own("Later.", .card(card("a"))) == .later && DeskQueue.own("got it", .finished([card("a")])) == .gotIt, "said to the Desk itself")
        ok(DeskQueue.own("okay", .card(card("a"))) == nil && DeskQueue.own("next add tests", .card(card("a"))) == nil && DeskQueue.own("later", nil) == nil, "said to a chat")
        let j = #"{"cards":[{"sid":"a","title":"t","view":"v","print":"p","since":1.5,"kind":"approval","say":"","ask":"","yes":"","summary":"none","request":{"text":"ls","whole":true,"note":"","choices":[{"label":"Yes","about":"","index":0}]}}],"finished":[],"working":[{"sid":"w","title":"x","view":"y"}],"chats":[]}"#
        ok((try? JSONDecoder().decode(DeskNews.self, from: Data(j.utf8)))?.cards.first?.request?.choices.first?.index == 0, "reads the server's answer")
        let pick = ask(DeskRequest(text: "Which colour?", whole: true, choices: [DeskChoice(label: "Blue"), DeskChoice(label: "Red")]))
        ok(DeskQueue.answers("yes", .card(card("a"))) && DeskQueue.answers("blue", pick) && DeskQueue.answers("2", pick), "a plain answer is for the card")
        ok(!DeskQueue.answers("yes but check it first", .card(card("a"))) && !DeskQueue.answers("tell docs to add tests", .card(card("a"))) && !DeskQueue.answers("yes", pick)
           && !DeskQueue.answers("yes", .finished([card("a")])) && !DeskQueue.answers("yes", nil), "for anything else Hailback decides")
        let z = DeskSize(), at = CGSize(width: 480, height: 320)
        ok(z.window(room: 2000, tallest: 900) == DeskSize.usual, "size: automatic until you drag it")
        ok(DeskSize.dragged(z, from: at, by: CGSize(width: 120, height: 0), room: 2000, tallest: 900) == DeskSize(width: 600, height: 0), "an edge changes only its own side")
        ok(DeskSize.dragged(z, from: at, by: CGSize(width: -900, height: 5000), room: 2000, tallest: 900) == DeskSize(width: 380, height: 900), "never too small, never past the screen")
        ok(DeskSize(width: 900, height: 800).window(room: 500, tallest: 600) == CGSize(width: 500, height: 600), "a smaller screen gets a smaller card")
        let screen = CGRect(x: 0, y: 0, width: 1400, height: 900)
        let low = DeskSpot(CGRect(x: 100, y: -50, width: 464, height: 300), in: screen), far = DeskSpot(CGRect(x: 1300, y: 700, width: 464, height: 300), in: screen)
        ok(low.at == CGPoint(x: 100, y: 8) && low.corner == .bottomLeading && low.origin(DeskSize.usual) == CGPoint(x: 92, y: 0), "moved: kept on the screen, grows up from the bottom")
        ok(far.at == CGPoint(x: 1392, y: 892) && far.corner == .topTrailing && DeskSpot(saved: far.saved) == far && DeskSpot(saved: [1]) == nil, "moved: grows away from the corner, and is remembered")
        print(failed == 0 ? "desk queue: ok" : "desk queue: \(failed) failed"); exit(failed == 0 ? 0 : 1)
    }
}
