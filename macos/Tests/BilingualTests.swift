import AppKit
import Foundation

enum BilingualTests {
    static func run() throws -> Int {
        var count = 0
        func check(_ test: @autoclosure () throws -> Bool, _ name: String) throws {
            guard try test() else { throw UIError.message("Bilingual test failed: " + name) }
            count += 1
            print("PASS bilingual: " + name)
        }
        let root = PublicTestPaths.root.appendingPathComponent("ContextHelper-bilingual-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { L.english = false; try? FileManager.default.removeItem(at: root) }
        let cfg = root.appendingPathComponent("config.toml")
        let cache = root.appendingPathComponent("models_cache.json")
        let prefs = root.appendingPathComponent("prefs/preferences.json")
        let original = Data("model = \"test-model\"\n".utf8)
        try original.write(to: cfg)
        try JSONSerialization.data(withJSONObject: ["models": [["slug":"test-model","display_name":"Test model","context_window":272000,"max_context_window":872000,"visibility":"list"]]]).write(to: cache)
        L.load(preferences: prefs)
        try check(!L.english, "fresh defaults Chinese")
        let zh = AppController(config: cfg, cache: cache, preferences: prefs)
        zh.buildWindow()
        try zh.loadSynchronously()
        try check(zh.saveButton.title == "保存设置" && zh.window.title.contains("上下文"), "Chinese window and save")
        try check(zh.languagePicker.indexOfSelectedItem == 0, "Chinese selected")
        try check(zh.saveButton.isEnabled, "Chinese save enabled")
        var changes = 0
        zh.onLanguageChange = { changes += 1 }
        zh.languagePicker.selectItem(at: 1)
        zh.changeLanguage()
        try check(changes == 1 && L.english, "English switch callback")
        L.english = false
        L.load(preferences: prefs)
        try check(L.english, "English preference persists")
        let en = AppController(config: cfg, cache: cache, preferences: prefs)
        en.buildWindow()
        try en.loadSynchronously()
        try check(en.window.title.contains("Context Helper") && en.saveButton.title == "Save Settings", "English window and save")
        try check(en.saveButton.isEnabled, "English save enabled")
        try check(en.languagePicker.indexOfSelectedItem == 1, "English selected")
        try check(en.filter.itemTitles == ["All statuses","Checked","Modified","Unsaved"], "English filters")
        try check(en.scope.itemTitles[1] == "Checked models", "English batch scope")
        try check(en.table.tableColumns.last?.title == "Status", "English table header")
        try check(en.defaultLabel.stringValue.contains("Default context") && en.valueLabel.stringValue.contains("Effective budget"), "English model summary")
        try check(en.environmentItems().count == 8 && en.environmentItems()[1].contains("Runtime: OK"), "English environment checks")
        try check(L.detail("请输入数值；1K = 1,000 token。") == "Enter a number; 1K = 1,000 tokens.", "English validation error")
        try check(en.configURL == cfg && en.cacheURL == cache, "config and catalog paths retained")
        en.onLanguageChange = { changes += 1 }
        en.languagePicker.selectItem(at: 0)
        en.changeLanguage()
        try check(changes == 2 && !L.english, "switch back to Chinese")
        L.english = true
        L.load(preferences: prefs)
        try check(!L.english, "Chinese preference persists")
        try check(try Data(contentsOf: cfg) == original, "language switching never modifies config")
        zh.window.delegate = nil; zh.window.close()
        en.window.delegate = nil; en.window.close()
        return count
    }
}
