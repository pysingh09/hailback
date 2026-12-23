import CoreGraphics
import Foundation

/// How the avatar keeps out of your way. The pointer passing by: it fades. The pointer staying: it slides to a clear
/// spot close by, and springs back home once you've left. Held (⌥): it stays where it is, solid, so you can grab it.
struct AvatarDodge {
    static let near = 95.0, clear = 150.0, body = 66.0
    var home: CGPoint
    private(set) var pos: CGPoint, target: CGPoint, vel = CGPoint.zero
    private(set) var alpha = 1.0, pop = 1.0
    private var popVel = 0.0, nearFor = 0.0, clearFor = 0.0

    init(home: CGPoint) { self.home = home; pos = home; target = home }
    var moving: Bool { pos != target || abs(popVel) > 0.02 }

    /// You dragged it: this is home now.
    mutating func settle(at p: CGPoint) { home = p; pos = p; target = p; vel = .zero; nearFor = 0; clearFor = 0 }

    /// `area`: the part of the screen it may use. `still`: Reduce Motion is on, so it only fades.
    /// `on`: the switch in Settings; off, it goes home and stays there, solid.
    mutating func step(_ dt: Double, pointer m: CGPoint, held: Bool, area: CGRect, still: Bool, on: Bool = true) {
        if held { target = pos; vel = .zero; nearFor = 0; clearFor = 0 }
        else if still { target = home; pos = home; vel = .zero }
        else if !on { target = home; nearFor = 0; clearFor = 0 }
        else {
            nearFor = Self.dist(m, target) < Self.near ? nearFor + dt : 0
            clearFor = target != home && Self.dist(m, home) > Self.clear ? clearFor + dt : 0
            if nearFor > 0.12 { nearFor = 0; target = spot(from: m, in: area) ?? target }
            else if clearFor > 1 { clearFor = 0; target = home }
        }
        let n = max(1, Int((dt * 120).rounded(.up))), h = dt / Double(n)
        for _ in 0..<n {
            if pos != target {
                vel.x += ((target.x - pos.x) * 100 - vel.x * 15) * h; vel.y += ((target.y - pos.y) * 100 - vel.y * 15) * h
                pos.x += vel.x * h; pos.y += vel.y * h
                if Self.dist(pos, target) < 0.3, hypot(vel.x, vel.y) < 4 { pos = target; vel = .zero }
            }
            let x = max(0, min(1, (Self.dist(m, pos) - 60) / 60)), open = held || !on ? 1 : x * x * (3 - 2 * x)
            alpha += (0.15 + 0.85 * open - alpha) * (1 - exp(-h * 10))
            popVel += (((held ? 1.05 : 0.84 + 0.16 * open) - pop) * 180 - popVel * 14) * h
            pop = still ? 1 : pop + popVel * h
            if still { popVel = 0 }
        }
    }

    /// The best clear place around home: away from the pointer, little travel, all on screen. nil: nowhere, so it stays faded.
    private func spot(from m: CGPoint, in area: CGRect) -> CGPoint? {
        let safe = area.insetBy(dx: Self.body, dy: Self.body), d = max(1, Self.dist(pos, m)), away = CGPoint(x: (pos.x - m.x) / d, y: (pos.y - m.y) / d)
        var best: (CGPoint, Double)?
        for r in [190.0, 260] { for i in 0..<16 {
            let a = Double(i) * .pi / 8, c = CGPoint(x: home.x + r * cos(a), y: home.y + r * sin(a))
            guard safe.contains(c), Self.dist(c, m) >= Self.clear else { continue }
            let go = max(1, Self.dist(c, pos)), cost = go - 120 * ((c.x - pos.x) * away.x + (c.y - pos.y) * away.y) / go
            if best == nil || cost < best!.1 { best = (c, cost) }
        } }
        return best?.0
    }
    static func dist(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }
}
