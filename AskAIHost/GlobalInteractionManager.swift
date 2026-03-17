//
//  GlobalInteractionManager.swift
//  SuperMouse
//
//  全局监听：热键/鼠标选词 + AX 读取前台选中文本 + 浮窗触发问 SuperMouse
//

import AppKit
import ApplicationServices

@MainActor
final class GlobalInteractionManager: NSObject {
    static let shared = GlobalInteractionManager()

    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var mouseUpMonitor: Any?

    private var floatingPanel: NSPanel?
    private var pendingSelectedText: String = ""
    private var onAskText: ((String) -> Void)?

    private var lastShownText: String = ""
    private var lastShownAt: Date = .distantPast
    private(set) var hasAXPermission = false

    private override init() {
        super.init()
    }

    func start(onAskText: @escaping (String) -> Void) {
        self.onAskText = onAskText
        hasAXPermission = requestAccessibilityPermissionIfNeeded()
        installHotkeyMonitors()
        installMouseSelectionMonitor()
        if !hasAXPermission {
            showPermissionGuide()
        }
    }

    // MARK: - 权限

    private func requestAccessibilityPermissionIfNeeded() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    private func showPermissionGuide() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let alert = NSAlert()
            alert.messageText = "需要开启辅助功能权限"
            alert.informativeText = "未开启权限会导致“滑词触发”和全局热键无法工作。\n请前往 系统设置 -> 隐私与安全 -> 辅助功能，勾选 SuperMouse。"
            alert.addButton(withTitle: "打开系统设置")
            alert.addButton(withTitle: "稍后")
            if alert.runModal() == .alertFirstButtonReturn {
                self.openAccessibilitySettings()
            }
        }
    }

    private func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - 热键监听（⌘⇧A）

    private func installHotkeyMonitors() {
        let handler: (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let isHotkey = mods.contains([.command, .shift]) &&
                (event.charactersIgnoringModifiers?.lowercased() == "a")
            if !isHotkey { return }

            if let text = self.fetchSelectedTextFromFocusedElement() ?? self.fetchClipboardText() {
                self.presentFloatingAskPanel(for: text, near: NSEvent.mouseLocation)
            }
        }

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handler)
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handler(event)
            return event
        }
    }

    // MARK: - 鼠标选词监听

    private func installMouseSelectionMonitor() {
        mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            guard let self else { return }
            guard self.hasAXPermission else { return }
            self.tryShowFloatingPanelAfterSelection()
        }
    }

    /// 选词后 AX 文本有时会延迟更新，这里做短延迟 + 重试，避免“必须双击才出现”
    private func tryShowFloatingPanelAfterSelection() {
        let delays: [TimeInterval] = [0.02, 0.12, 0.25]
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                guard self.hasAXPermission else { return }
                guard let text = self.fetchSelectedTextFromFocusedElement(), !text.isEmpty else { return }
                // 节流：避免多次重试重复弹窗
                if text == self.lastShownText,
                   Date().timeIntervalSince(self.lastShownAt) < 0.8 {
                    return
                }
                self.lastShownText = text
                self.lastShownAt = Date()
                self.presentFloatingAskPanel(for: text, near: NSEvent.mouseLocation)
            }
        }
    }

    // MARK: - 读取选中文本（AX API）

    private func fetchSelectedTextFromFocusedElement() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focusedObj: CFTypeRef?
        let focusedStatus = AXUIElementCopyAttributeValue(
            system,
            kAXFocusedUIElementAttribute as CFString,
            &focusedObj
        )
        guard focusedStatus == .success,
              let focused = focusedObj else { return nil }

        let focusedElement = focused as! AXUIElement
        var selectedObj: CFTypeRef?
        let selectedStatus = AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextAttribute as CFString,
            &selectedObj
        )
        guard selectedStatus == .success else { return nil }

        if let text = selectedObj as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let attr = selectedObj as? NSAttributedString {
            let trimmed = attr.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    private func fetchClipboardText() -> String? {
        let value = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let value, !value.isEmpty { return value }
        return nil
    }

    // MARK: - 浮窗

    private func presentFloatingAskPanel(for text: String, near screenPoint: NSPoint) {
        pendingSelectedText = text

        floatingPanel?.close()
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 56),
            styleMask: [.nonactivatingPanel, .hudWindow],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = NSColor.clear
        panel.hasShadow = true
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 56))
        let blur = NSVisualEffectView(frame: container.bounds)
        blur.material = .hudWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 14
        blur.layer?.masksToBounds = true
        container.addSubview(blur)

        let button = NSButton(title: "问 SuperMouse", target: self, action: #selector(handleAskFromPanel))
        button.bezelStyle = .rounded
        button.frame = NSRect(x: 56, y: 12, width: 108, height: 30)
        blur.addSubview(button)

        let icon = NSImageView(frame: NSRect(x: 18, y: 16, width: 22, height: 22))
        icon.image = NSApplication.shared.applicationIconImage
        blur.addSubview(icon)

        panel.contentView = container

        if let screen = NSScreen.main {
            let safeX = min(max(screenPoint.x - 110, screen.visibleFrame.minX), screen.visibleFrame.maxX - 220)
            let safeY = min(max(screenPoint.y - 70, screen.visibleFrame.minY), screen.visibleFrame.maxY - 56)
            panel.setFrameOrigin(NSPoint(x: safeX, y: safeY))
        } else {
            panel.setFrameOrigin(NSPoint(x: screenPoint.x - 110, y: screenPoint.y - 70))
        }

        panel.orderFrontRegardless()
        floatingPanel = panel

        // 自动隐藏，避免遮挡
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            guard let self else { return }
            self.floatingPanel?.close()
            self.floatingPanel = nil
        }
    }

    @objc
    private func handleAskFromPanel() {
        floatingPanel?.close()
        floatingPanel = nil
        let text = pendingSelectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onAskText?(text)
    }
}
