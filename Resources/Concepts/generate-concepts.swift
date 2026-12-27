import AppKit
import CoreGraphics
import Foundation

// SuperNotch 第二代图标「同心圆」概念稿（仅生成预览，不写入 AppIcon.icns）
// 用法：swift Resources/Concepts/generate-concepts.swift <输出目录>
// 设计约束：
//   1. 所有圆共用一个几何中心 C = (S/2, S/2)，禁止任何逐圆偏移
//   2. 相对参考图提高环线 / 盘面 / 底板之间的明度差，保证 16–32pt 可读
//   3. 抽象同心圆符号，不含播放键、封面等具象元素，便于后续扩展功能

let S: CGFloat = 1024
let C = CGPoint(x: S / 2, y: S / 2)          // 唯一圆心
let outDir = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "/tmp/SuperNotchConcepts"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

// 按参考图比例换算到 1024：圆盘 r=434、环间距 86、中心圆 r=116、中心孔 r=33
let discR: CGFloat = 434
let grooveRadii: [CGFloat] = [350, 266, 182]
let coreR: CGFloat = 116
let holeR: CGFloat = 33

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
    print("  → \(name)")
}

// MARK: - 主题

struct Theme {
    let name: String
    let plateTop: CGColor          // squircle 底板（上）
    let plateBottom: CGColor       // squircle 底板（下）
    let discInner: CGColor         // 盘面靠近圆心
    let discOuter: CGColor         // 盘面靠近边缘
    let grooveDark: CGColor        // 凹槽暗边（立体感）
    let grooveLight: CGColor       // 环线亮色（可读性关键）
    let grooveInnerLight: CGColor  // 最内环稍亮，引导视线到中心
    let coreStops: [(CGFloat, CGColor)]  // 中心圆渐变
    let coreEdge: CGColor          // 中心圆高光边
    let hole: CGColor              // 中心孔
    let rim: CGColor               // 图标外描边
    let segments: [CGColor]?       // 非 nil 时绘制「多功能」分段彩环
}

// A：忠实参考构图，仅提升对比度，中心保留品牌绿
let themeA = Theme(
    name: "A",
    plateTop: hex(0x171A21), plateBottom: hex(0x0B0D12),
    discInner: hex(0x242832), discOuter: hex(0x171A22),
    grooveDark: hex(0x0A0C11, 0.85), grooveLight: hex(0x5B6272),
    grooveInnerLight: hex(0x6D7587),
    coreStops: [(0, hex(0x2FE88A)), (0.55, hex(0x10D573)), (1, hex(0x0AAD5C))],
    coreEdge: hex(0x9BFFC4, 0.50), hole: hex(0x080A0E),
    rim: hex(0xFFFFFF, 0.10), segments: nil
)

// B：中性冷调，中心改青蓝渐变 —— 不绑定 Spotify，适合多模块平台
let themeB = Theme(
    name: "B",
    plateTop: hex(0x161C26), plateBottom: hex(0x0A0E15),
    discInner: hex(0x222B38), discOuter: hex(0x151C26),
    grooveDark: hex(0x080C12, 0.85), grooveLight: hex(0x5E7189),
    grooveInnerLight: hex(0x7590A8),
    coreStops: [(0, hex(0x49E7D0)), (0.5, hex(0x35A9E8)), (1, hex(0x5B6FF0))],
    coreEdge: hex(0xB8F4FF, 0.50), hole: hex(0x080C12),
    rim: hex(0xBBD9FF, 0.12), segments: nil
)

// C：中心为石墨凹环 + 四段彩色功能弧，明确表达「可扩展的能力集合」
let themeC = Theme(
    name: "C",
    plateTop: hex(0x191B22), plateBottom: hex(0x0C0E13),
    discInner: hex(0x262932), discOuter: hex(0x181B22),
    grooveDark: hex(0x090B10, 0.85), grooveLight: hex(0x646B7B),
    grooveInnerLight: hex(0x7B8394),
    coreStops: [(0, hex(0x2A2F3A)), (1, hex(0x15181F))],
    coreEdge: hex(0xFFFFFF, 0.18), hole: hex(0x07090D),
    rim: hex(0xFFFFFF, 0.10),
    segments: [hex(0x1ED760), hex(0x35D0CF), hex(0x4B8CF0), hex(0xA56BF0)]
)

// MARK: - 绘制

func draw(_ t: Theme, file: String,
          ringOverride: (CGColor, CGColor)? = nil) {
    let ringLight = ringOverride?.0 ?? t.grooveLight
    let ringInner = ringOverride?.1 ?? t.grooveInnerLight
    let ctx = makeContext()
    let shape = squircle()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()

    // 1) 底板：比参考图更深，让圆盘浮出来
    linear(ctx, rectPath(CGRect(x: 0, y: 0, width: S, height: S)),
           [(0, t.plateTop), (1, t.plateBottom)],
           from: CGPoint(x: C.x, y: 0), to: CGPoint(x: C.x, y: S))

    // 2) 圆盘：径向明度分层（中心稍亮）
    radial(ctx, circle(discR),
           [(0, t.discInner), (0.72, t.discInner), (1, t.discOuter)], radius: discR)
    radial(ctx, circle(discR),
           [(0, hex(0xFFFFFF, 0.055)), (0.65, hex(0xFFFFFF, 0)), (1, hex(0x000000, 0.20))],
           radius: discR)

    // 3) 同心环：暗底宽线 + 亮线，形成刻槽；所有环共用 C
    let rings: [(CGFloat, CGColor)] = [(discR, ringLight)]
        + grooveRadii.enumerated().map { idx, r in
            (r, idx == grooveRadii.count - 1 ? ringInner : ringLight)
        }
    // 单线刻槽：亮线严格压在暗底正中，避免出现「双轨」假象
    for (r, color) in rings {
        stroke(ctx, circle(r), t.grooveDark, 14)
        stroke(ctx, circle(r), color, 7)
    }

    // 4) 方案 C：中心圆外的四段彩色功能弧（同心、等分、圆角端点）
    if let segs = t.segments {
        let r: CGFloat = 150
        let gap: CGFloat = 0.14                    // 段间留白（弧度）
        let each = (2 * .pi - gap * CGFloat(segs.count)) / CGFloat(segs.count)
        for (i, color) in segs.enumerated() {
            let start = -.pi / 2 + CGFloat(i) * (each + gap) + gap / 2
            let arc = CGMutablePath()
            arc.addArc(center: C, radius: r, startAngle: start,
                       endAngle: start + each, clockwise: false)
            stroke(ctx, arc, hex(0x000000, 0.45), 26)
            stroke(ctx, arc, color, 18)
        }
    }

    // 5) 中心圆：渐变 + 高光边 + 柔和外发光
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 38,
                  color: (t.coreStops.first?.1 ?? hex(0x1ED760)).copy(alpha: 0.22)!)
    fill(ctx, circle(coreR), hex(0x000000, 0.55))
    ctx.restoreGState()
    // 只用一次线性渐变，避免两层径向/线性叠加产生色带
    linear(ctx, circle(coreR), t.coreStops,
           from: CGPoint(x: C.x - coreR, y: C.y - coreR),
           to: CGPoint(x: C.x + coreR, y: C.y + coreR))
    stroke(ctx, circle(coreR), t.coreEdge, 3)

    // 6) 中心孔：纯黑 + 内描边，仍是同一个 C
    fill(ctx, circle(holeR), t.hole)
    stroke(ctx, circle(holeR), hex(0x000000, 0.55), 4)
    stroke(ctx, circle(holeR + 5), hex(0xFFFFFF, 0.07), 2)

    ctx.restoreGState()

    // 7) 图标外缘细描边，浅色壁纸上也能看清边界
    stroke(ctx, shape, t.rim, 3)

    save(ctx, file)
}

// 配色变体：沿用 A 的构图，只换中心色，方便单独挑颜色
func drawColorVariant(_ stops: [(CGFloat, CGColor)], file: String) {
    var t = themeA
    t = Theme(name: t.name, plateTop: t.plateTop, plateBottom: t.plateBottom,
              discInner: t.discInner, discOuter: t.discOuter,
              grooveDark: t.grooveDark, grooveLight: t.grooveLight,
              grooveInnerLight: t.grooveInnerLight,
              coreStops: stops, coreEdge: hex(0xFFFFFF, 0.42), hole: t.hole,
              rim: t.rim, segments: nil)
    draw(t, file: file)
}

print("▸ 生成同心圆概念稿（圆心固定 C=(\(Int(C.x)), \(Int(C.y)))）…")
draw(themeA, file: "Concept-A.png")
draw(themeB, file: "Concept-B.png")
draw(themeC, file: "Concept-C.png")

drawColorVariant([(0, hex(0xFFD36B)), (1, hex(0xF08A3C))], file: "Variant-Amber.png")
drawColorVariant([(0, hex(0xF7F9FC)), (1, hex(0xC6CEDB))], file: "Variant-White.png")
drawColorVariant([(0, hex(0xB98BFF)), (0.55, hex(0x7B6BF0)), (1, hex(0x4A55D8))], file: "Variant-Violet.png")

// 环线明度档位：中心色固定为品牌绿，只改环线亮度，用于挑选可读性与气质的平衡
draw(themeA, file: "Ring-01-Reference.png",
     ringOverride: (hex(0x35373E), hex(0x3E434C)))   // 原参考图亮度
draw(themeA, file: "Ring-02-Soft.png",
     ringOverride: (hex(0x434956), hex(0x4E5665)))
draw(themeA, file: "Ring-03-Medium.png",
     ringOverride: (hex(0x4F5766), hex(0x5E6778)))
// 第 4 档即 Concept-A.png（#5B6272 明亮）
print("▸ 完成：\(outDir)")
