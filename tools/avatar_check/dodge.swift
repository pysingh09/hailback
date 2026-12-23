// Checks AvatarDodge.swift: out of the way when the pointer stays, only faded when it passes, home afterwards.
import CoreGraphics
import Foundation

@main struct Check {
    static func main() {
        var failed = 0
        func check(_ ok: Bool, _ what: String) { if !ok { failed += 1; print("FAIL \(what)") } }
        let area = CGRect(x: 0, y: 0, width: 1440, height: 870), far = CGPoint(x: 700, y: 20)
        func run(_ d: inout AvatarDodge, _ s: Double, _ m: CGPoint, held: Bool = false, still: Bool = false) {
            for _ in 0..<Int(s * 60) { d.step(1.0 / 60, pointer: m, held: held, area: area, still: still) }
        }
        let homes = [CGPoint(x: 700, y: 450), CGPoint(x: 1324, y: 116), CGPoint(x: 80, y: 80), CGPoint(x: 80, y: 790), CGPoint(x: 1400, y: 840)]
        for h in homes { for (dx, dy) in [(0.0, 0.0), (50, 0), (-50, 0), (0, 50), (0, -50), (60, 60)] {
            var d = AvatarDodge(home: h); let m = CGPoint(x: h.x + dx, y: h.y + dy)
            run(&d, 1.5, m)
            check(AvatarDodge.dist(d.pos, m) >= AvatarDodge.clear, "clear of a pointer at \(m), home \(h): at \(d.pos)")
            check(area.insetBy(dx: 60, dy: 60).contains(d.pos), "stays on screen: \(d.pos)")
            check(d.alpha > 0.95 && !d.moving, "solid and still once clear, home \(h)")
            let p = d.pos; run(&d, 5, m); check(d.pos == p, "doesn't fidget while you work there")
            run(&d, 3, far); if AvatarDodge.dist(far, h) > 300 { check(d.pos == h && d.alpha > 0.99, "back home \(h): \(d.pos)") }
        } }
        var d = AvatarDodge(home: homes[0]), low = 1.0
        for i in 0..<20 { d.step(1.0 / 60, pointer: CGPoint(x: 400 + 30 * i, y: 450), held: false, area: area, still: false); low = min(low, d.alpha) }
        check(d.target == homes[0] && low < 0.8, "a quick pass only fades it: lowest \(low)")
        d = AvatarDodge(home: homes[0]); run(&d, 1.5, homes[0]); let first = d.pos; run(&d, 1.5, first)
        check(AvatarDodge.dist(d.pos, first) >= AvatarDodge.clear, "follow it and it moves again")
        d = AvatarDodge(home: homes[0]); run(&d, 2, homes[0], held: true)
        check(d.pos == homes[0] && d.alpha > 0.95, "held: stays, solid")
        d.settle(at: homes[1]); run(&d, 3, far); check(d.pos == homes[1], "dragged: that's home now")
        d = AvatarDodge(home: homes[0]); run(&d, 2, homes[0], still: true)
        check(d.pos == homes[0] && d.alpha < 0.2 && d.pop == 1, "Reduce Motion: only fades")
        d = AvatarDodge(home: CGPoint(x: 100, y: 100)); for _ in 0..<60 { d.step(1.0 / 60, pointer: d.home, held: false, area: CGRect(x: 0, y: 0, width: 200, height: 200), still: false) }
        check(d.pos == d.home && d.alpha < 0.2, "nowhere to go: stays faded")
        print(failed == 0 ? "avatar dodge: ok" : "avatar dodge: \(failed) failed"); exit(failed == 0 ? 0 : 1)
    }
}
