import SwiftUI

/// The Desk, one thing at a time: the card that needs you now, or what's about your own last words, or that nothing needs you.
/// The rest are only numbers; History has the whole conversation.
struct DeskFocus: View {
    @EnvironmentObject var store: Store
    @ObservedObject var desk: Desk
    @ObservedObject private var speaker = Speaker.shared
    var docked = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let t = desk.thread
        VStack(alignment: .leading, spacing: 14) {
            if let l = desk.line { line(l) }
            if speaker.speakingID == "desk", let e = t.entry(desk.reading), case .finished(let c) = e.what {
                note("speaker.wave.2.fill", "\(c.title) \(c.silent == true ? "stopped" : "answered")", Look.news)
            }
            if let r = t.reading { result(r).id(r.id).transition(.opacity) } else {
            if let c = t.cover { about(c) }
            if let e = t.entry(t.front), showsCard {
                card(e).id(e.id)
                    .transition(still ? .opacity : .asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.97)), removal: .opacity.combined(with: .offset(x: -40)).animation(.easeOut(duration: 0.1))))
            } else if t.cover == nil { clear }
            }
        }
        .animation(still ? nil : .easeOut(duration: 0.22), value: t.front)
        .animation(still ? nil : .easeOut(duration: 0.18), value: t.cover?.id)
        .animation(still ? nil : .easeOut(duration: 0.18), value: t.reading?.id)
    }
    /// A question back about the card, or what's about to be done with it: the card stays in view, without its buttons.
    private var showsCard: Bool {
        switch desk.thread.cover?.what { case nil, .confirm?, .doing?: true; default: false }
    }

    private func card(_ e: DeskThread.Entry) -> some View {
        let behind = min(2, desk.thread.queue.count - 1), c = desk.thread.cover == nil
        return DeskMessage(desk: desk, e: e, inside: true, big: docked ? 22 : 18, live: c)
            .padding(docked ? 28 : 18)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.lifted))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Look.edge))
            .background(alignment: .bottom) {  // the ones that wait behind it
                ForEach(Array(stride(from: behind, to: 0, by: -1)), id: \.self) { i in
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.lifted).overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Look.edge))
                        .frame(height: 60).padding(.horizontal, Double(i) * 14).offset(y: Double(i) * 8).opacity(i == 1 ? 0.75 : 0.45)
                }
            }
            .padding(.bottom, Double(behind) * 8)
    }

    /// What came of something you sent.
    private func result(_ e: DeskThread.Entry) -> some View {
        let f = desk.thread.follow(of: e)
        return VStack(alignment: .leading, spacing: 16) {
            if let f { Text("You said: “\(f.words)”").font(Look.label).foregroundStyle(Look.muted).lineLimit(2) }
            DeskMessage(desk: desk, e: e, inside: true, big: docked ? 22 : 18)
            Button("Got It") { if let f { desk.done(f) } else { desk.close(outcome: e) } }.buttonStyle(DeskButton(main: true, big: true)).disabled(!desk.ready).help("You've seen it. It leaves the Desk; the chat keeps it")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(docked ? 28 : 18)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.lifted))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Look.edge))
    }

    /// About your own words: what you said, and what Hailback says to it.
    private func about(_ e: DeskThread.Entry) -> some View {
        let mine = desk.thread.entries.last { x in if case .me = x.what { return x.id < e.id && e.id - x.id < 4 }; return false }
        var said = ""
        if case .me(let t, _)? = mine?.what { said = t }
        var answer = false
        if case .hailback = e.what { answer = true }
        return VStack(alignment: .leading, spacing: 12) {
            if !said.isEmpty { Text("You: \(said)").font(Look.label).foregroundStyle(Look.muted).lineLimit(2) }
            DeskMessage(desk: desk, e: e, inside: true)
            if answer { Button("Okay") { desk.gotIt() }.buttonStyle(DeskButton(main: true, big: true)) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func line(_ e: DeskThread.Entry) -> some View {
        switch e.what {
        case .note(let t): note("info.circle", t, Look.muted, close: true)
        case .me(let t, _):
            switch e.sent {
            case .going: note("arrow.up.circle", "“\(t)” · \(e.route.isEmpty ? "Sending…" : e.route)", Look.muted)
            case .gone: note("checkmark.circle.fill", "“\(t)”\(e.route.isEmpty ? "" : " · " + e.route)", Look.works)
            case .failed(let why): note("exclamationmark.triangle.fill", why, Look.bad, close: true)
            case .unsure: EmptyView()
            }
        default: EmptyView()
        }
    }
    private func note(_ icon: String, _ t: String, _ colour: Color, close: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(colour)
            Text(t).font(Look.label).lineSpacing(3).foregroundStyle(colour == Look.bad ? Look.bad : Look.prose).lineLimit(close ? 5 : 2).textSelection(.enabled)
            Spacer(minLength: 0)
            if close {
                Button { desk.hush() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Look.muted).frame(width: 24, height: 20).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("Close this").accessibilityLabel("Close this message")
            }
        }.padding(.horizontal, 4).accessibilityElement(children: .contain)
    }

    // MARK: nothing needs you

    private var finished: [DeskThread.Entry] {
        var had = Set<String>()
        return desk.thread.entries.reversed().filter { e in if case .finished(let c) = e.what { return had.insert(c.sid).inserted && desk.thread.follow(of: e) == nil && !desk.thread.closed.contains(e.id) }; return false }
    }
    private var clear: some View {
        let aside = desk.thread.aside, working = desk.thread.news.working.count
        return VStack(spacing: 10) {
            if desk.loaded {
                Image(systemName: aside > 0 ? "clock" : "checkmark").font(.system(size: 20, weight: .semibold)).foregroundStyle(aside > 0 ? Look.muted : Look.works)
                    .frame(width: 52, height: 52).background((aside > 0 ? Look.muted : Look.works).opacity(0.14), in: Circle()).padding(.bottom, 4).accessibilityHidden(true)
                Text(aside > 0 ? "\(aside) for later" : "All clear").font(.system(size: docked ? 26 : 20, weight: .semibold)).foregroundStyle(Look.ink)
                Text(aside > 0 ? "Nothing else needs you." : working == 0 ? "Nothing needs you." : "Nothing needs you. \(working == 1 ? "One chat is" : "\(working) chats are") still working.").font(Look.read).foregroundStyle(Look.muted)
                HStack(spacing: 8) {
                    if aside > 0 { Button("Show \(aside == 1 ? "It" : "Them") Again") { desk.bringBack() }.buttonStyle(DeskButton(main: true, big: true)) }
                    if docked { Button("Back to Chats") { store.leaveDesk() }.buttonStyle(DeskButton(big: true)) }
                }.padding(.top, 8)
                if !finished.isEmpty { news }
            } else { ProgressView().controlSize(.small); Text("One moment…").font(Look.read).foregroundStyle(Look.muted) }
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, docked ? 28 : 16)
    }
    /// What finished while the Desk was open.
    private var news: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Finished").font(Look.caption).foregroundStyle(Look.muted).padding(.bottom, 6)
            ForEach(finished.prefix(4)) { e in
                if let c = e.card {
                    Rectangle().fill(Look.hairline).frame(height: 1)
                    Button { desk.history = true } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Circle().fill(Look.newsDot).frame(width: 7, height: 7)
                            Text(c.title).font(Look.labelStrong).foregroundStyle(Look.ink).lineLimit(1).layoutPriority(1)
                            Text(c.summary == "making" ? "Reading what it said…" : DeskText.marks(c.points.first ?? "")).font(Look.label).foregroundStyle(Look.muted).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Look.muted)
                        }.padding(.vertical, 9).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Read it in History")
                }
            }
        }.padding(.top, 26)
    }
}

/// What the chats do with what you sent them: a line each, until you've seen what came of it.
struct DeskFollows: View {
    @ObservedObject var desk: Desk
    var most = 3
    @State private var all = false
    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in  // "sent" turns into "hasn't started" by itself
            let t = desk.thread
            let rows = t.follows.reversed().filter { f in  // not what is on the page already
                if case .asks(let id) = t.step(f, now: desk.now), id == t.front, t.cover == nil { return false }
                return t.reading == nil || t.outcome(f)?.id != t.reading?.id
            }
            if !rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(rows.prefix(all ? 12 : most).enumerated()), id: \.element.id) { i, f in
                        if i > 0 { Rectangle().fill(Look.hairline).frame(height: 1).padding(.leading, 36) }
                        row(f, t.step(f, now: desk.now))
                    }
                    if rows.count > most {
                        Button(all ? "Show fewer" : "\(rows.count - most) more") { all.toggle() }.buttonStyle(.plain).font(Look.caption).foregroundStyle(Look.muted).padding(.vertical, 6)
                    }
                }.deskBox()
            }
        }
    }
    private func row(_ f: DeskThread.Follow, _ s: DeskThread.Step) -> some View {
        let (what, colour) = words(f, s)
        return HStack(spacing: 0) {
            Button { desk.look(f) } label: {
                HStack(spacing: 10) {
                    icon(s).frame(width: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(f.title).font(Look.labelStrong).foregroundStyle(Look.ink).lineLimit(1)
                            Text("“\(f.words)”").font(Look.caption).foregroundStyle(Look.muted).lineLimit(1).layoutPriority(-1)
                        }
                        Text(verbatim: what).font(Look.label).foregroundStyle(colour).lineLimit(1).help(what)
                    }
                    Spacer(minLength: 6)
                    if case .working(_, let since) = s { WaitClock(since: max(since ?? f.at, f.at)) }
                }.padding(.leading, 12).padding(.vertical, 7).contentShape(Rectangle())
            }.buttonStyle(.plain).help(hint(s)).accessibilityLabel("\(f.title): \(what)").accessibilityHint(hint(s))
            Button { desk.done(f) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Look.muted).frame(width: 30, height: 30).contentShape(Rectangle()) }
                .buttonStyle(.plain).help("Stop following this. The chat goes on").accessibilityLabel("Stop following \(f.title)")
        }
    }
    @ViewBuilder private func icon(_ s: DeskThread.Step) -> some View {
        switch s {
        case .sent, .working: ProgressView().controlSize(.small).scaleEffect(0.8)
        case .queued: mark("clock", Look.muted)
        case .asks: mark("questionmark.bubble.fill", Look.needs)
        case .stuck, .quiet: mark("questionmark.circle", Look.muted)
        case .ended(.answered): mark("text.bubble.fill", Look.news)
        case .ended: mark("stop.circle", Look.muted)
        }
    }
    private func mark(_ i: String, _ c: Color) -> some View { Image(systemName: i).font(.system(size: 12, weight: .semibold)).foregroundStyle(c) }
    private func words(_ f: DeskThread.Follow, _ s: DeskThread.Step) -> (String, Color) {
        switch s {
        case .sent: ("Sent. Waiting for it to start…", Look.prose)
        case .queued: ("Queued: it gets this when it's done with what it's doing", Look.prose)
        case .working(let d, _): (d.isEmpty ? "Working: thinking…" : "Working: \(d)", Look.prose)
        case .asks: ("Asks you something", Look.needs)
        case .stuck: ("Nothing has happened for a while", Look.prose)
        case .ended(.answered): ("Answered" + (f.said.first.map { ": " + String(DeskText.marks($0).characters) } ?? ": reading what it said…"), Look.news)
        case .ended(.stopped): ("Stopped without an answer", Look.prose)
        case .ended(.gone): ("The chat was closed. What came of it isn't known here", Look.prose)
        case .quiet: ("Isn't working, and no answer came in here. Open the chat to check", Look.prose)
        }
    }
    private func hint(_ s: DeskThread.Step) -> String {
        switch s { case .asks, .stuck: "Shows its card"; case .ended(.answered), .ended(.stopped): "Shows what came of it"; default: "Opens the chat" }
    }
}
/// How long it has been working, from the first second: so you see that it moves.
private struct WaitClock: View {
    let since: Double
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let s = max(0, Int(ctx.date.timeIntervalSince1970 - since))
            Text(s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m" : "\(s / 3600)h \(s % 3600 / 60)m").font(Look.caption.monospacedDigit()).foregroundStyle(Look.muted).fixedSize()
        }
    }
}

/// Where you are among what waits, with a way to look at the others without answering.
struct DeskPlace: View {
    @ObservedObject var desk: Desk
    var body: some View {
        let q = desk.thread.queue
        if desk.focusing, q.count > 1, let i = q.firstIndex(where: { $0.id == desk.thread.front }) {
            HStack(spacing: 2) {
                arrow("chevron.left", "The one before", -1)
                Text("\(i + 1) of \(q.count)").font(Look.label.monospacedDigit()).foregroundStyle(Look.muted).fixedSize()
                arrow("chevron.right", "The next one", 1)
            }.accessibilityElement(children: .contain).accessibilityLabel("\(i + 1) of \(q.count) that wait for you")
        }
    }
    private func arrow(_ icon: String, _ what: String, _ by: Int) -> some View {
        Button { desk.step(by) } label: { Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(Look.muted).frame(width: 28, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain).help("\(what). It isn't answered or put off").accessibilityLabel(what)
    }
}

/// The rest of your chats, as numbers.
struct DeskCounts: View {
    @ObservedObject var desk: Desk
    var body: some View {
        let working = desk.thread.news.working
        let done = Set(desk.thread.entries.compactMap { e -> String? in if case .finished(let c) = e.what, !desk.thread.closed.contains(e.id) { return c.sid }; return nil }).count
        HStack(spacing: 12) {
            if !working.isEmpty {
                Menu { ForEach(working, id: \.sid) { c in Button("Open \(c.title)") { desk.openChat(sid: c.sid) } } } label: { count("\(working.count) working", Look.worksDot) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help(working.map(\.title).joined(separator: ", "))
            }
            if done > 0 { Button { desk.history = true } label: { count("\(done) finished", Look.newsDot) }.buttonStyle(.plain).help("What finished since you opened the Desk") }
            if desk.thread.aside > 0, desk.thread.front != nil { Button { desk.bringBack() } label: { count("\(desk.thread.aside) for later", Look.needsDot) }.buttonStyle(.plain).help("Bring them back") }
            Button { desk.history = true } label: { Text("History").contentShape(Rectangle()) }.buttonStyle(.plain).help("Everything said here since you opened the Desk, and your tasks")
        }.fixedSize()
    }
    private func count(_ t: String, _ dot: Color) -> some View { HStack(spacing: 5) { Circle().fill(dot).frame(width: 6, height: 6); Text(t) }.contentShape(Rectangle()) }
}
