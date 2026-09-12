import SwiftUI
import AppKit

@main
struct MacOSTSKMGRApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var commandState = FinderBarCommandState.shared

    var body: some Scene {
        WindowGroup {
            RootWindowView()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 860)
        .commands {
            FinderBarAppInfoCommands()
            FinderBarSystemCommands()
            FinderBarWindowCommands()
            // CommandMenu caches its native title; changing language must replace its identity.
            if commandState.language == .chinese {
                FinderBarCustomMenuCommands()
            } else {
                FinderBarCustomMenuCommands()
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?

    private var finderBarLanguage = AppLanguage.defaultFromSystem()
    private var finderBarCompactMode = true
    private var menuUpdateScheduled = false
    private var menuLanguageNeedsRebuild = false

    override init() {
        super.init()
        Self.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.windows.forEach(configure(window:))
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(menuDidAddItem),
            name: NSMenu.didAddItemNotification,
            object: nil
        )
        for name in [
            NSMenu.didRemoveItemNotification,
            NSMenu.didChangeItemNotification,
            NSMenu.didBeginTrackingNotification,
            NSApplication.didBecomeActiveNotification
        ] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(menuNeedsUpdate),
                name: name,
                object: nil
            )
        }
        // Match persisted compact mode (@AppStorage("compact_mode")); do not force true on every launch.
        let compactMode = UserDefaults.standard.object(forKey: "compact_mode") as? Bool ?? true
        DispatchQueue.main.async {
            self.updateFinderBarMenuVisibility(
                isCompactMode: compactMode,
                language: .defaultFromSystem()
            )
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Bring the window back after "Hide when minimized" ordered it out.
        for window in sender.windows {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func updateFinderBarMenuVisibility(isCompactMode: Bool, language: AppLanguage) {
        finderBarCompactMode = isCompactMode
        menuLanguageNeedsRebuild = menuLanguageNeedsRebuild || finderBarLanguage != language
        finderBarLanguage = language
        applyFinderBarMenuVisibility()
        scheduleMenuUpdate()
    }

    private func applyFinderBarMenuVisibility() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let language = finderBarLanguage
        localizeSystemMenuBar(mainMenu, language: language)
        let items = mainMenu.items
        let viewMenus = items.filter(isSystemViewMenuCandidate)
        let redundantViewMenu = viewMenus.count > 1 ? viewMenus.first : nil
        for (index, item) in items.enumerated() {
            let isPlaceholderMenu = item.title == "Format" || item.title == "格式"
            let isDuplicateSystemView = item === redundantViewMenu
            item.isHidden = isPlaceholderMenu || (finderBarCompactMode && index > 0)
                || isDuplicateSystemView
        }
        mainMenu.update()
    }

    @objc private func menuDidAddItem(_ notification: Notification) {
        scheduleMenuUpdate()
    }

    @objc private func menuNeedsUpdate(_ notification: Notification) {
        scheduleMenuUpdate()
    }

    private func scheduleMenuUpdate() {
        guard !menuUpdateScheduled else { return }
        menuUpdateScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            applyFinderBarMenuVisibility()
            if menuLanguageNeedsRebuild, let menu = NSApp.mainMenu {
                menuLanguageNeedsRebuild = false
                // Keep the application menu installed: reinstalling it resets its name
                // from CFBundleName. Only rebuild the other menu-bar entries.
                for (index, item) in menu.items.enumerated() where index > 0 {
                    menu.removeItem(item)
                    menu.insertItem(item, at: index)
                }
                menu.update()
            }
            menuUpdateScheduled = false
        }
    }

    private func localizeSystemMenuBar(_ mainMenu: NSMenu, language: AppLanguage) {
        let appName = language.text("任务管理器", "Task Manager")

        // ponytail: this utility has no text-formatting commands; remove SwiftUI's empty placeholder menu.
        for item in mainMenu.items where item.title == "Format" || item.title == "格式" {
            item.isHidden = true
        }

        let commandMenus = mainMenu.items.filter(isFinderBarCommandMenu)
        for item in mainMenu.items {
            if commandMenus.contains(where: { $0 === item }) {
                localizeFinderBarCommandMenu(item, language: language)
            } else if isSystemViewMenuCandidate(item), commandMenus.contains(where: isFinderBarViewMenu) {
                // The app already provides its own View menu.
                item.isHidden = true
            } else if item.title == "Window" || item.title == "窗口" {
                setMenuItemTitle(item, language.text("窗口", "Window"))
                localizeWindowMenu(item.submenu, language: language, appName: appName)
            } else if item.title == "Help" || item.title == "帮助" {
                setMenuItemTitle(item, language.text("帮助", "Help"))
                localizeHelpMenu(item.submenu, language: language, appName: appName)
            }
        }

        guard let appMenuItem = mainMenu.items.first(where: isApplicationMenu) else { return }
        setMenuItemTitle(appMenuItem, appName)
        for item in appMenuItem.submenu?.items ?? [] {
            switch item.title {
            case "Services", "服务":
                setMenuItemTitle(item, language.text("服务", "Services"))
            case "Hide Others", "隐藏其他":
                setMenuItemTitle(item, language.text("隐藏其他", "Hide Others"))
            case "Show All", "显示全部":
                setMenuItemTitle(item, language.text("显示全部", "Show All"))
            case "Quit and Keep Windows", "退出并保留窗口":
                setMenuItemTitle(item, language.text("退出并保留窗口", "Quit and Keep Windows"))
            default:
                if item.title.hasPrefix("Hide ") || item.title.hasPrefix("隐藏 ") {
                    setMenuItemTitle(item, language.text("隐藏 \(appName)", "Hide \(appName)"))
                } else if item.title.hasPrefix("Quit ") || item.title.hasPrefix("退出 ") {
                    setMenuItemTitle(item, language.text("退出 \(appName)", "Quit \(appName)"))
                } else if item.title.hasPrefix("About ") || item.title.hasPrefix("关于 ") {
                    setMenuItemTitle(item, language.text("关于 \(appName)", "About \(appName)"))
                }
            }
        }
    }

    private func isFinderBarCommandMenu(_ item: NSMenuItem) -> Bool {
        if item.title == "File" || item.title == "文件" || item.title == "Options" || item.title == "选项" {
            return true
        }
        return isFinderBarViewMenu(item)
    }

    private func isFinderBarViewMenu(_ item: NSMenuItem) -> Bool {
        guard item.title == "View" || item.title == "查看" else { return false }
        return item.submenu?.items.contains {
            $0.title == "Refresh now" || $0.title == "立即刷新"
        } == true
    }

    private func localizeFinderBarCommandMenu(_ item: NSMenuItem, language: AppLanguage) {
        let translations: [(String, String)] = [
            ("文件", "File"),
            ("选项", "Options"),
            ("查看", "View"),
            ("运行新任务", "Run new task"),
            ("退出", "Exit"),
            ("置于顶层", "Always on top"),
            ("最小化时隐藏", "Hide when minimized"),
            ("语言", "Language"),
            ("菜单风格", "Menu style"),
            ("温度单位", "Temperature unit"),
            ("中文", "Chinese"),
            ("Windows NT 风格", "Windows NT Style"),
            ("macOS 26 风格", "macOS 26 Style"),
            ("摄氏度°C", "Celsius °C"),
            ("华氏度°F", "Fahrenheit °F"),
            ("立即刷新", "Refresh now"),
            ("更新速度", "Update speed"),
            ("高(H)", "High(H)"),
            ("正常(N)", "Normal(N)"),
            ("低(L)", "Low(L)"),
            ("已暂停(P)", "Paused(P)"),
            ("全部展开", "Expand all"),
            ("全部折叠", "Collapse all")
        ]
        let localizedTitle = { (title: String) -> String? in
            guard let pair = translations.first(where: { $0.0 == title || $0.1 == title }) else { return nil }
            return language.text(pair.0, pair.1)
        }

        if let title = localizedTitle(item.title) {
            setMenuItemTitle(item, title)
        }
        for menuItem in item.submenu?.items ?? [] {
            if let title = localizedTitle(menuItem.title) {
                setMenuItemTitle(menuItem, title)
            }
            for child in menuItem.submenu?.items ?? [] {
                if let title = localizedTitle(child.title) {
                    setMenuItemTitle(child, title)
                }
            }
        }
    }

    private func setMenuItemTitle(_ item: NSMenuItem, _ title: String) {
        if item.title != title { item.title = title }
        // Do not override accessibility labels: they can mask a stale visible menu title.
        if let submenu = item.submenu, submenu.title != title { submenu.title = title }
    }

    private func isApplicationMenu(_ item: NSMenuItem) -> Bool {
        item.submenu?.items.contains {
            $0.title.hasPrefix("About ") || $0.title.hasPrefix("关于 ")
        } == true
    }

    private func isSystemViewMenuCandidate(_ item: NSMenuItem) -> Bool {
        item.title == "View" || item.title == "查看"
    }

    private func localizeWindowMenu(_ menu: NSMenu?, language: AppLanguage, appName: String) {
        guard let menu else { return }
        let translations: [String: String] = language.isChinese ? [
            "Fill": "填充",
            "Center": "居中",
            "Move & Resize": "移动与调整大小",
            "Full Screen Tile": "全屏幕拼贴",
            "Remove Window from Set": "从组中移除窗口",
            "Close": "关闭",
            "Close All": "全部关闭",
            "Show Previous Tab": "显示上一个标签页",
            "Show Next Tab": "显示下一个标签页",
            "Move Tab to New Window": "将标签页移到新窗口",
            "Merge All Windows": "合并所有窗口",
            appName: appName
        ] : [
            "填充": "Fill",
            "居中": "Center",
            "移动与调整大小": "Move & Resize",
            "全屏平铺": "Full Screen Tile",
            "全屏幕拼贴": "Full Screen Tile",
            "从窗口组中移除": "Remove Window from Set",
            "从组中移除窗口": "Remove Window from Set",
            "关闭": "Close",
            "全部关闭": "Close All",
            "显示上一个标签页": "Show Previous Tab",
            "显示下一个标签页": "Show Next Tab",
            "将标签页移到新窗口": "Move Tab to New Window",
            "合并所有窗口": "Merge All Windows",
            "任务管理器": appName
        ]
        for item in menu.items {
            if let title = translations[item.title] {
                setMenuItemTitle(item, title)
            } else if item.title == "任务管理器" || item.title == "Task Manager" {
                setMenuItemTitle(item, appName)
            }
        }
    }

    private func localizeHelpMenu(_ menu: NSMenu?, language: AppLanguage, appName: String) {
        guard let menu else { return }
        for item in menu.items where item.title.contains("Feedback") || item.title.contains("反馈") {
            setMenuItemTitle(item, language.text("向 Apple 发送 \(appName)反馈", "Send \(appName) Feedback to Apple"))
        }
    }

    private func configure(window: NSWindow) {
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.toolbarStyle = .unifiedCompact
    }
}

struct FinderBarAppInfoCommands: Commands {
    @ObservedObject private var commandState = FinderBarCommandState.shared

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(commandState.language.text("关于 任务管理器", "About Task Manager")) {
                post(.showAbout)
            }
        }
    }

    private func post(_ command: FinderBarCommand, value: String? = nil) {
        var userInfo: [String: Any] = ["command": command.rawValue]
        if let value {
            userInfo["value"] = value
        }
        NotificationCenter.default.post(name: .finderBarCommandTriggered, object: nil, userInfo: userInfo)
    }
}

struct FinderBarSystemCommands: Commands {
    @ObservedObject private var commandState = FinderBarCommandState.shared

    var body: some Commands {
        CommandGroup(replacing: .appVisibility) {
            Button(commandState.language.text("隐藏 任务管理器", "Hide Task Manager")) { NSApp.hide(nil) }
                .keyboardShortcut("h")
            Button(commandState.language.text("隐藏其他", "Hide Others")) { NSApp.hideOtherApplications(nil) }
                .keyboardShortcut("h", modifiers: [.command, .option])
            Button(commandState.language.text("显示全部", "Show All")) { NSApp.unhideAllApplications(nil) }
        }
        CommandGroup(replacing: .appTermination) {
            Button(commandState.language.text("退出 任务管理器", "Quit Task Manager")) { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        CommandGroup(replacing: .newItem) { }
        CommandGroup(replacing: .undoRedo) { }
        CommandGroup(replacing: .pasteboard) { }
        CommandGroup(replacing: .textEditing) { }
        CommandGroup(replacing: .textFormatting) { }
        CommandGroup(replacing: .toolbar) { }
        CommandGroup(replacing: .sidebar) { }
    }
}

struct FinderBarWindowCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .windowSize) { }
        CommandGroup(replacing: .windowList) { }
        CommandGroup(replacing: .windowArrangement) { }
        CommandGroup(replacing: .help) { }
    }
}

struct FinderBarCustomMenuCommands: Commands {
    @ObservedObject private var commandState = FinderBarCommandState.shared

    var body: some Commands {
        if !commandState.compactMode {
            CommandMenu(commandState.language.text("文件", "File")) {
                Button(commandState.language.text("运行新任务", "Run new task")) {
                    post(.runNewTask)
                }
                Divider()
                Button(commandState.language.text("退出", "Exit")) {
                    post(.quitApp)
                }
            }

            CommandMenu(commandState.language.text("选项", "Options")) {
                Button {
                    post(.toggleAlwaysOnTop)
                } label: {
                    checkmarkLabel(
                        commandState.language.text("置于顶层", "Always on top"),
                        checked: commandState.alwaysOnTop
                    )
                }
                Button {
                    post(.toggleHideWhenMinimized)
                } label: {
                    checkmarkLabel(
                        commandState.language.text("最小化时隐藏", "Hide when minimized"),
                        checked: commandState.hideWhenMinimized
                    )
                }
                Divider()
                Menu(commandState.language.text("语言", "Language")) {
                    ForEach(AppLanguage.allCases) { language in
                        Button {
                            post(.setLanguage, value: language.rawValue)
                        } label: {
                            checkmarkLabel(
                                language == .chinese
                                    ? commandState.language.text("中文", "Chinese")
                                    : "English",
                                checked: commandState.language == language
                            )
                        }
                    }
                }
                Menu(commandState.language.text("菜单风格", "Menu style")) {
                    ForEach(MenuVisualStyle.allCases) { style in
                        Button {
                            post(.setMenuVisualStyle, value: style.rawValue)
                        } label: {
                            checkmarkLabel(style.title(in: commandState.language), checked: commandState.menuVisualStyle == style)
                        }
                    }
                }
                Menu(commandState.language.text("温度单位", "Temperature unit")) {
                    ForEach(TemperatureUnit.allCases) { unit in
                        Button {
                            post(.setTemperatureUnit, value: unit.rawValue)
                        } label: {
                            checkmarkLabel(unit.title(in: commandState.language), checked: commandState.temperatureUnit == unit)
                        }
                    }
                }
            }

            CommandMenu(commandState.language.text("查看", "View")) {
                Button(commandState.language.text("立即刷新", "Refresh now")) {
                    post(.refreshNow)
                }
                Menu(commandState.language.text("更新速度", "Update speed")) {
                    ForEach(RefreshSpeedOption.allCases) { option in
                        Button {
                            post(.setRefreshSpeed, value: option.rawValue)
                        } label: {
                            checkmarkLabel(option.title(in: commandState.language), checked: commandState.refreshSpeed == option)
                        }
                    }
                }
                Divider()
                Button(commandState.language.text("全部展开", "Expand all")) {
                    post(.expandAll)
                }
                Button(commandState.language.text("全部折叠", "Collapse all")) {
                    post(.collapseAll)
                }
            }
        }
    }

    @ViewBuilder
    private func checkmarkLabel(_ title: String, checked: Bool) -> some View {
        if checked {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private func post(_ command: FinderBarCommand, value: String? = nil) {
        var userInfo: [String: Any] = ["command": command.rawValue]
        if let value {
            userInfo["value"] = value
        }
        NotificationCenter.default.post(name: .finderBarCommandTriggered, object: nil, userInfo: userInfo)
    }
}
