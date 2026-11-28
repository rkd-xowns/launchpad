// 앱 아이콘 1024px PNG를 그림. 사용: swift make-icon.swift out.png
import AppKit

let s: CGFloat = 1024
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(calibratedRed: r/255, green: g/255, blue: b/255, alpha: 1) }

let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { r in
    let rect = r.insetBy(dx: 100, dy: 100)
    let path = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
    // 바탕: 짙은 남색 → 보라
    NSGradient(starting: c(58, 52, 140), ending: c(20, 24, 62))!.draw(in: path, angle: -90)

    // 3×3 칸, 칸마다 다른 색(위 밝은색 → 아래 진한색)
    let colors: [(NSColor, NSColor)] = [
        (c(255, 122, 122), c(235, 64, 96)),   (c(255, 184, 92), c(245, 128, 40)),  (c(255, 226, 110), c(242, 186, 30)),
        (c(140, 230, 140), c(52, 186, 96)),   (c(100, 214, 240), c(30, 150, 220)), (c(120, 160, 255), c(70, 96, 240)),
        (c(196, 140, 255), c(140, 80, 230)),  (c(255, 140, 214), c(225, 70, 170)), (c(250, 250, 255), c(200, 206, 230)),
    ]
    let tile: CGFloat = 170, gap: CGFloat = 46
    let start = (s - (tile * 3 + gap * 2)) / 2
    for i in 0..<9 {
        let col = CGFloat(i % 3), row = CGFloat(i / 3)
        let tr = NSRect(x: start + col * (tile + gap), y: s - start - tile - row * (tile + gap), width: tile, height: tile)
        let tp = NSBezierPath(roundedRect: tr, xRadius: 44, yRadius: 44)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(0.35)
        sh.shadowOffset = NSSize(width: 0, height: -8)
        sh.shadowBlurRadius = 18
        sh.set()
        colors[i].0.setFill(); tp.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: colors[i].0, ending: colors[i].1)!.draw(in: tp, angle: -90)
    }
    return true
}
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
