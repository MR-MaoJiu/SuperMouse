//
//  AskAIHostApp.swift
//  AskAIHost
//
//  App 入口：监听来自 Finder 扩展的 DistributedNotification，
//  收到路径后创建新会话并激活窗口

import SwiftUI
import AppKit

// MARK: - 系统服务提供者（支持其他 App 选中文本后「服务 -> 问 SuperMouse」）

final class SuperMouseServiceProvider: NSObject {
    @objc(askSuperMouse:userData:error:)
    func askSuperMouse(_ pboard: NSPasteboard,
                       userData: String?,
                       error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        // 1) 优先读取文本选中
        if let text = pboard.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            DispatchQueue.main.async {
                Task { @MainActor in
                    let ctx = SelectionContext(type: "text", paths: [], textSnippet: text)
                    SessionStore.shared.createSession(with: ctx)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            return
        }

        // 2) 读取文件 URL（部分应用通过服务传 file-url）
        if let items = pboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
           !items.isEmpty {
            let paths = items.map(\.path)
            let type: String
            if let first = paths.first {
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: first, isDirectory: &isDir)
                type = isDir.boolValue ? "directory" : "file"
            } else {
                type = "file"
            }
            DispatchQueue.main.async {
                Task { @MainActor in
                    let ctx = SelectionContext(type: type, paths: paths, textSnippet: nil)
                    SessionStore.shared.createSession(with: ctx)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            return
        }

        error.pointee = "未读取到文本或文件选中内容，请重试。" as NSString
    }
}

// MARK: - App

@main
struct AskAIHostApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(SessionStore.shared)
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        Settings {
            SettingsView()
        }
    }
}

// MARK: - AppDelegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Finder 扩展通过 DistributedNotificationCenter 发送的通知名
    static let openNotificationName = Notification.Name("supermouse.openWithSelection")
    static let finderHeartbeatName = Notification.Name("supermouse.finder.heartbeat")
    private let serviceProvider = SuperMouseServiceProvider()

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppStatusStore.shared.startMonitoring()
        // 启动时异步检测 git / python3 / pip 包等运行环境
        Task { await EnvironmentChecker.shared.checkAll() }

        // 注册系统服务，支持其他 App 选中文字后通过「服务」调起
        NSApp.servicesProvider = serviceProvider
        NSUpdateDynamicServices()

        // 启动全局监听（热键/选词浮窗）
        GlobalInteractionManager.shared.start { text in
            Task { @MainActor in
                let ctx = SelectionContext(type: "text", paths: [], textSnippet: text)
                _ = SessionStore.shared.createSession(with: ctx)
                NSApp.activate(ignoringOtherApps: true)
                if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                    window.makeKeyAndOrderFront(nil)
                }
            }
        }

        // 监听来自 Finder 扩展的路径通知
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleOpenNotification(_:)),
            name: AppDelegate.openNotificationName,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleFinderHeartbeat(_:)),
            name: AppDelegate.finderHeartbeatName,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )

        // 若 AI 未配置，自动弹出设置页
        if !SettingsStore.shared.isConfigured {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Dock 图标点击时激活主窗口
        if !flag {
            for window in sender.windows { window.makeKeyAndOrderFront(nil) }
        }
        return true
    }

    /// 收到 Finder 扩展发来的选中路径通知
    @objc private func handleOpenNotification(_ note: Notification) {
        guard let payload = note.object as? String,
              let data = payload.data(using: .utf8),
              let ctx  = try? JSONDecoder().decode(SelectionContext.self, from: data)
        else { return }

        DispatchQueue.main.async {
            Task { @MainActor in
                SessionStore.shared.createSession(with: ctx)
                NSApp.activate(ignoringOtherApps: true)
                for window in NSApp.windows where window.canBecomeMain {
                    window.makeKeyAndOrderFront(nil)
                    break
                }
            }
        }
    }

    @objc private func handleFinderHeartbeat(_ note: Notification) {
        DispatchQueue.main.async {
            AppStatusStore.shared.markFinderHeartbeat()
        }
    }
}
