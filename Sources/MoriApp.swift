import AppKit

@main
@MainActor
final class MoriApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var controlWindow: NSWindow?
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let permissionLabel = NSTextField(wrappingLabelWithString: "")
    private let iconToggle = NSButton(checkboxWithTitle: "显示菜单栏图标（四个圆点）", target: nil, action: nil)
    private let shortcuts = HotKeyManager()
    private let copier = CopyController()
    private var instanceLock: InstanceLock?
    private var copyTask: Task<Void, Never>?
    private var permissionRequestInProgress = false
    private var hotKeyError: String?
    private let settingsKey = "hasOpenedControlPanel"
    private let menuKey = "showMenuBarIcon"

    static func main() {
        let app = NSApplication.shared
        let delegate = MoriApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let mode: LaunchMode
        do { mode = try LaunchMode.parse(Array(CommandLine.arguments.dropFirst())) }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(64)
        }
        if case .diagnostic(let output, let selectRegion) = mode {
            Task { @MainActor in
                do {
                    let passed = try await CaptureDiagnostics.run(outputURL: output, selectRegion: selectRegion)
                    exit(passed ? 0 : 1)
                } catch {
                    FileHandle.standardError.write(Data(("诊断失败：\(error.localizedDescription)\n").utf8))
                    exit(1)
                }
            }
            return
        }
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory,
                                                      in: .userDomainMask, appropriateFor: nil, create: true)
            instanceLock = try InstanceLock(url: support.appendingPathComponent("Mori/resident.lock"))
            guard instanceLock != nil else { NSApp.terminate(nil); return }
        } catch {
            copier.setStatus("无法启动 Mori：\(error.localizedDescription)")
            showControls()
            return
        }
        copier.onStatusChanged = { [weak self] message in
            self?.statusLabel.stringValue = message
        }
        shortcuts.onAction = { [weak self] action in
            switch action {
            case .image: self?.copy(asText: false)
            case .text: self?.copy(asText: true)
            case .fullImage: self?.copy(asText: false, region: false)
            case .controls: self?.toggleControls()
            case .quit: NSApp.terminate(nil)
            }
        }
        do { try shortcuts.register() }
        catch {
            hotKeyError = error.localizedDescription
            copier.setStatus(error.localizedDescription)
        }
        updateMenuVisibility()
        // A broken shortcut or missing permission must have a visible recovery path.
        if !UserDefaults.standard.bool(forKey: settingsKey) || !CGPreflightScreenCaptureAccess() || hotKeyError != nil {
            showControls()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showControls()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        copyTask?.cancel()
        shortcuts.unregister()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshPermissionStatus()
    }

    func applicationDidResignActive(_ notification: Notification) {
        // Unlike hidesOnDeactivate alone, ordering out also prevents this panel
        // from reappearing when the app becomes active for an unrelated reason.
        controlWindow?.orderOut(nil)
    }

    private func updateMenuVisibility() {
        // A neutral optional menu entry; no status animation or tooltip.
        let visible = UserDefaults.standard.bool(forKey: menuKey)
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        iconToggle.state = visible ? .on : .off
        guard visible else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "circle.grid.2x2.fill", accessibilityDescription: "Mori")
        let menu = NSMenu()
        menu.autoenablesItems = false
        addMenuItem("框选截图并复制    ⌃⌥⌘1", action: #selector(testImageCopy), to: menu)
        addMenuItem("复制整屏图片    ⌃⌥⌘3", action: #selector(copyFullImage), to: menu)
        addMenuItem("打开面板    ⌃⌥⌘,", action: #selector(showControls), to: menu)
        addMenuItem("退出    ⌃⌥⌘0", action: #selector(quit), to: menu)
        item.menu = menu
        statusItem = item
    }

    private func addMenuItem(_ title: String, action: Selector, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    @objc private func toggleMenu() {
        UserDefaults.standard.set(iconToggle.state == .on, forKey: menuKey)
        updateMenuVisibility()
    }

    private func copy(asText: Bool, region: Bool = true) {
        guard instanceLock != nil, !permissionRequestInProgress, copyTask == nil, !copier.busy else { return }
        let display = CaptureService.displayUnderPointer()
        if controlWindow?.isVisible == true || NSApp.isActive {
            hideControls()
        }
        copyTask = Task { @MainActor in
            defer { copyTask = nil }
            let result = await copier.copy(asText: asText, displayID: display, region: region)
            if result == .failed { showControls() }
        }
    }

    private func toggleControls() {
        guard !copier.busy else { return }
        if controlWindow?.isVisible == true && NSApp.isActive {
            hideControls()
        } else {
            showControls()
        }
    }

    @objc private func showControls() {
        guard !copier.busy else { return }
        if controlWindow == nil { createControlWindow() }
        if let hotKeyError {
            copier.setStatus("\(hotKeyError) 请退出其他使用相同快捷键的旧版应用，再重启 Mori。")
        }
        // Permission state must not overwrite the most recent capture error.
        refreshPermissionStatus()
        statusLabel.stringValue = copier.status
        UserDefaults.standard.set(true, forKey: settingsKey)
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        controlWindow?.makeKeyAndOrderFront(nil)
    }

    private func refreshPermissionStatus() {
        permissionLabel.stringValue = CGPreflightScreenCaptureAccess()
            ? "录屏权限：当前运行版本已获授权。"
            : "录屏权限：当前运行版本尚未获授权。\n系统开关已开启时，请重启；更新签名后可能需要移除旧记录并重新添加此应用。"
    }

    private func createControlWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 690),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = "Mori"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
        window.hidesOnDeactivate = true
        window.animationBehavior = .none
        // Legacy compatibility only. Modern ScreenCaptureKit can still capture
        // this panel; this setting is not a content-protection guarantee.
        window.sharingType = .none
        window.center()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        let title = label("Mori", size: 28, weight: .semibold)
        let subtitle = label("框选截图，松开即复制，⌘V 直接粘贴", size: 13)
        subtitle.textColor = .secondaryLabelColor
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(subtitle)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let installation = label("版本 \(version) · \(Bundle.main.bundlePath)", size: 11)
        installation.textColor = .secondaryLabelColor
        stack.addArrangedSubview(installation)
        let separator = NSBox()
        separator.boxType = .separator
        stack.addArrangedSubview(separator)
        let keys = label("⌃⌥⌘1    框选并复制图片（默认）\n⌃⌥⌘2    框选并识别文字\n⌃⌥⌘3    复制整屏图片\n⌃⌥⌘,    打开 / 收起面板\n⌃⌥⌘0    退出", size: 14)
        keys.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        stack.addArrangedSubview(keys)
        permissionLabel.font = .systemFont(ofSize: 12)
        permissionLabel.textColor = .secondaryLabelColor
        permissionLabel.preferredMaxLayoutWidth = 472
        stack.addArrangedSubview(permissionLabel)
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.preferredMaxLayoutWidth = 472
        statusLabel.heightAnchor.constraint(equalToConstant: 60).isActive = true
        stack.addArrangedSubview(statusLabel)
        let permissions = button("屏幕录制授权…", action: #selector(requestPermission))
        let testCopy = button("框选截图并复制", action: #selector(testImageCopy))
        let check = button("检查复制结果", action: #selector(checkClipboard))
        let actions = NSStackView(views: [permissions, testCopy, check])
        actions.spacing = 12
        stack.addArrangedSubview(actions)
        iconToggle.target = self
        iconToggle.action = #selector(toggleMenu)
        iconToggle.state = statusItem == nil ? .off : .on
        stack.addArrangedSubview(iconToggle)
        let help = label("在鼠标所在屏幕拖动框选，松开自动复制；Esc 或右键取消。复制后按 ⌘V 粘贴到聊天、备忘录等支持图片的应用。\niPhone 和 Mac 需使用同一 Apple 账户，并开启 Wi-Fi、蓝牙及接力。", size: 12)
        help.textColor = .secondaryLabelColor
        stack.addArrangedSubview(help)
        let limits = label("系统仍可显示权限和隐私提示；应用仍可在活动监视器中找到。", size: 12)
        limits.textColor = .secondaryLabelColor
        stack.addArrangedSubview(limits)
        let close = button("收起面板", action: #selector(hideControls))
        testCopy.keyEquivalent = "\r"
        let bottom = NSStackView(views: [button("退出", action: #selector(quit)), close])
        bottom.spacing = 12
        stack.addArrangedSubview(bottom)
        window.contentView?.addSubview(stack)
        if let content = window.contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
                stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
                stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -20)
            ])
            for view in [subtitle, separator, keys, permissionLabel, statusLabel, help, limits] {
                view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
        controlWindow = window
    }

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.preferredMaxLayoutWidth = 472
        return field
    }

    private func button(_ title: String, action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }

    @objc private func hideControls() {
        controlWindow?.orderOut(nil)
        NSApp.hide(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hideControls()
        return false
    }

    @objc private func requestPermission() {
        guard !permissionRequestInProgress else { return }
        permissionRequestInProgress = true
        defer {
            permissionRequestInProgress = false
            refreshPermissionStatus()
        }
        if CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() {
            copier.setStatus("已授权。收起面板后按 ⌃⌥⌘1 框选复制图片，或按 ⌃⌥⌘2 框选复制文字。")
            return
        }
        copier.setStatus("请在“录屏与系统录音”中开启 Mori，然后退出并重新打开。")
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func copyFullImage() { copy(asText: false, region: false) }

    @objc private func testImageCopy() { copy(asText: false) }

    @objc private func checkClipboard() {
        statusLabel.stringValue = copier.clipboardDescription()
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
