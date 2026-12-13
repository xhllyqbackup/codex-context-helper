import AppKit
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: AppController!
    func applicationDidFinishLaunching(_ notification: Notification) {
        func argument(_ name: String) -> String? {
            let arguments = CommandLine.arguments
            guard let i = arguments.firstIndex(of: name), arguments.indices.contains(i + 1) else { return nil }
            return arguments[i + 1]
        }
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        // A separately signed development fixture bundle may specify isolated launch paths.
        // The distributable Info.plist does not contain this key.
        let fixture = Bundle.main.object(forInfoDictionaryKey: "ContextHelperDevelopmentFixture") as? [String: String] ?? [:]
        let config = (argument("--config") ?? fixture["config"]).map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent("config.toml")
        let cache = argument("--cache").map { URL(fileURLWithPath: $0) }
        let preferences = (argument("--preferences") ?? fixture["preferences"]).map { URL(fileURLWithPath: $0) }
        L.load(preferences: preferences ?? L.defaultPreferences)
        installController(config: config, cache: cache, preferences: preferences) 
    }
    func installController(config: URL, cache: URL?, preferences: URL?) {
        let previous = controller
        controller = AppController(config: config, cache: cache, preferences: preferences)
        controller.onLanguageChange = { [weak self] in
            guard let self = self, let old = self.controller else { return }
            self.installController(config: old.configURL, cache: old.cacheURL, preferences: old.preferencesURL)
        }
        ContextHelperMain.configureMenu(NSApp)
        controller.buildWindow()
        controller.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        controller.loadAsync()
        previous?.window.delegate = nil
        previous?.window.close()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if controller != nil && !controller.windowShouldClose(controller.window) { return .terminateCancel }
        return .terminateNow
    }
}

@main
struct ContextHelperMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
    static func configureMenu(_ app: NSApplication) {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L.text("关于 Codex 上下文调整助手", "About Codex Context Helper"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L.text("退出 Codex 上下文调整助手", "Quit Codex Context Helper"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let editItem = NSMenuItem()
        editItem.title = L.text("编辑", "Edit")
        let edit = NSMenu(title: L.text("编辑", "Edit"))
        for (title, action, key) in [(L.text("撤销", "Undo"), "undo:", "z"), (L.text("剪切", "Cut"), "cut:", "x"), (L.text("复制", "Copy"), "copy:", "c"), (L.text("粘贴", "Paste"), "paste:", "v"), (L.text("全选", "Select All"), "selectAll:", "a")] { edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key) }
        editItem.submenu = edit
        menu.addItem(editItem)
        app.mainMenu = menu
    }
}
