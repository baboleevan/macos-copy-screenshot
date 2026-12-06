// 아이콘 시안 렌더러: swift render.swift <A|B|C> <출력.png> [크기]
import AppKit

let args = CommandLine.arguments
let variant = args.count > 1 ? args[1] : "A"
let out = args.count > 2 ? args[2] : "icon-\(variant).png"
let S = CGFloat(args.count > 3 ? Double(args[3])! : 1024)

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.scaleBy(x: S / 1024, y: S / 1024)   // 1024 기준 좌표계 (원점: 좌하단)

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}
func rrect(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil) }
func gradient(_ path: CGPath, _ top: UInt32, _ bottom: UInt32, _ r: CGRect) {
    ctx.saveGState(); ctx.addPath(path); ctx.clip()
    let g = CGGradient(colorsSpace: cs, colors: [rgb(top), rgb(bottom)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.minY), options: [])
    ctx.restoreGState()
}
func fill(_ path: CGPath, _ c: CGColor) { ctx.addPath(path); ctx.setFillColor(c); ctx.fillPath() }
func stroke(_ path: CGPath, _ c: CGColor, _ w: CGFloat, dash: [CGFloat] = []) {
    ctx.saveGState(); ctx.addPath(path); ctx.setStrokeColor(c); ctx.setLineWidth(w)
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    if !dash.isEmpty { ctx.setLineDash(phase: 0, lengths: dash) }
    ctx.strokePath(); ctx.restoreGState()
}
func shadow(_ blur: CGFloat, _ dy: CGFloat, _ a: CGFloat, _ body: () -> Void) {
    ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -dy), blur: blur, color: rgb(0x000000, a)); body(); ctx.restoreGState()
}
/// 뷰파인더 모서리 4개
func corners(_ r: CGRect, len: CGFloat, w: CGFloat, c: CGColor) {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: r.minX, y: r.maxY - len)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX + len, y: r.maxY))
    p.move(to: CGPoint(x: r.maxX - len, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - len))
    p.move(to: CGPoint(x: r.maxX, y: r.minY + len)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX - len, y: r.minY))
    p.move(to: CGPoint(x: r.minX + len, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.minY + len))
    stroke(p, c, w)
}
/// 클립보드 (판 + 집게)
func clipboard(_ r: CGRect, board: CGColor, paper: CGColor, clip: CGColor) {
    let rad = r.width * 0.12
    shadow(30, 14, 0.28) { fill(rrect(r, rad), board) }
    let inset = r.width * 0.09
    let paperRect = CGRect(x: r.minX + inset, y: r.minY + inset, width: r.width - inset * 2, height: r.height - inset * 2.6)
    fill(rrect(paperRect, rad * 0.45), paper)
    let cw = r.width * 0.44, ch = r.width * 0.16
    let clipRect = CGRect(x: r.midX - cw / 2, y: r.maxY - ch * 0.62, width: cw, height: ch)
    shadow(10, 4, 0.25) { fill(rrect(clipRect, ch * 0.32), clip) }
    let hole = CGRect(x: r.midX - ch * 0.22, y: clipRect.maxY - ch * 0.05, width: ch * 0.44, height: ch * 0.44)
    stroke(CGPath(ellipseIn: hole, transform: nil), clip, ch * 0.16)
}
/// 산+해 사진 모티프
func photo(_ r: CGRect, sky: UInt32, sun: UInt32, m1: UInt32, m2: UInt32) {
    ctx.saveGState(); ctx.addPath(rrect(r, r.width * 0.06)); ctx.clip()
    gradient(rrect(r, 0), sky, 0xffffff, r)
    fill(CGPath(ellipseIn: CGRect(x: r.minX + r.width * 0.62, y: r.minY + r.height * 0.58, width: r.width * 0.2, height: r.width * 0.2), transform: nil), rgb(sun))
    let a = CGMutablePath()
    a.move(to: CGPoint(x: r.minX - 10, y: r.minY)); a.addLine(to: CGPoint(x: r.minX + r.width * 0.36, y: r.minY + r.height * 0.62))
    a.addLine(to: CGPoint(x: r.minX + r.width * 0.75, y: r.minY)); a.closeSubpath(); fill(a, rgb(m1))
    let b = CGMutablePath()
    b.move(to: CGPoint(x: r.minX + r.width * 0.4, y: r.minY)); b.addLine(to: CGPoint(x: r.minX + r.width * 0.72, y: r.minY + r.height * 0.42))
    b.addLine(to: CGPoint(x: r.maxX + 10, y: r.minY)); b.closeSubpath(); fill(b, rgb(m2))
    ctx.restoreGState()
}

let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = rrect(tile, 185)

switch variant {
case "A":  // 블루 그라디언트 + 흰 뷰파인더 + 클립보드
    shadow(28, 12, 0.3) { fill(tilePath, rgb(0x2563EB)) }
    gradient(tilePath, 0x4FA3FF, 0x1D4ED8, tile)
    corners(tile.insetBy(dx: 120, dy: 120), len: 120, w: 44, c: rgb(0xFFFFFF))
    let cb = CGRect(x: 512 - 165, y: 512 - 205, width: 330, height: 400)
    clipboard(cb, board: rgb(0xFFFFFF), paper: rgb(0xEAF2FF), clip: rgb(0x1E3A8A))
    photo(CGRect(x: cb.minX + 60, y: cb.minY + 60, width: cb.width - 120, height: 200),
          sky: 0x93C5FD, sun: 0xFBBF24, m1: 0x3B82F6, m2: 0x1E40AF)

case "B":  // 다크 + 점선 선택 영역 + 십자 커서 (⌘⇧4 모티프) + 클립보드 배지
    shadow(28, 12, 0.35) { fill(tilePath, rgb(0x111827)) }
    gradient(tilePath, 0x2B3445, 0x0B1020, tile)
    let sel = CGRect(x: 230, y: 330, width: 470, height: 380)
    fill(rrect(sel, 10), rgb(0x60A5FA, 0.18))
    stroke(rrect(sel, 10), rgb(0xFFFFFF, 0.95), 14, dash: [34, 26])
    // 십자 커서
    let cx: CGFloat = 700, cy: CGFloat = 710
    let cross = CGMutablePath()
    cross.move(to: CGPoint(x: cx - 95, y: cy)); cross.addLine(to: CGPoint(x: cx + 95, y: cy))
    cross.move(to: CGPoint(x: cx, y: cy - 95)); cross.addLine(to: CGPoint(x: cx, y: cy + 95))
    stroke(cross, rgb(0x000000, 0.6), 30); stroke(cross, rgb(0xFFFFFF), 14)
    // 클립보드 배지
    let badge = CGRect(x: 560, y: 150, width: 260, height: 260)
    shadow(24, 10, 0.4) { fill(CGPath(ellipseIn: badge, transform: nil), rgb(0x22C55E)) }
    let cb = badge.insetBy(dx: 72, dy: 60)
    fill(rrect(cb, 16), rgb(0xFFFFFF))
    fill(rrect(CGRect(x: cb.midX - 38, y: cb.maxY - 18, width: 76, height: 36), 12), rgb(0x166534))
    let check = CGMutablePath()
    check.move(to: CGPoint(x: cb.minX + 28, y: cb.midY - 4)); check.addLine(to: CGPoint(x: cb.midX - 6, y: cb.minY + 34))
    check.addLine(to: CGPoint(x: cb.maxX - 24, y: cb.midY + 30)); stroke(check, rgb(0x16A34A), 18)

case "C":  // 화이트 + 사진이 클립보드로 들어가는 모습 (오렌지 포인트)
    shadow(28, 12, 0.22) { fill(tilePath, rgb(0xFFFFFF)) }
    gradient(tilePath, 0xFFFFFF, 0xE9EDF3, tile)
    let cb = CGRect(x: 300, y: 180, width: 424, height: 520)
    clipboard(cb, board: rgb(0xF97316), paper: rgb(0xFFFFFF), clip: rgb(0x374151))
    // 비스듬히 꽂히는 스크린샷 카드
    ctx.saveGState()
    ctx.translateBy(x: 470, y: 560); ctx.rotate(by: 0.16)
    let card = CGRect(x: -190, y: -130, width: 380, height: 260)
    shadow(26, 12, 0.3) { fill(rrect(card, 26), rgb(0xFFFFFF)) }
    photo(card.insetBy(dx: 18, dy: 18), sky: 0xBFDBFE, sun: 0xF59E0B, m1: 0x10B981, m2: 0x047857)
    corners(card.insetBy(dx: -26, dy: -26), len: 60, w: 18, c: rgb(0x374151))
    ctx.restoreGState()
    // 아래쪽 화살표
    let arr = CGMutablePath()
    arr.move(to: CGPoint(x: 512, y: 380)); arr.addLine(to: CGPoint(x: 512, y: 260))
    arr.move(to: CGPoint(x: 462, y: 310)); arr.addLine(to: CGPoint(x: 512, y: 260)); arr.addLine(to: CGPoint(x: 562, y: 310))
    stroke(arr, rgb(0xF97316), 30)

default: break
}

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("저장: \(out)")
