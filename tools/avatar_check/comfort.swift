// Checks that the avatar is easy on the eyes: plays every mood and feeling and measures the light it gives off.
// Limits: no spot swings by 10% or more over 3 times a second (WCAG 2.3.1); average light under 5% of a white screen (dark theme only: in the light theme its body is pale, like the window behind it);
// it has calmed down 10 s after a change. `comfort <file.png>` also saves a picture of each one; `-avatarLook 0…3` picks the look.
import AppKit
import MetalKit

@main struct Comfort {
    static let n = 72
    static func picture(_ r: AvatarRenderer, _ n: Int, _ u: [Float], light: Bool = false) -> [UInt8] {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: n, height: n, mipmapped: false)
        d.usage = [.renderTarget]; d.storageMode = .shared
        let tx = r.dev.makeTexture(descriptor: d)!, p = MTLRenderPassDescriptor(), a = p.colorAttachments[0]!
        a.texture = tx; a.loadAction = .clear; a.storeAction = .store
        a.clearColor = light ? MTLClearColor(red: 0.9, green: 0.9, blue: 0.92, alpha: 1) : MTLClearColor(red: 0.13, green: 0.14, blue: 0.18, alpha: 1)
        let cb = r.q.makeCommandBuffer()!; r.encode(p, cb, u); cb.commit(); cb.waitUntilCompleted()
        var b = [UInt8](repeating: 0, count: n * n * 4)
        tx.getBytes(&b, bytesPerRow: n * 4, from: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0)
        return b
    }
    static func main() {
        guard AvatarRenderer.make() != nil else { print("avatar comfort: skipped (no Metal here)"); return }
        let lin = (0...255).map { (i: Int) -> Double in let c = Double(i) / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        var cases = AvatarMood.allCases.map { AvatarState(mood: $0, jobs: $0 == .busy ? 5 : $0 == .idle || $0 == .wait ? 0 : 1) }
        cases += AvatarLook.feelings.keys.sorted().map { AvatarState(mood: .focus, jobs: 3, feeling: $0, strength: 1) }
        let size = 240, cols = 6, rows = (cases.count + cols - 1) / cols
        let sheet = CGContext(data: nil, width: size * cols, height: size * rows, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var bad = 0
        let day = CommandLine.arguments.contains("--day"), file = CommandLine.arguments.dropFirst().first { $0.hasSuffix(".png") }
        print(day ? "light theme" : "dark theme")
        print("mood/feeling      light  swings/s  settled")
        for (k, s) in cases.enumerated() {
            let r = AvatarRenderer.make()!; r.state = s; r.day = day
            var prev = [Double](), ext = [Double](), dir = [Int](repeating: 0, count: n * n), swings = dir, sum = 0.0
            for q in 0..<210 {
                let u = r.step(1 / 15.0)
                if q == 60 {
                    var b = picture(r, size, u, light: day || (k / cols) % 2 == 1)
                    let img = CGContext(data: &b, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
                    sheet.draw(img, in: CGRect(x: (k % cols) * size, y: (rows - 1 - k / cols) * size, width: size, height: size))
                }
                let b = picture(r, n, u)
                let l = (0..<n * n).map { 0.0722 * lin[Int(b[$0 * 4])] + 0.7152 * lin[Int(b[$0 * 4 + 1])] + 0.2126 * lin[Int(b[$0 * 4 + 2])] }
                sum += l.reduce(0, +) / Double(n * n)
                if prev.isEmpty { ext = l } else {
                    for i in 0..<n * n {
                        let e = l[i] - ext[i], d = e > 0 ? 1 : -1
                        if abs(e) >= 0.1 { if d != dir[i] { swings[i] += 1; dir[i] = d }; ext[i] = l[i] } else if e != 0, d == dir[i] { ext[i] = l[i] }
                    }
                }
                prev = l
            }
            let light = sum / 210, flashes = Double(swings.max()!) / 2 / 14, ok = (day || light < 0.05) && flashes <= 3 && r.lively == 0
            if !ok { bad += 1 }
            print("\(ok ? "ok  " : "FAIL") \((s.feeling ?? s.mood.rawValue).padding(toLength: 12, withPad: " ", startingAt: 0))", String(format: "%.3f    %.2f     ", light, flashes), r.lively == 0)
        }
        if let file {
            try! NSBitmapImageRep(cgImage: sheet.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
        }
        print(bad == 0 ? "avatar comfort: ok" : "avatar comfort: \(bad) failed"); exit(bad == 0 ? 0 : 1)
    }
}
