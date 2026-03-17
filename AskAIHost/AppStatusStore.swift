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

    @Published var hasAXPermission: Bool = false
    @Published var finderLastHeartbeatAt: Date?

    private var timer: Timer?

    private init() {}

    func startMonitoring() {
        refreshAXPermission()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                self?.refreshAXPermission()
            }
        }
    }

    func refreshAXPermission() {
        hasAXPermission = AXIsProcessTrusted()
    }

    func markFinderHeartbeat() {
        finderLastHeartbeatAt = Date()
    }

    var finderExtensionOnline: Bool {
        guard let last = finderLastHeartbeatAt else { return false }
        return Date().timeIntervalSince(last) < 20
    }

    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    func openFinderExtensionsSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences") else { return }
        NSWorkspace.shared.open(url)
    }
}
