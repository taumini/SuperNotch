import AppKit
import CoreGraphics
import Foundation

// 像素级验证：所有同心圆是否严格以画布几何中心为圆心
// 用法：swift Resources/Concepts/verify-centering.swift <目录>

let dir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let files = ["Concept-A.png", "Concept-B.png", "Concept-C.png"]
let expectedRadii: [CGFloat] = [434, 350, 266, 182]

struct Bitmap {
    let w: Int, h: Int
    let px: UnsafeMutablePointer<UInt8>
    func c(_ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        let i = (y * w + x) * 4
        return (Int(px[i]), Int(px[i+1]), Int(px[i+2]), Int(px[i+3]))
    }
    func lum(_ x: Int, _ y: Int) -> Int {
        let v = c(x, y); return (v.0 + v.1 + v.2) / 3
    }
    func sat(_ x: Int, _ y: Int) -> Int {
        let v = c(x, y); return max(v.0, v.1, v.2) - min(v.0, v.1, v.2)
    }
}

func load(_ path: String) -> Bitmap? {
    guard let img = NSImage(contentsOfFile: path),
          let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let w = cg.width, h = cg.height
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    // CGContext 是局部变量，返回后其 data 会失效，这里复制一份像素
    let bytes = w * h * 4
    let copy = UnsafeMutablePointer<UInt8>.allocate(capacity: bytes)
    memcpy(copy, ctx.data!, bytes)
    return Bitmap(w: w, h: h, px: copy)
}

/// 在预期位置附近找环线峰值，并取「亮线平台区」的中点（而非最大亮度的第一个像素）
func peak(_ b: Bitmap, horizontal: Bool, near: Int, span: Int = 14) -> Double? {
    var bestL = -1
    for d in -span...span {
        let p = near + d
        bestL = max(bestL, horizontal ? b.lum(p, b.h / 2) : b.lum(b.w / 2, p))
    }
    var lo = Int.max, hi = -1
    for d in -span...span {
        let p = near + d
        let l = horizontal ? b.lum(p, b.h / 2) : b.lum(b.w / 2, p)
        if l >= bestL - 2 { lo = min(lo, p); hi = max(hi, p) }
    }
    guard hi >= lo else { return nil }
    return Double(lo + hi) / 2
}

for name in files {
    let path = (dir as NSString).appendingPathComponent(name)
    guard let b = load(path) else { print("\(name): 无法读取"); continue }
    // 1024 个像素的几何中心落在 511.5（像素坐标），对应连续坐标 512
    let center = Double(b.w) / 2 - 0.5
    let cx = b.w / 2, cy = b.h / 2
    print("\n=== \(name)  (\(b.w)×\(b.h), 期望圆心 (511.5, 511.5)) ===")

    // 1) 彩色元素（中心圆 / 功能弧）的包围盒中心
    var minX = b.w, maxX = 0, minY = b.h, maxY = 0, count = 0
    for y in 0..<b.h {
        for x in 0..<b.w {
            if b.c(x, y).3 > 200 && b.sat(x, y) > 55 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y); count += 1
            }
        }
    }
    var worst = 0.0
    if count > 0 {
        let ccx = Double(minX + maxX) / 2, ccy = Double(minY + maxY) / 2
        let dx = ccx - center, dy = ccy - center
        worst = max(worst, max(abs(dx), abs(dy)))
        print(String(format: "  彩色元素 bbox 中心 = (%.1f, %.1f)  偏移 = (%+.1f, %+.1f)", ccx, ccy, dx, dy))
    }

    // 2) 中心孔包围盒中心（阈值取极暗像素，避免把 C 的石墨中心圆算进去）
    var hx0 = b.w, hx1 = 0, hy0 = b.h, hy1 = 0
    for y in (cy - 60)...(cy + 60) {
        for x in (cx - 60)...(cx + 60) {
            if b.lum(x, y) < 18 && b.c(x, y).3 > 200 {
                hx0 = min(hx0, x); hx1 = max(hx1, x)
                hy0 = min(hy0, y); hy1 = max(hy1, y)
            }
        }
    }
    if hx1 >= hx0 {
        let hx = Double(hx0 + hx1) / 2, hy = Double(hy0 + hy1) / 2
        worst = max(worst, max(abs(hx - center), abs(hy - center)))
        print(String(format: "  中心孔   bbox 中心 = (%.1f, %.1f)  偏移 = (%+.1f, %+.1f)",
                     hx, hy, hx - center, hy - center))
    }

    // 3) 四条环线的左右 / 上下峰值对称性
    for r in expectedRadii {
        guard let l = peak(b, horizontal: true, near: cx - Int(r)),
              let rr = peak(b, horizontal: true, near: cx + Int(r)),
              let t = peak(b, horizontal: false, near: cy - Int(r)),
              let bt = peak(b, horizontal: false, near: cy + Int(r)) else { continue }
        let dx = (l + rr) / 2 - center
        let dy = (t + bt) / 2 - center
        worst = max(worst, max(abs(dx), abs(dy)))
        print(String(format: "  r=%3.0f  左右中点偏移 %+.1f px   上下中点偏移 %+.1f px", r, dx, dy))
    }
    print(String(format: "  → 最大圆心偏移 %.1f px  %@", worst,
                 worst <= 1.0 ? "✅ 严格居中" : "⚠️ 需检查"))
}
