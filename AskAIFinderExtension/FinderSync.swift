//
//  FinderSync.swift
//  AskAIFinderExtension
//
//  Finder Sync 扩展（完全重写）
//
//  策略：
//  · directoryURLs = ["/"] 覆盖所有 Finder 位置
//  · menu(for:) 返回"问 SuperMouse"菜单项
//  · 点击后通过 DistributedNotificationCenter 通知主 App（deliverImmediately: true）
//  · 不使用 NSAlert.runModal()（从扩展进程调用不安全）
//

import Cocoa
import FinderSync

// NSExtensionPrincipalClass 必须与此类名一致（$(PRODUCT_MODULE_NAME).FinderSync）
final class FinderSync: FIFinderSync {

    private let hostBundleID    = "cn.zeroisland.supermouse"
    private let notificationName = Notification.Name("supermouse.openWithSelection")

    override init() {
        super.init()
        // 监控整个文件系统根目录，确保在任意 Finder 窗口均显示右键菜单
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    // MARK: - 右键菜单

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        // 对文件、文件夹、容器背景均显示菜单
        guard menuKind == .contextualMenuForItems    ||
              menuKind == .contextualMenuForContainer ||
              menuKind == .contextualMenuForSidebar
        else { return nil }

        let menu = NSMenu()
        let item = NSMenuItem(
            title: "问 SuperMouse ✦",
            action: #selector(handleAsk),
            keyEquivalent: ""
        )
        // 使用宿主 App 图标（若找不到，用系统 sparkles 图标兜底）
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: hostBundleID) {
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            icon.size = NSSize(width: 18, height: 18)
            item.image = icon
        } else {
            item.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        }
        menu.addItem(item)
        return menu
    }

    // MARK: - 处理点击

    @objc private func handleAsk() {
        let controller = FIFinderSyncController.default()

        // 收集选中路径；若无选中则取容器目录
        let selected  = controller.selectedItemURLs() ?? []
        let container = controller.targetedURL().map { [$0] } ?? []
        let urls      = selected.isEmpty ? container : selected
        guard !urls.isEmpty else { return }

        // 判断类型
        let paths = urls.map(\.path)
        let type: String = {
            guard let first = urls.first else { return "file" }
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir)
            if urls.count > 1 {
                // 多选：全是文件则为 file，否则为 directory
                let allFiles = urls.allSatisfy {
                    var d: ObjCBool = false
                    FileManager.default.fileExists(atPath: $0.path, isDirectory: &d)
                    return !d.boolValue
                }
                return allFiles ? "file" : "directory"
            }
            return isDir.boolValue ? "directory" : "file"
        }()

        // 构造 JSON 载荷
        let payload = SelectionPayload(type: type, paths: paths, textSnippet: nil)
        guard let data    = try? JSONEncoder().encode(payload),
              let jsonStr = String(data: data, encoding: .utf8)
        else { return }

        // 确保宿主 App 已运行
        ensureHostAppRunning { [notificationName] in
            DistributedNotificationCenter.default().postNotificationName(
                notificationName,
                object: jsonStr,
                userInfo: nil,
                deliverImmediately: true
            )
        }
    }

    // MARK: - 启动宿主 App

    private func ensureHostAppRunning(completion: @escaping () -> Void) {
        guard let appURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: hostBundleID
        ) else {
            // 找不到 App，直接跳过（不弹 Alert，扩展进程不应调用 runModal）
            return
        }

        let isRunning = NSRunningApplication.runningApplications(
            withBundleIdentifier: hostBundleID
        ).isEmpty == false

        if isRunning {
            // 已运行，激活并立即发通知
            NSWorkspace.shared.open(appURL)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: completion)
        } else {
            // 未运行，启动后等待 1 秒再发通知
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: completion)
            }
        }
    }
}

// MARK: - 载荷结构（与主 App SelectionContext JSON 格式保持一致）

private struct SelectionPayload: Codable {
    var type: String
    var paths: [String]
    var textSnippet: String?
}
