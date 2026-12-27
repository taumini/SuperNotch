import AppKit
import ServiceManagement

// SuperNotch 是一个纯菜单栏（accessory）应用，没有主窗口和 Dock 图标。
// 使用显式 main()，避免依赖 SwiftUI App 生命周期，方便 SwiftPM 直接产出可执行文件。
@main
struct SuperNotchMain {
    static func main() {
        if CommandLine.arguments.contains("--login-test") || CommandLine.arguments.contains("--login-off") {
            let svc = SMAppService.mainApp
            let names: [String] = ["notRegistered", "enabled", "requiresApproval", "notFound"]
            func desc(_ s: SMAppService.Status) -> String {
                s.rawValue < names.count ? names[s.rawValue] : "unknown(\(s.rawValue))"
            }
            let report = """
            bundle=\(Bundle.main.bundlePath)
            id=\(Bundle.main.bundleIdentifier ?? "nil")
            before=\(desc(svc.status))
            """
            FileHandle.standardError.write(Data(report.utf8))
            if CommandLine.arguments.contains("--login-off") {
                do { try svc.unregister(); FileHandle.standardError.write(Data("unregister=ok\n".utf8)) }
                catch { FileHandle.standardError.write(Data("unregister=error \(error)\n".utf8)) }
            } else {
                do { try svc.register(); FileHandle.standardError.write(Data("register=ok\n".utf8)) }
                catch { FileHandle.standardError.write(Data("register=error \(error)\n".utf8)) }
            }
            FileHandle.standardError.write(Data("after=\(desc(svc.status))\n".utf8))
            exit(0)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        // app.delegate 是 weak，需要强引用持有
        ApplicationDelegateHolder.shared = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

private final class ApplicationDelegateHolder {
    static var shared: AppDelegate?
}
