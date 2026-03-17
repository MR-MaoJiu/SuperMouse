//
//  FinderSync.swift
//  AskAIFinderExtension
//
//  Finder Sync 扩展：右键菜单"问 SuperMouse"
//  通过 DistributedNotificationCenter 通知宿主 App 并携带选中路径

import Cocoa
import FinderSync

// 类名必须与 Info.plist 中 NSExtensionPrincipalClass 的 "FinderSync" 完全一致
final class FinderSync: FIFinderSync {

    /// 宿主 App 的 Bundle Identifier（必须与 AskAIHost 的 Bundle ID 完全一致）
    private let hostBundleID = "supermouse"
    private let heartbeatName = Notification.Name("supermouse.finder.heartbeat")

    override init() {
        super.init()
        // 监控根目录 + 用户常用目录（含桌面），尽量覆盖所有 Finder/桌面右键场景
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let desktop = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop", isDirectory: true)
        let documents = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents", isDirectory: true)
        let downloads = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads", isDirectory: true)

        var urls: [URL] = [root, home]
        for url in [desktop, documents, downloads] {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                urls.append(url)
            }
        }
        FIFinderSyncController.default().directoryURLs = Set(urls)
        postHeartbeat()
    }

    // MARK: - 右键菜单

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        postHeartbeat()
        let menu = NSMenu()
        let item = NSMenuItem(
            title: "问 SuperMouse ✦",
            action: #selector(handleAskAI),
            keyEquivalent: ""
        )
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: hostBundleID) {
            let appIcon = NSWorkspace.shared.icon(forFile: appURL.path)
            let iconCopy = appIcon.copy() as? NSImage ?? appIcon
            iconCopy.size = NSSize(width: 18, height: 18)
            item.image = iconCopy
        } else {
            item.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "问 SuperMouse")
        }
        menu.addItem(item)
        return menu
    }

    // MARK: - 处理菜单点击

    @objc private func handleAskAI() {
        postHeartbeat()
        let controller = FIFinderSyncController.default()

        // 收集所有选中项目的路径
        let selectedURLs  = controller.selectedItemURLs() ?? []
        let containerURLs = controller.targetedURL().map { [$0] } ?? []
        let urls = selectedURLs.isEmpty ? containerURLs : selectedURLs

        guard !urls.isEmpty else { return }

        // 构造 SelectionContext
        var type = "directory"
        let paths = urls.map(\.path)

        if let first = urls.first {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir)
            type = isDir.boolValue ? "directory" : "file"
        }

        // 若选中了多个文件，统一当成 file 类型
        if urls.count > 1 {
            let allFiles = urls.allSatisfy { url in
                var d: ObjCBool = false
                FileManager.default.fileExists(atPath: url.path, isDirectory: &d)
                return !d.boolValue
            }
            if allFiles { type = "file" }
        }

        let ctx = SelectionPayload(type: type, paths: paths, textSnippet: nil)
        guard let jsonData = try? JSONEncoder().encode(ctx),
              let payload  = String(data: jsonData, encoding: .utf8)
        else { return }

        // ① 先确保宿主 App 已启动
        launchHostApp()

        // ② 发送通知（稍微延迟，等宿主 App 启动并注册监听）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("supermouse.openWithSelection"),
                object: payload,
                userInfo: nil,
                deliverImmediately: true
            )
        }
    }

    // MARK: - 启动宿主 App

    private func launchHostApp() {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: hostBundleID)
        else {
            // 找不到 App，提示用户
            let alert = NSAlert()
            alert.messageText = "找不到 SuperMouse App"
            alert.informativeText = "请确保 AskAIHost 已安装，Bundle ID 为：\(hostBundleID)"
            alert.runModal()
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config)
    }

    private func postHeartbeat() {
        DistributedNotificationCenter.default().postNotificationName(
            heartbeatName,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}

// MARK: - 仅在扩展中使用的轻量 Codable 载体
// (与主 App 中的 SelectionContext 保持相同 JSON 结构)

private struct SelectionPayload: Codable {
    var type: String
    var paths: [String]
    var textSnippet: String?
}
