import SwiftUI
import AppKit
import Sparkle
import Carbon.HIToolbox

// MARK: - 全局热键（默认 ⌘⇧V 呼出/隐藏面板；改键改 register 默认参数）
enum HotKeyCenter {
    static var onToggle: (() -> Void)?
    static private(set) var currentKey: UInt32 = UInt32(kVK_ANSI_V)
    static private(set) var currentMods: UInt32 = UInt32(cmdKey | shiftKey)
    private static var hotKeyRef: EventHotKeyRef?
    private static var eventHandler: EventHandlerRef?
    private static var installed = false

    // C 函数指针不能捕获上下文，处理器提为显式 @convention(c) 常量
    private static let handler: @convention(c) (EventHandlerCallRef?, EventRef?, UnsafeMutableRawPointer?) -> OSStatus = { _, _, _ in
        DispatchQueue.main.async { HotKeyCenter.onToggle?() }
        return noErr
    }

    /// 注册并覆盖旧热键。返回是否成功；失败时旧热键已清除，调用方可回退默认
    @discardableResult
    static func register(keyCode: UInt32, modifiers: UInt32) -> Bool {
        if !installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            guard InstallEventHandler(GetApplicationEventTarget(), handler, 1, &spec, nil, &eventHandler) == noErr else { return false }
            installed = true
        }
        if let old = hotKeyRef { UnregisterEventHotKey(old); hotKeyRef = nil }
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x434C_4652), id: 1) // 'CLFR'
        let ok = RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref) == noErr
        if ok { hotKeyRef = ref; currentKey = keyCode; currentMods = modifiers }
        return ok
    }
}

// MARK: - 主界面（页签：收藏 / 历史 + 钉住开关 + 轻提示）
struct RootView: View {
    @ObservedObject var store: Store
    @ObservedObject var history: ClipboardHistory
    @ObservedObject var manager: ClipboardManager
    @ObservedObject var updateState: UpdateState
    var setPinned: (Bool) -> Void
    var onHotKeyChange: (UInt32, UInt32) -> Bool
    var onHideAndPaste: () -> Bool
    var onCheckForUpdates: () -> Void

    @AppStorage("ClipBarPinned") private var pinned = true
    @AppStorage("ClipBarHistoryWidth") private var historyWidth: Double = Double(defaultHistoryWidth)
    @State private var favText: String?
    @State private var favImg: String?
    @State private var toast: String?
    @State private var showSettings = false
    @State private var showHistory = true
    @State private var dragStartHistoryWidth: CGFloat?

    static let defaultHistoryWidth: CGFloat = 300
    static let minHistoryWidth: CGFloat = 200
    static let minFavoritesWidth: CGFloat = 360
    static let dividerWidth: CGFloat = 7

    /// 将历史栏宽度限制在 `[minHistoryWidth, totalWidth - minFavoritesWidth - dividerWidth]` 内
    static func clampedHistoryWidth(_ proposed: CGFloat, totalWidth: CGFloat) -> CGFloat {
        let maxHistory = max(minHistoryWidth, totalWidth - minFavoritesWidth - dividerWidth)
        return min(max(proposed, minHistoryWidth), maxHistory)
    }

    struct FavSheet: Identifiable {
        let id = UUID()
        let text: String?
        let img: String?
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { showHistory.toggle() } label: { Image(systemName: "sidebar.right") }
                    .buttonStyle(.plain)
                    .help(showHistory ? "隐藏历史栏" : "显示历史栏")
                Spacer()
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.plain)
                    .help("设置（快捷键 / 历史条数）")
                Button {
                    pinned.toggle()
                } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                }
                .buttonStyle(.plain)
                .help(pinned ? "固定在最前（点击取消固定）" : "取消固定（窗口可被遮挡，快捷键可唤出）")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .buttonStyle(.plain)
                    .help("退出 ClipBar")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .sheet(isPresented: $showSettings) {
                SettingsSheet(
                    history: history,
                    updateState: updateState,
                    applyHotKey: onHotKeyChange,
                    onCheckForUpdates: onCheckForUpdates
                ) { showSettings = false }
            }

            Divider()

            GeometryReader { proxy in
                let currentHistoryWidth = Self.clampedHistoryWidth(CGFloat(historyWidth), totalWidth: proxy.size.width)
                HStack(spacing: 0) {
                    FavoritesView(store: store, onNotify: { notify($0) }, onCopyPaste: {
                        if !onHideAndPaste() {
                            notify("请在「系统设置 → 隐私与安全性 → 辅助功能」中授权 ClipBar")
                        }
                    })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if showHistory {
                        SplitDivider(
                            onDrag: { translation in
                                let start = dragStartHistoryWidth ?? currentHistoryWidth
                                if dragStartHistoryWidth == nil { dragStartHistoryWidth = start }
                                // 历史栏在右侧：向左拖（translation < 0）历史栏变宽，向右拖变窄
                                let next = Self.clampedHistoryWidth(start - translation, totalWidth: proxy.size.width)
                                historyWidth = Double(next)
                            },
                            onDragEnd: {
                                dragStartHistoryWidth = nil
                            }
                        )
                        HistoryView(
                            history: history,
                            onRequestFavText: { favText = $0 },
                            onRequestFavImg: { favImg = $0 },
                            onDidCopyEntry: { manager.markHistoryCopy(entryId: $0.id) },
                            onPasteEntry: { _ in
                                if !onHideAndPaste() {
                                    notify("请在「系统设置 → 隐私与安全性 → 辅助功能」中授权 ClipBar")
                                }
                            },
                            onNotify: { notify($0) }
                        )
                        .frame(width: currentHistoryWidth)
                    }
                }
            }
        }
        .frame(minWidth: 940, minHeight: 500)
        .onChange(of: pinned) { p in setPinned(p) } // 设置面板/图钉两处改动都从这里同步到窗口层级
        .overlay(alignment: .bottom) {
            if let t = toast {
                Text(t)
                    .font(.system(size: 12))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 14)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: toast)
        .task(id: toast) {
            if toast != nil {
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                toast = nil
            }
        }
        .sheet(item: Binding(
            get: { favText != nil || favImg != nil ? FavSheet(text: favText, img: favImg) : nil },
            set: { if $0 == nil { favText = nil; favImg = nil } }
        )) { s in
            if let t = s.text {
                TextItemSheet(store: store, state: TextDialogState(editing: nil, initialText: t)) {
                    favText = nil
                    notify("已收藏")
                }
            } else if let i = s.img {
                ImgSheet(store: store, state: ImgDialogState(src: i, editing: nil)) {
                    favImg = nil
                    notify("已收藏")
                }
            }
        }
    }

    private func notify(_ s: String) {
        toast = s
    }
}

// MARK: - 可拖动分栏分割线
private struct SplitDivider: View {
    var onDrag: (CGFloat) -> Void
    var onDragEnd: () -> Void

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var cursorPushed = false

    var body: some View {
        let active = isHovering || isDragging
        ZStack {
            Rectangle()
                .fill(active ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor))
                .frame(width: active ? 2 : 1)
        }
        .frame(width: RootView.dividerWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            updateCursor()
        }
        .onDisappear {
            if cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                        updateCursor()
                    }
                    onDrag(value.translation.width)
                }
                .onEnded { _ in
                    isDragging = false
                    updateCursor()
                    onDragEnd()
                }
        )
    }

    private func updateCursor() {
        let shouldShow = isHovering || isDragging
        if shouldShow && !cursorPushed {
            NSCursor.resizeLeftRight.push()
            cursorPushed = true
        } else if !shouldShow && cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}

// MARK: - App 入口：状态栏图标 + 悬浮面板 + 全局热键
@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    /// @main 打在 NSApplicationDelegate 子类上不会自动接线 delegate，必须显式启动：
    /// 否则进程活着但 didFinishLaunching 永不执行 → 无图标/无面板/无监控（僵尸进程）
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory) // 无 Dock 图标（LSUIElement 双保险）
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    private let store = Store()
    private let updateState = UpdateState()
    /// Sparkle 自动更新：启动即初始化（startingUpdater: true 读取 Info.plist 的 SUFeedURL）
    private lazy var updaterController = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: updateState, userDriverDelegate: nil)
    private let history = ClipboardHistory()
    private let manager = ClipboardManager()
    private var panel: NSPanel!
    private var statusItem: NSStatusItem?
    private var keyMonitor: Any?
    private var spaceObserver: Any?
    private var previousApp: NSRunningApplication?
    private var appActivateObserver: Any?
    /// 用户意图的面板可见性；切换空间时系统会把 canJoinAllSpaces 的隐藏面板
    /// 重新挂到新 Space（进入全屏必触发），据此把它压回去
    private var panelShouldBeVisible = true
    private var didPromptAccessibility = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        manager.history = history
        manager.start()
        let savedCode = UInt32(UserDefaults.standard.object(forKey: "ClipBarHotKeyCode") as? Int ?? 9)
        let savedMods = UInt32(UserDefaults.standard.object(forKey: "ClipBarHotKeyMods") as? Int ?? 768)
        if !HotKeyCenter.register(keyCode: savedCode, modifiers: savedMods) {
            _ = HotKeyCenter.register(keyCode: 9, modifiers: 768) // 回退默认 ⌘⇧V
        }
        setupStatusItem()
        setupPanel()
        installCmdWClose()
        installEditMenu()
        installSpaceGuard()
        installPreviousAppTracker()
        updateState.attach(updater: updaterController.updater)
        updateState.onStatusChange = { [weak self] in self?.refreshCheckUpdateTitle() }
        updateState.refreshLatestVersion(force: true)
        HotKeyCenter.onToggle = { [weak self] in self?.togglePanel() }
        DispatchQueue.main.async { [weak self] in
            self?.bringToFront() // 首次启动展示面板
        }
    }

    /// LSUIElement 无菜单栏、缺 Edit 菜单，文本框的 ⌘C/⌘V/⌘X/⌘A 无处派发；补一个隐藏主菜单
    private func installEditMenu() {
        let main = NSMenu()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let item = NSMenuItem()
        item.submenu = edit
        main.addItem(item)
        NSApp.mainMenu = main
    }

    /// ⌘W 关闭面板（accessory 应用无菜单栏，没有系统级 ⌘W 入口，本地监听实现）；只关窗口不退出
    private func installCmdWClose() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            // 13 = kVK_ANSI_W；面板为 key 时拦截
            if ev.keyCode == 13, ev.modifierFlags.contains(.command), self?.panel.isKeyWindow == true {
                self?.panel.orderOut(nil)
                self?.panelShouldBeVisible = false
                return nil
            }
            return ev
        }
    }

    /// 隐藏状态下切空间（如 Chrome 视频进全屏）时系统会把面板重新显示出来，监听后压回
    private func installSpaceGuard() {
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, !self.panelShouldBeVisible, self.panel.isVisible else { return }
            self.panel.orderOut(nil)
        }
    }

    private func installPreviousAppTracker() {
        appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            self?.previousApp = app
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 已在运行时再次双击/激活 → 弹出面板（LSUIElement 无 Dock 图标，否则看起来像“打不开”）
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        bringToFront()
        return true
    }

    func windowWillClose(_ notification: Notification) {
        panelShouldBeVisible = false
    }

    private var showMenuItem: NSMenuItem?
    private var checkUpdateMenuItem: NSMenuItem?

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "ClipBar")
        let menu = NSMenu()
        menu.delegate = self
        let show = NSMenuItem(title: "显示主窗口", action: #selector(showPanel), keyEquivalent: "")
        show.target = self
        showMenuItem = show
        refreshShowTitle()
        menu.addItem(show)
        menu.addItem(.separator())
        // 检查中/安装中 Sparkle 会通过菜单项校验自动置灰
        let checkUpdate = NSMenuItem(title: "检查更新", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
        checkUpdate.target = updaterController
        checkUpdateMenuItem = checkUpdate
        refreshCheckUpdateTitle()
        menu.addItem(checkUpdate)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 ClipBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu // 点击图标弹菜单（比 button action 更可靠）
        statusItem = item
    }

    @objc private func showPanel() {
        DispatchQueue.main.async { [weak self] in
            self?.bringToFront()
        }
    }

    private func refreshShowTitle() {
        showMenuItem?.title = "显示主窗口（\(hotKeyDisplay(HotKeyCenter.currentKey, HotKeyCenter.currentMods))）"
    }

    private func refreshCheckUpdateTitle() {
        checkUpdateMenuItem?.title = updateState.menuItemTitle
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateState.refreshLatestVersion()
        refreshCheckUpdateTitle()
    }

    private func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        updateState.refreshLatestVersion(force: true)
        updaterController.checkForUpdates(nil)
    }

    /// 保存并即时重注册热键；同步菜单标题。返回是否注册成功
    private func applyHotKeyChange(code: UInt32, mods: UInt32) -> Bool {
        guard HotKeyCenter.register(keyCode: code, modifiers: mods) else { return false }
        UserDefaults.standard.set(Int(code), forKey: "ClipBarHotKeyCode")
        UserDefaults.standard.set(Int(mods), forKey: "ClipBarHotKeyMods")
        refreshShowTitle()
        return true
    }

    private func setupPanel() {
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 560),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        p.title = "ClipBar"
        // 启动时按存储的悬停设置设层级；onChange 只在值变化时触发，首帧不会同步到面板
        let pinned = UserDefaults.standard.object(forKey: "ClipBarPinned") as? Bool ?? true
        p.level = pinned ? .floating : .normal
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.delegate = self
        p.setFrameAutosaveName("ClipBarPanel")
        p.center()
        let root = RootView(store: store, history: history, manager: manager, updateState: updateState, setPinned: { [weak self] pinned in
            self?.panel.level = pinned ? .floating : .normal
        }, onHotKeyChange: { [weak self] code, mods in
            self?.applyHotKeyChange(code: code, mods: mods) ?? false
        }, onHideAndPaste: { [weak self] in
            self?.hideAndPaste() ?? false
        }, onCheckForUpdates: { [weak self] in
            self?.checkForUpdates()
        })
        p.contentView = NSHostingView(rootView: root)
        panel = p
    }

    /// 唤出面板：先激活应用，否则未激活 accessory 应用的普通层级窗口抬不到其他应用之上
    private func bringToFront() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = front
        }
        store.reloadBoundIfNeeded()
        panelShouldBeVisible = true
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate(ignoringOtherApps: true)
        if panel.isMiniaturized { panel.deminiaturize(nil) }
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
    }

    /// 隐藏面板、将焦点交回上一个应用并模拟 ⌘V 粘贴
    private func hideAndPaste() -> Bool {
        if !isAccessibilityTrusted(prompt: !didPromptAccessibility) {
            didPromptAccessibility = true
            return false
        }
        didPromptAccessibility = false
        panel.orderOut(nil)
        panelShouldBeVisible = false
        if NSApp.isActive { NSApp.hide(nil) }
        if let app = previousApp, !app.isTerminated {
            if #available(macOS 14.0, *) {
                app.activate()
            } else {
                app.activate(options: .activateIgnoringOtherApps)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            _ = sendCommandV()
        }
        return true
    }

    @objc private func togglePanel() {
        if panel.isVisible {
            panel.orderOut(nil)
            panelShouldBeVisible = false
        } else {
            bringToFront()
        }
    }
}
