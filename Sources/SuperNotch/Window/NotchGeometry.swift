import AppKit

/// 定位刘海：macOS 12+ 的 auxiliaryTopLeftArea / auxiliaryTopRightArea
/// 是摄像头凹槽左右两侧的安全区域，两者之差就是刘海宽度。
struct NotchGeometry {
    let screen: NSScreen
    let hasNotch: Bool
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let centerX: CGFloat
    let topY: CGFloat

    /// 无刘海屏幕上使用的模拟尺寸
    static let fallbackWidth: CGFloat = 190
    static let fallbackHeight: CGFloat = 30

    init(screen: NSScreen) {
        self.screen = screen
        let frame = screen.frame
        topY = frame.maxY
        centerX = frame.midX

        // 这两个属性在无刘海的屏幕上是 nil
        var width = Self.fallbackWidth
        var height = Self.fallbackHeight
        var detected = false

        if let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea,
           left.width > 1, right.width > 1 {
            let candidate = right.minX - left.maxX
            if candidate > 60 && candidate < frame.width * 0.6 {
                width = candidate
                detected = true
                // 坐标可能是全局也可能是屏幕局部，做范围钳制
                let h = max(frame.maxY - left.minY, frame.maxY - right.minY)
                height = (h > 10 && h < 80) ? h : Self.fallbackHeight
            }
        }

        hasNotch = detected
        notchWidth = width
        notchHeight = height
    }

    func collapsedFrame() -> NSRect {
        NSRect(x: centerX - notchWidth / 2,
               y: topY - notchHeight,
               width: notchWidth,
               height: notchHeight)
    }

    func expandedFrame(width: CGFloat, height: CGFloat) -> NSRect {
        NSRect(x: centerX - width / 2,
               y: topY - height,
               width: width,
               height: height)
    }

    /// 传给 SwiftUI 的顶部安全区（避开摄像头凹槽）
    var contentTopInset: CGFloat { max(14, min(notchHeight, 42)) }
}

extension NSScreen {
    /// CGDirectDisplayID
    var displayID: UInt32 {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    var displayName: String {
        localizedName.isEmpty ? L("显示器 \(displayID)", "Display \(displayID)") : localizedName
    }
}
