import SwiftUI
import AppKit

/// 自动检查发现新版本后的提示框：展示软件名、版本与更新说明；点击「更新」下载并显示进度，下载完成后提供「安装并重启」。
struct UpdatePromptView: View {
    @ObservedObject var updater: Updater
    let info: UpdateInfo
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                    .resizable()
                    .frame(width: 40, height: 40)
                    .cornerRadius(9)
                VStack(alignment: .leading, spacing: 2) {
                    Text("SuperNotch")
                        .font(.system(size: 15, weight: .semibold))
                    Text("发现新版本 v\(info.version)（当前 v\(Updater.currentVersion)）")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            Divider()

            Text("更新内容")
                .font(.system(size: 12, weight: .medium))
            ScrollView {
                Text(info.notes.isEmpty ? "暂无更新说明。" : info.notes)
                    .font(.system(size: 11))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 150)

            Divider()

            footer
        }
        .padding(18)
        .frame(width: 400)
    }

    @ViewBuilder
    private var footer: some View {
        switch updater.phase {
        case .downloading(_, let progress):
            HStack(spacing: 8) {
                ProgressView(value: progress)
                    .frame(width: 220)
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(.secondary)
                Spacer()
            }
        case .downloaded:
            HStack(spacing: 8) {
                ProgressView(value: 1)
                    .frame(width: 160)
                Text("下载完成")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Spacer()
                Button("安装并重启") { updater.installDownloaded() }
                    .keyboardShortcut(.defaultAction)
            }
        case .installing:
            Text("正在安装，完成后会自动重启…")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        case .failed(let detail):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("更新失败：\(detail)")
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("手动更新") {
                    NSWorkspace.shared.open(updater.releasePageURL ?? info.pageURL)
                }
                .controlSize(.small)
                Button("关闭", action: onClose)
                    .controlSize(.small)
            }
        default:
            HStack {
                Spacer()
                Button("忽略", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("更新") { updater.beginDownload() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
