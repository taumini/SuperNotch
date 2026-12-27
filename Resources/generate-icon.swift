import AppKit
import CoreGraphics
import Foundation

// SuperNotch 正式图标生成器（第二代「同心圆」设计）
// 设计约束：
//   1. 所有圆共用唯一几何中心 C = (S/2, S/2)，禁止任何逐圆偏移（保证严格居中）
//   2. 中等环线明度（③ 档位），保证 16–32pt 仍可读，同时保留参考图低调深邃的气质
//   3. 抽象同心圆符号，不含播放键 / 封面等具象元素，便于后续扩展多类功能
// 用法： swift Resources/generate-icon.swift [输出目录]
//   → <outDir>/Icon-A.png        （AppIcon 源图，供 make-icon.sh 转 icns）
//   → <outDir>/MenuBarIcon.png   （状态栏模板图，由 macOS 按菜单栏外观自动着色）

let S: CGFloat = 1024
let C = CGPoint(x: S / 2, y: S / 2)            // 唯一圆心，所有同心圆共用
let outDir = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "/tmp/SuperNotchIcons"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

// 与参考图一致的几何比例（1024 画布）
let discR: CGFloat = 434
let grooveRadii: [CGFloat] = [350, 266, 182]
let coreR: CGFloat = 116
let holeR: CGFloat = 33

// 配色：方案 B（青蓝渐变中心）+ ③ 中等环线
let plateTop = hex(0x161C26), plateBottom = hex(0x0A0E15)
let discInner = hex(0x222B38), discOuter = hex(0x151C26)
let grooveDark = hex(0x080C12, 0.85)
let grooveLight = hex(0x4F5766)            // ③ 中等档位亮线
let grooveInnerLight = hex(0x5E6778)       // ③ 中等档位最内环亮线
let coreStops: [(CGFloat, CGColor)] = [(0, hex(0x49E7D0)), (0.5, hex(0x35A9E8)), (1, hex(0x5B6FF0))]
let coreEdge = hex(0xB8F4FF, 0.50)
let hole = hex(0x080C12)
let rim = hex(0xBBD9FF, 0.12)

// MARK: - 绘图工具

func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((v >> 16) & 0xFF) / 255,
            green: CGFloat((v >> 8) & 0xFF) / 255,
            blue: CGFloat(v & 0xFF) / 255,
            alpha: a)
}
func rectPath(_ r: CGRect) -> CGPath { CGPath(rect: r, transform: nil) }
func circle(_ radius: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: C.x - radius, y: C.y - radius,
                             width: radius * 2, height: radius * 2), transform: nil)
}
func squircle() -> CGPath {
    CGPath(roundedRect: CGRect(x: 40, y: 40, width: S - 80, height: S - 80),
           cornerWidth: 212, cornerHeight: 212, transform: nil)
}

func makeContext() -> CGContext {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: Int(S), height: Int(S),
                        bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: S)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setAllowsAntialiasing(true)
    ctx.interpolationQuality = .high
    return ctx
}

func fill(_ ctx: CGContext, _ path: CGPath, _ c: CGColor) {
    ctx.saveGState(); ctx.addPath(path); ctx.setFillColor(c); ctx.fillPath(); ctx.restoreGState()
}
func stroke(_ ctx: CGContext, _ path: CGPath, _ c: CGColor, _ width: CGFloat) {
    ctx.saveGState(); ctx.addPath(path); ctx.setStrokeColor(c)
    ctx.setLineWidth(width); ctx.setLineCap(.round); ctx.strokePath(); ctx.restoreGState()
}
func linear(_ ctx: CGContext, _ clip: CGPath, _ stops: [(CGFloat, CGColor)],
            from: CGPoint, to: CGPoint) {
    ctx.saveGState(); ctx.addPath(clip); ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                       colors: stops.map { $0.1 } as CFArray,
                       locations: stops.map { $0.0 })!
    ctx.drawLinearGradient(g, start: from, end: to, options: [])
    ctx.restoreGState()
}
func radial(_ ctx: CGContext, _ clip: CGPath, _ stops: [(CGFloat, CGColor)], radius: CGFloat) {
    ctx.saveGState(); ctx.addPath(clip); ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                       colors: stops.map { $0.1 } as CFArray,
                       locations: stops.map { $0.0 })!
    ctx.drawRadialGradient(g, startCenter: C, startRadius: 0,
                           endCenter: C, endRadius: radius, options: [])
    ctx.restoreGState()
}
func save(_ ctx: CGContext, _ name: String) {
    guard let image = ctx.makeImage() else { return }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else { return }
    try? data.write(to: URL(fileURLWithPath: (outDir as NSString).appendingPathComponent(name)))
    print("  ✓ \(outDir)/\(name)")
}

// MARK: - 正式图标：同心圆（B + ③）

func drawNotchDisc(file: String) {
    let ctx = makeContext()
    let shape = squircle()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()

    // 1) 底板：比参考图更深，让圆盘浮出来
    linear(ctx, rectPath(CGRect(x: 0, y: 0, width: S, height: S)),
           [(0, plateTop), (1, plateBottom)],
           from: CGPoint(x: C.x, y: 0), to: CGPoint(x: C.x, y: S))

    // 2) 圆盘：径向明度分层（中心稍亮）
    radial(ctx, circle(discR),
           [(0, discInner), (0.72, discInner), (1, discOuter)], radius: discR)
    radial(ctx, circle(discR),
           [(0, hex(0xFFFFFF, 0.055)), (0.65, hex(0xFFFFFF, 0)), (1, hex(0x000000, 0.20))],
           radius: discR)

    // 3) 同心环：暗底宽线 + 亮线，形成刻槽；所有环共用 C
    let rings: [(CGFloat, CGColor)] = [(discR, grooveLight)]
        + grooveRadii.enumerated().map { idx, r in
            (r, idx == grooveRadii.count - 1 ? grooveInnerLight : grooveLight)
        }
    for (r, color) in rings {
        stroke(ctx, circle(r), grooveDark, 14)
        stroke(ctx, circle(r), color, 7)
    }

    // 4) 中心圆：青蓝渐变 + 高光边 + 柔和外发光
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 38,
                  color: (coreStops.first?.1 ?? hex(0x35A9E8)).copy(alpha: 0.22)!)
    fill(ctx, circle(coreR), hex(0x000000, 0.55))
    ctx.restoreGState()
    linear(ctx, circle(coreR), coreStops,
           from: CGPoint(x: C.x - coreR, y: C.y - coreR),
           to: CGPoint(x: C.x + coreR, y: C.y + coreR))
    stroke(ctx, circle(coreR), coreEdge, 3)

    // 5) 中心孔：纯黑 + 内描边，仍是同一个 C
    fill(ctx, circle(holeR), hole)
    stroke(ctx, circle(holeR), hex(0x000000, 0.55), 4)
    stroke(ctx, circle(holeR + 5), hex(0xFFFFFF, 0.07), 2)

    ctx.restoreGState()

    // 6) 图标外缘细描边，浅色壁纸上也能看清边界
    stroke(ctx, shape, rim, 3)

    save(ctx, file)
}

/// 菜单栏模板图标：同心圆剪影（与 App 图标同构，由系统按菜单栏外观自动着色）
/// 源图 44×28 px = 22×14 pt @2x
func drawMenuBar() {
    let w = 44, h = 28
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                        bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: 1, y: -1)
    ctx.setAllowsAntialiasing(true)
    ctx.interpolationQuality = .high
    let ink = hex(0x000000)

    let cx = CGFloat(w) / 2, cy = CGFloat(h) / 2

    // 外圆环 + 中心点 = 同心圆剪影
    let outer = CGPath(ellipseIn: CGRect(x: cx - 9, y: cy - 9, width: 18, height: 18),
                       transform: nil)
    ctx.saveGState(); ctx.addPath(outer); ctx.setStrokeColor(ink)
    ctx.setLineWidth(3); ctx.strokePath(); ctx.restoreGState()
    fill(ctx, CGPath(ellipseIn: CGRect(x: cx - 3, y: cy - 3, width: 6, height: 6),
                     transform: nil), ink)

    guard let image = ctx.makeImage() else { return }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else { return }
    try? data.write(to: URL(fileURLWithPath: (outDir as NSString).appendingPathComponent("MenuBarIcon.png")))
    print("  ✓ \(outDir)/MenuBarIcon.png")
}

print("▸ 生成 SuperNotch 图标（B+③ 同心圆）…")
drawNotchDisc(file: "Icon-A.png")
drawMenuBar()
print("▸ 完成")
