//
//  AppStatusStore.swift
//  SuperMouse
//
//  统一维护运行状态：辅助功能权限 + Finder 扩展在线心跳
//

import Foundation
import AppKit
import ApplicationServices
import Combine

@MainActor
final class AppStatusStore: ObservableObject {
    static let shared = AppStatusStore()
    private static let finderExtensionBundleIDs = [
        "cn.zeroisland.supermouse.findersync",
    ]

    @Published var hasAXPermission: Bool = false
    @Published var hasInputMonitoringPermission: Bool = false
    @Published var finderLastHeartbeatAt: Date?
    @Published var finderExtensionEnabled: Bool = false
    @Published var extensionActionMessage: String = ""

    private var timer: Timer?

    private init() {}

    private var isSandboxed: Bool {
        // 在沙盒环境下该环境变量通常存在
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    func startMonitoring() {
        refreshAXPermission()
        refreshFinderExtensionStatus()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                self?.refreshAXPermission()
                self?.refreshFinderExtensionStatus()
            }
        }
    }

    func refreshAXPermission() {
        hasAXPermission = AXIsProcessTrusted()
    }

    func updateInteractionPermissions(hasAXPermission: Bool, hasInputMonitoringPermission: Bool) {
        self.hasAXPermission = hasAXPermission
        self.hasInputMonitoringPermission = hasInputMonitoringPermission
    }

    /// 主动触发系统弹窗，引导用户在「辅助功能」中勾选本 App
    func requestAXPermissionPrompt() {
        let key = kAXTrustedCheckOptionPrompt.takeRetainedValue() as String
        let options = [key: true] as CFDictionary
        hasAXPermission = AXIsProcessTrustedWithOptions(options)
    }

    func openInputMonitoringSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") else { return }
        NSWorkspace.shared.open(url)
    }

    func markFinderHeartbeat() {
        finderLastHeartbeatAt = Date()
    }

    var finderExtensionOnline: Bool {
        let heartbeatAlive: Bool = {
            guard let last = finderLastHeartbeatAt else { return false }
            return Date().timeIntervalSince(last) < 20
        }()
        return finderExtensionEnabled || heartbeatAlive
    }

    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    func openFinderExtensionsSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences") else { return }
        NSWorkspace.shared.open(url)
    }

    /// 尝试自动激活 Finder 扩展（开发态也可用）
    func tryActivateFinderExtension() {
        // App Store 沙盒环境下调用 pluginkit 可能被限制，直接引导用户去系统设置开启
        if isSandboxed {
            extensionActionMessage = "当前为沙盒环境，无法自动激活 Finder 扩展。请到「系统设置 → 隐私与安全性 → 扩展 → Finder 扩展」手动开启 SuperMouse。"
            openFinderExtensionsSettings()
            return
        }
        var lastErr = ""
        var activated = false
        for bundleID in Self.finderExtensionBundleIDs {
            let enableResult = runProcess("/usr/bin/pluginkit", ["-e", "use", "-i", bundleID])
            if enableResult.success {
                activated = true
                break
            }
            lastErr = enableResult.message
        }
        if !activated {
            extensionActionMessage = "自动激活失败：\(lastErr)"
            return
        }

        // 重启 Finder 让扩展立即生效
        _ = runProcess("/usr/bin/killall", ["Finder"])
        extensionActionMessage = "已尝试激活 Finder 扩展，正在重启 Finder..."
        refreshFinderExtensionStatus()
    }

    private func refreshFinderExtensionStatus() {
        // 提前捕获静态常量，Task.detached 切到后台线程执行 shell 查询
        let ids = Self.finderExtensionBundleIDs
        Task.detached(priority: .utility) {
            // 沙盒环境下避免调用 pluginkit -m（可能触发 unauthorized discovery flag）
            if await MainActor.run(body: { AppStatusStore.shared.isSandboxed }) {
                await MainActor.run {
                    // 仅靠心跳判断在线；enabled 状态不做强行探测
                    AppStatusStore.shared.finderExtensionEnabled = false
                }
                return
            }
            // 计算完毕后用 let 固定结果，避免 Swift 6 可变捕获错误
            let enabled: Bool = ids.contains { bundleID in
                let result = AppStatusStore.runProcessStatic("/usr/bin/pluginkit", ["-m", "-i", bundleID])
                return result.message.contains(bundleID) && result.message.contains("+")
            }
            await MainActor.run {
                AppStatusStore.shared.finderExtensionEnabled = enabled
            }
        }
    }

    private func runProcess(_ launchPath: String, _ arguments: [String]) -> (success: Bool, message: String) {
        Self.runProcessStatic(launchPath, arguments)
    }

    private nonisolated static func runProcessStatic(_ launchPath: String, _ arguments: [String]) -> (success: Bool, message: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return (false, error.localizedDescription)
        }

        let outText = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let combined = (outText + errText).trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus == 0 {
            return (true, combined.isEmpty ? "ok" : combined)
        }
        return (false, combined.isEmpty ? "exit \(process.terminationStatus)" : combined)
    }
}
