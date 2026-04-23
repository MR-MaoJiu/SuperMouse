//
//  GlobalInteractionManager.swift
//  SuperMouse
//
//  全局划词检测（完全重写）
//
//  策略：
//  · CGEventTap (.cgSessionEventTap + .listenOnly) 被动监听全局 leftMouseUp
//  · 仅用 AX API 读取选中文本，完全不触碰剪贴板
//  · 三层过滤确保应用内点击不触发浮窗
//  · 健康检查定时器自动重建死掉的 tap
//

import AppKit
import ApplicationServices
import CoreGraphics

@MainActor
final class GlobalInteractionManager: NSObject {

    static let shared = GlobalInteractionManager()

    // MARK: - 属性

    // nonisolated(unsafe) 允许 C 回调（非 MainActor）读取 tap 引用
    nonisolated(unsafe) private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var nsEventMonitor: Any?   // CGEventTap 不可用时的降级方案
    private var localMonitor: Any?     // 本地监听，标记"应用内点击"
    private var localDownMonitor: Any?

    // 应用内点击抑制标志
    private var suppressGlobal = false

    // 浮窗
    private var floatingPanel: NSPanel?
    private var pendingText = ""
    var onAskText: ((String) -> Void)?

    // 节流（同一次选择只弹一次）
    private var lastShownText = ""
    private var lastShownAt   = Date.distantPast

    // 健康检查定时器
    private var healthTimer: Timer?

    private override init() { super.init() }

    // MARK: - 启动

    func start(onAskText: @escaping (String) -> Void) {
        self.onAskText = onAskText
        installLocalMonitor()
        tryInstallGlobalTap()
        startHealthTimer()
        promptAccessibilityIfNeeded()
    }

    // MARK: - 本地监听（自身窗口内 mouseUp → 抑制全局触发）

    private func installLocalMonitor() {
        guard localMonitor == nil else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            self?.suppressGlobal = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.suppressGlobal = false
            }
            return event
        }
        localDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.suppressGlobal = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.suppressGlobal = false
            }
            return event
        }
    }

    // MARK: - CGEventTap 全局监听

    private func tryInstallGlobalTap() {
        // 监听全局事件依赖“输入监控”；AX 权限仅用于读取选中文本
        guard CGPreflightListenEventAccess(), eventTap == nil else { return }

    // 全局监听：用 mouseDown 启动“选区读取重试窗口”，用 mouseUp 做最后一次即时读取。
    // 这样能覆盖触控板长按拖动：选中文本可能在抬起瞬间之前/之后才可被 AX 读取的情况。
        let mask = CGEventMask(
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue)
        )

        // C 静态回调：不捕获 self，通过 shared 单例访问
        let cb: CGEventTapCallBack = { proxy, type, event, _ in
            // 系统禁用 tap 时立即重新启用（常见于 macOS 14/15 压力情况）
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = GlobalInteractionManager.shared.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return nil
            }
            // 从事件读取"鼠标下方窗口号"用于应用内过滤
            let winNum = event.getIntegerValueField(.mouseEventWindowUnderMousePointer)
            Task { @MainActor in
                switch type {
                case .leftMouseDown, .otherMouseDown:
                    GlobalInteractionManager.shared.onMouseDown(windowNumber: winNum)
                case .leftMouseUp, .otherMouseUp:
                    GlobalInteractionManager.shared.onMouseUp(windowNumber: winNum)
                default:
                    break
                }
            }
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: cb,
            userInfo: nil
        ) else {
            // 降级到 NSEvent 全局监听
            installNSEventMonitor()
            return
        }

        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap  = tap
        tapSource = src
    }

    private func tearDownTap() {
        if let src = tapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
        }
        eventTap  = nil
        tapSource = nil
    }

    private func installNSEventMonitor() {
        guard nsEventMonitor == nil else { return }
        nsEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            Task { @MainActor [weak self] in self?.onMouseUp(windowNumber: 0) }
        }
    }

    // MARK: - 选区读取主逻辑（用 mouseDown 启动触控板重试）

    private var activeGestureToken: UUID?

    private func isInsideOurApp(windowNumber: Int64) -> Bool {
        // 窗口归属硬判定：属于本进程的窗口一律不弹窗
        if windowNumber != 0, isOurWindow(windowNumber: windowNumber) { return true }
        // 兜底：能映射到 NSWindow 也视为应用内
        if windowNumber != 0, NSApplication.shared.window(withWindowNumber: Int(windowNumber)) != nil { return true }

        // 进一步：鼠标落点在本 app 任意可见窗口范围内
        let mouse = NSEvent.mouseLocation
        return NSApplication.shared.windows.contains(where: { $0.isVisible && $0.frame.contains(mouse) })
    }

    // 选择开始：从 down 起启动 2.2 秒重试窗口（覆盖触控板长按拖动）
    private func onMouseDown(windowNumber: Int64) {
        guard !suppressGlobal else { return }
        guard !isInsideOurApp(windowNumber: windowNumber) else { return }
        guard AXIsProcessTrusted() else { return }

        let token = UUID()
        activeGestureToken = token

        let delays: [TimeInterval] = [0.20, 0.40, 0.70, 1.00, 1.30, 1.60, 1.90, 2.20]
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                guard self.activeGestureToken == token else { return }
                guard !self.alreadyShownRecently else { return }
                guard AXIsProcessTrusted() else { return }

                if let text = self.readSelectedText(), !text.isEmpty {
                    self.show(text: text)
                    self.activeGestureToken = nil
                    return
                }
            }
        }
    }

    // 选择结束：即时再读一次（作为兜底）
    private func onMouseUp(windowNumber: Int64) {
        guard !suppressGlobal else { return }
        guard !isInsideOurApp(windowNumber: windowNumber) else { return }
        guard AXIsProcessTrusted() else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard !self.alreadyShownRecently else { return }
            if let text = self.readSelectedText(), !text.isEmpty {
                self.show(text: text)
                self.activeGestureToken = nil
            }
        }
    }

    private var alreadyShownRecently: Bool {
        lastShownAt.timeIntervalSinceNow > -0.6 && !lastShownText.isEmpty
    }

    // MARK: - AX 读取选中文本（不触碰剪贴板）

    private func readSelectedText() -> String? {
        let sys = AXUIElementCreateSystemWide()
        var focusRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            sys, kAXFocusedUIElementAttribute as CFString, &focusRef
        ) == .success, let focusRef else { return nil }

        let el = focusRef as! AXUIElement
        // 防止 AX 调用阻塞主线程超过 0.5 秒
        AXUIElementSetMessagingTimeout(el, 0.5)

        // 方式一：kAXSelectedTextAttribute
        var selRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            el, kAXSelectedTextAttribute as CFString, &selRef
        ) == .success {
            let str: String?
            if let s = selRef as? String                    { str = s }
            else if let a = selRef as? NSAttributedString   { str = a.string }
            else                                            { str = nil }
            let t = str?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !t.isEmpty { return t }
        }

        // 方式一补充：WebKit/部分控件只暴露 TextMarkerRange
        // 这条路径不触碰剪贴板，能覆盖 Safari / 部分富文本控件
        let markerRangeAttr = "AXSelectedTextMarkerRange" as CFString
        let stringForMarkerRangeParam = "AXStringForTextMarkerRange" as CFString
        var markerRangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, markerRangeAttr, &markerRangeRef) == .success,
           let markerRangeRef {
            var strRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                el,
                stringForMarkerRangeParam,
                markerRangeRef,
                &strRef
            ) == .success {
                let t = (strRef as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !t.isEmpty { return t }
            }
        }

        // 方式二：kAXSelectedTextRangeAttribute + kAXValueAttribute
        var rangeRef: CFTypeRef?
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
                  el, kAXSelectedTextRangeAttribute as CFString, &rangeRef
              ) == .success,
              AXUIElementCopyAttributeValue(
                  el, kAXValueAttribute as CFString, &valueRef
              ) == .success,
              let fullText = valueRef as? String
        else { return nil }

        var range = CFRange()
        guard let rv = rangeRef,
              AXValueGetValue(rv as! AXValue, .cfRange, &range),
              range.length > 0,
              range.location >= 0,
              range.location + range.length <= fullText.count
        else { return nil }

        let s = fullText.index(fullText.startIndex, offsetBy: range.location)
        let e = fullText.index(s, offsetBy: range.length)
        let t = String(fullText[s..<e]).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    // MARK: - 浮窗

    private func show(text: String) {
        guard text != lastShownText || Date().timeIntervalSince(lastShownAt) > 1.0 else { return }
        lastShownText = text
        lastShownAt   = Date()
        pendingText   = text

        floatingPanel?.close()
        floatingPanel = nil

        let w: CGFloat = 220, h: CGFloat = 46
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .hudWindow],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel             = true
        panel.level                       = .statusBar
        panel.hidesOnDeactivate           = false
        panel.isOpaque                    = false
        panel.backgroundColor             = .clear
        panel.hasShadow                   = true
        panel.titleVisibility             = .hidden
        panel.titlebarAppearsTransparent  = true
        panel.collectionBehavior          = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        let blur = NSVisualEffectView(frame: container.bounds)
        blur.material        = .hudWindow
        blur.state           = .active
        blur.wantsLayer      = true
        blur.layer?.cornerRadius  = 10
        blur.layer?.masksToBounds = true
        container.addSubview(blur)

        let icon = NSImageView(frame: NSRect(x: 10, y: 12, width: 22, height: 22))
        icon.image = NSApplication.shared.applicationIconImage
        blur.addSubview(icon)

        let btn = NSButton(title: "问 SuperMouse", target: self, action: #selector(askTapped))
        btn.bezelStyle = .rounded
        btn.frame = NSRect(x: 40, y: 8, width: w - 50, height: 30)
        blur.addSubview(btn)
        panel.contentView = container

        // 定位到鼠标上方 20pt，不超出屏幕边界
        let pt = NSEvent.mouseLocation
        if let screen = NSScreen.main {
            let vf = screen.visibleFrame
            let x  = (pt.x - w / 2).clamped(to: vf.minX ... vf.maxX - w)
            let y  = min(pt.y + 20, vf.maxY - h - 4)
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            panel.setFrameOrigin(NSPoint(x: pt.x - w / 2, y: pt.y + 20))
        }

        panel.orderFrontRegardless()
        floatingPanel = panel

        // 4 秒后自动消失
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak panel] in
            panel?.close()
        }
    }

    @objc private func askTapped() {
        floatingPanel?.close()
        floatingPanel = nil
        let text = pendingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onAskText?(text)
    }

    // MARK: - 健康检查定时器

    private func startHealthTimer() {
        healthTimer?.invalidate()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let ax = AXIsProcessTrusted()
                let im = CGPreflightListenEventAccess()
                AppStatusStore.shared.updateInteractionPermissions(
                    hasAXPermission: ax,
                    hasInputMonitoringPermission: im
                )
                // 事件监听依赖输入监控；文本读取依赖辅助功能
                if im, self.eventTap == nil, self.nsEventMonitor == nil {
                    self.tryInstallGlobalTap()
                }
                guard ax else { return }

                if let tap = self.eventTap {
                    // tap 存活检查：死掉则尝试重启，重启失败则彻底重建
                    if !CGEvent.tapIsEnabled(tap: tap) {
                        CGEvent.tapEnable(tap: tap, enable: true)
                        if !CGEvent.tapIsEnabled(tap: tap) {
                            self.tearDownTap()
                            self.tryInstallGlobalTap()
                        }
                    }
                } else if self.nsEventMonitor == nil {
                    // 既没有 tap 也没有 NSEvent 监听，重新安装
                    self.tryInstallGlobalTap()
                }
            }
        }
    }

    // MARK: - 辅助功能权限引导

    private func promptAccessibilityIfNeeded() {
        guard !AXIsProcessTrusted() else { return }
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        AXIsProcessTrustedWithOptions(opts as CFDictionary)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard !AXIsProcessTrusted() else { return }
            let alert = NSAlert()
            alert.messageText     = "SuperMouse 需要辅助功能权限"
            alert.informativeText = "请前往：系统设置 → 隐私与安全性 → 辅助功能\n找到 SuperMouse 并开启，划词功能即刻生效。"
            alert.addButton(withTitle: "去开启")
            alert.addButton(withTitle: "稍后")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(
                    URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
                )
            }
        }
    }

    // MARK: - 判断窗口归属（CoreGraphics 窗口 ownerPid）

    private func isOurWindow(windowNumber: Int64) -> Bool {
        let wid = CGWindowID(UInt32(clamping: windowNumber))
        guard let infoList = CGWindowListCopyWindowInfo([.optionIncludingWindow], wid) as? [[String: Any]],
              let info = infoList.first
        else { return false }
        let ownerPid = (info[kCGWindowOwnerPID as String] as? Int) ?? -1
        return ownerPid == Int(getpid())
    }
}

// MARK: - Comparable+clamped

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
