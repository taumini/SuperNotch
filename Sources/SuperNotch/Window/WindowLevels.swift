import AppKit
import CoreGraphics

/// 自定义窗口层级集中定义，避免「一处改了、另一处没跟上」造成互相遮挡。
///
/// 曾经的问题：刘海面板用 statusWindow + 2（约 27）盖住菜单栏，而 Quick Look
/// 预览窗口只用了 .floating（3）。预览窗口居中时，它的上半部分正好落在
/// 384×620 的刘海面板下面，用户看得到窗口边框却看不到预览内容。
/// 预览窗口必须严格高于刘海面板；右键菜单（popUpMenu，约 101）仍会更高，不受影响。
enum SNWindowLevel {
    static let notchPanel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)
    static let quickLook = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 4)
}
