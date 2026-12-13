import AppKit
import Foundation

enum UITests {
    static func run() throws -> Int {
        var count = 0
        func check(_ result: @autoclosure () throws -> Bool, _ label: String) throws {
            guard try result() else { throw UIError.message("UI 验证失败：" + label) }
            count += 1
        }
        _ = NSApplication.shared
        let root = PublicTestPaths.root.appendingPathComponent("ui-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let config = root.appendingPathComponent("config.toml")
        let cache = root.appendingPathComponent("models_cache.json")
        let initial = Data("# preserve\nmodel = \"model-a\"\n[features]\nunknown = true\n".utf8)
        try initial.write(to: config)
        let doc: [String: Any] = ["models": [
            ["slug": "model-a", "display_name": "Model A", "context_window": 272000, "max_context_window": 872000, "effective_context_window_percent": 95, "visibility": "list"],
            ["slug": "model-b", "display_name": "Model B", "context_window": 100000, "max_context_window": 500000, "visibility": "list"],
            ["slug": "hidden-c", "display_name": "Hidden C", "context_window": 100000, "max_context_window": 272000, "visibility": "hide"]
        ]]
        try JSONSerialization.data(withJSONObject: doc).write(to: cache)
        let controller = AppController(config: config, preferences: root.appendingPathComponent("app-support/preferences.json"))
        controller.buildWindow()
        try controller.loadSynchronously()
        try check(controller.visibleModels.count == 2, "隐藏项默认隐藏")
        try check(controller.windowInput.stringValue == "272", "默认容量显示K")
        try check(controller.compactInput.stringValue == "244.8", "默认压缩显示")
        controller.defaultWindow.state = .off
        controller.windowInput.stringValue = "600"
        controller.captureEditor()
        try check(controller.manager.models[0].customWindow == 600000, "单模型直接编辑")
        try check(controller.manager.models[0].customCompact == nil, "容量不改变压缩默认模式")
        controller.defaultCompact.state = .off
        controller.captureEditor()
        try check(controller.manager.models[0].customCompact == 480000, "80%联动")
        try check(try Data(contentsOf: config) == initial, "编辑未写入配置")
        for invalidRatio in ["80bad", "12."] {
            controller.ratio.stringValue = invalidRatio
            controller.captureEditor()
            try check(controller.drafts["model-a"]?.error != nil && controller.manager.models[0].customCompact == 480000 && controller.manager.models[0].ratio == 80, "非法比例不替代有效值：" + invalidRatio)
        }
        var rejectedRatio = false
        do { _ = try controller.saveSettings(confirm: false) }
        catch { rejectedRatio = error.localizedDescription.contains("model-a") }
        try check(rejectedRatio && Data(contentsOf: config) == initial, "非法比例阻止保存，字节不变")
        controller.ratio.stringValue = "80"
        controller.captureEditor()
        controller.unit.selectItem(at: 1)
        controller.unitChanged()
        try check(controller.windowInput.stringValue == "600000", "切token")
        controller.unit.selectItem(at: 0)
        controller.unitChanged()
        try check(controller.windowInput.stringValue == "600", "切K无损")
        controller.windowInput.stringValue = "12."
        controller.captureEditor()
        try check(controller.drafts["model-a"]?.error != nil, "未完成草稿")
        controller.selectedID = "model-b"
        controller.renderEditor()
        controller.selectedID = "model-a"
        controller.renderEditor()
        try check(controller.windowInput.stringValue == "12.", "草稿跨模型保留")
        var rejectedDraft = false
        do { _ = try controller.saveSettings(confirm: false) }
        catch { rejectedDraft = error.localizedDescription.contains("model-a") }
        try check(rejectedDraft && controller.drafts["model-a"]?.error != nil && Data(contentsOf: config) == initial, "非法草稿阻止保存，字节不变")
        controller.windowInput.stringValue = "600"
        controller.captureEditor()
        controller.scope.selectItem(at: 2)
        var rejectedBatch = false
        do { try controller.applyParameters() }
        catch { rejectedBatch = error.localizedDescription.contains("上限") }
        try check(rejectedBatch && controller.manager.models[1].customWindow == nil && controller.manager.models[2].customWindow == nil && Data(contentsOf: config) == initial, "超限整批拒绝，字节不变")
        controller.scope.selectItem(at: 0)
        let saved = try controller.saveSettings(confirm: false)
        try check(saved != nil, "保存成功并备份")
        try check(controller.manager.models[0].customWindow == 600000 && controller.manager.models[0].customCompact == 480000, "保存重读保持")
        try check(try ConfigEngine.readRoot(ConfigEngine.decode(Data(contentsOf: config)), key: "model") == "model-a", "不勾选不会切默认模型")
        controller.restoreAllClicked()
        try check(controller.manager.models.allSatisfy { !$0.modified }, "恢复全部默认")
        _ = try controller.saveSettings(confirm: false)
        try check(try ConfigEngine.readRoot(ConfigEngine.decode(Data(contentsOf: config)), key: "model_catalog_json") == nil, "恢复撤回目录")
        controller.defaultWindow.state = .off
        controller.windowInput.stringValue = "272.001"
        controller.captureEditor()
        controller.unit.selectItem(at: 1)
        controller.unitChanged()
        try check(controller.windowInput.stringValue == "272001", "单token精度")
        controller.restoreAllClicked()
        controller.selectedID = "model-a"
        controller.renderEditor()
        controller.linked.state = .off
        controller.captureEditor()
        _ = try controller.saveSettings(confirm: false)
        try check(!controller.manager.models[0].linked && !controller.manager.models[0].modified, "全默认联动偏好保持")
        controller.showHidden.state = .on
        controller.refreshList()
        try check(controller.visibleModels.count == 3, "显示隐藏模型")
        try check(controller.environmentItems().count == 8, "八项只读环境详情")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: config.path)
        try controller.loadSynchronously()
        try check(!controller.saveButton.isEnabled, "只读配置禁保存")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        let missing = AppController(config: root.appendingPathComponent("missing.toml"), preferences: root.appendingPathComponent("other/preferences.json"))
        missing.buildWindow()
        try check(missing.window != nil, "缺配置窗口仍可构建")
        let otherRoot = root.appendingPathComponent("other-config")
        try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
        let otherConfig = otherRoot.appendingPathComponent("config.toml")
        try Data("model = \"other-model\"\n".utf8).write(to: otherConfig)
        let otherDoc: [String: Any] = ["models": [["slug": "other-model", "context_window": 300000, "max_context_window": 400000]]]
        try JSONSerialization.data(withJSONObject: otherDoc).write(to: otherRoot.appendingPathComponent("models_cache.json"))
        controller.cacheURL = cache
        controller.selectConfiguration(otherConfig)
        try check(controller.cacheURL == nil && !controller.loaded && !controller.saveButton.isEnabled && controller.drafts.isEmpty, "切配置清除导入来源并禁保存")
        try controller.loadSynchronously()
        try check(controller.manager.models.map { $0.id } == ["other-model"] && controller.manager.models[0].defaultWindow == 300000, "新配置读取自己模型缓存")
        print("AppKit UI：\(count) 项检查通过；夹具：\(root.path)")
        return count
    }
}
