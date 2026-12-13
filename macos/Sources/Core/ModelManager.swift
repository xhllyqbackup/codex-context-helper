import Foundation
import CoreFoundation

struct ModelManagerError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class ModelChoice: Identifiable {
    var id: String
    var name: String
    var source: String
    var visibility: String
    var defaultWindow: Int64?
    var defaultCompact: Int64?
    var defaultDeclaredCompact: Int64?
    var maxWindow: Int64?
    var customWindow: Int64?
    var customCompact: Int64?
    var loadedWindow: Int64?
    var loadedCompact: Int64?
    var effectivePercent = 100
    var checked = false
    var linked = true
    var ratio = Decimal(80)
    var catalogSupported = true
    var loadedLinked = true
    var loadedRatio = Decimal(80)

    init(id: String, name: String? = nil, source: String = "", visibility: String = "list") {
        self.id = id
        self.name = name ?? id
        self.source = source
        self.visibility = visibility
    }

    var window: Int64? { customWindow ?? defaultWindow }
    // Keep an explicitly loaded value visible, even when validation will reject it.
    var compact: Int64? {
        if let customCompact { return customCompact }
        guard let window else { return defaultDeclaredCompact ?? defaultCompact }
        let cap = ModelManager.defaultThreshold(window)
        return min(defaultDeclaredCompact ?? cap, cap)
    }
    var modified: Bool { customWindow != nil || customCompact != nil }
    var dirty: Bool {
        customWindow != loadedWindow || customCompact != loadedCompact || linked != loadedLinked || ratio != loadedRatio
    }
    func restoreDefaults() {
        customWindow = nil
        customCompact = nil
    }
    func markLoaded() {
        loadedWindow = customWindow
        loadedCompact = customCompact
        loadedLinked = linked
        loadedRatio = ratio
    }
}

final class ModelManager {
    var models: [ModelChoice] = []
    var configPath = URL(fileURLWithPath: "/")
    var activeModel = ""
    var sourceDescription = ""
    private(set) var managedPath = URL(fileURLWithPath: "/context-helper/models.json")
    private(set) var defaultsPath = URL(fileURLWithPath: "/context-helper/defaults.json")
    private(set) var statePath = URL(fileURLWithPath: "/context-helper/state.json")
    private(set) var managed = false
    private(set) var originalCatalog: String?
    private(set) var rootBytes = Data()
    private(set) var rootText = ""
    private(set) var hasGlobalOverrides = false
    private var baseline: [[String: Any]] = []
    private var snapshots: [String: Data] = [:]
    private var absentSnapshots: Set<String> = []
    private var sourceSnapshots: [String: Data] = [:]
    private var defaultsRefreshed = false
    private var loaded = false
    private var unassignedGlobalWindow: Int64?
    private var unassignedGlobalCompact: Int64?

    static func defaultThreshold(_ context: Int64) -> Int64 {
        (context / 10) * 9 + (context % 10) * 9 / 10
    }

    static func format(_ value: Int64?) -> String {
        guard let value else { return "未知" }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        let integer = formatter.string(from: NSNumber(value: value)) ?? String(value)
        return "\(integer) token  /  \(input(value, kilos: true))K"
    }

    static func input(_ value: Int64?, kilos: Bool) -> String {
        guard let value else { return "" }
        if !kilos { return String(value) }
        return NSDecimalNumber(decimal: Decimal(value) / Decimal(1000)).stringValue
    }

    static func parseTokens(_ text: String, kilos: Bool) throws -> Int64 {
        let clean = text.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.range(of: "^[+-]?(?:[0-9]+(?:\\.[0-9]+)?|\\.[0-9]+)$", options: .regularExpression) != nil,
              var value = Decimal(string: clean, locale: Locale(identifier: "en_US_POSIX")) else {
            throw error("请输入数值；1K = 1,000 token。")
        }
        if kilos { value *= Decimal(1000) }
        var original = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &original, 0, .plain)
        guard value >= Decimal(1), value <= Decimal(2_000_000_000), value == rounded else {
            throw error("转换后须为正整数 token（最大 2,000,000,000）。")
        }
        return NSDecimalNumber(decimal: value).int64Value
    }

    func load(configPath: URL, cacheOverride: URL? = nil) throws {
        loaded = false
        defaultsRefreshed = false
        let config = configPath.standardizedFileURL
        guard let bytes = try ConfigEngine.snapshot(config) else { throw Self.error("配置文件不存在：\(config.path)") }
        let text = try ConfigEngine.decode(bytes)
        let active = try ConfigEngine.readRoot(text, key: "model") ?? ""
        let home = config.deletingLastPathComponent()
        let helper = home.appendingPathComponent("context-helper", isDirectory: true)
        self.configPath = config
        managedPath = helper.appendingPathComponent("models.json")
        defaultsPath = helper.appendingPathComponent("defaults.json")
        statePath = helper.appendingPathComponent("state.json")
        rootBytes = bytes
        rootText = text
        activeModel = active
        let catalogValue = try ConfigEngine.readRoot(text, key: "model_catalog_json")
        let catalogURL = catalogValue.map { Self.resolve($0, relativeTo: home) }
        managed = catalogURL?.standardizedFileURL.path == managedPath.path
        originalCatalog = catalogValue
        snapshots.removeAll()
        absentSnapshots.removeAll()
        sourceSnapshots.removeAll()
        models.removeAll()
        for path in [config, managedPath, defaultsPath, statePath] { try capture(path) }
        var state: [String: Any] = [:]
        if let stateData = snapshots[statePath.path] {
            state = try Self.document(stateData, label: "助手状态")
            guard Self.integer(state["version"]) == 2 else { throw Self.error("助手状态版本不受支持，请从备份恢复。") }
        }
        let current: [[String: Any]]
        if managed {
            guard let baseData = snapshots[defaultsPath.path], let currentData = snapshots[managedPath.path],
                  snapshots[statePath.path] != nil else {
                throw Self.error("助手目录的默认值、模型或状态文件缺失。请从备份恢复，避免猜测默认值。")
            }
            baseline = try Self.entries(baseData, label: "保存的模型默认目录")
            current = try Self.entries(currentData, label: "助手模型目录")
            guard Set(baseline.compactMap { $0["slug"] as? String }) == Set(current.compactMap { $0["slug"] as? String }) else {
                throw Self.error("助手模型目录与默认目录的模型集合不一致，请重新读取或从备份恢复。")
            }
            originalCatalog = state["original_catalog"] as? String
            sourceDescription = state["source"] as? String ?? "保存的模型默认目录"
        } else {
            let source = catalogURL ?? cacheOverride?.standardizedFileURL ?? home.appendingPathComponent("models_cache.json")
            guard let data = try ConfigEngine.snapshot(source) else {
                throw Self.error("未找到模型目录。可先在 Codex 刷新模型，或导入官方模型目录 JSON。")
            }
            baseline = try Self.entries(data, label: "官方模型目录")
            current = baseline
            sourceDescription = Self.sourceDescription(source, data: data)
            sourceSnapshots[source.path] = data
        }
        let currentByID = Dictionary(uniqueKeysWithValues: current.map { ($0["slug"] as! String, $0) })
        let prefs = state["ui"] as? [String: Any] ?? [:]
        for raw in baseline {
            let id = raw["slug"] as! String
            let model = ModelChoice(id: id)
            Self.applyMetadata(raw, to: model, source: sourceDescription)
            if managed, let saved = currentByID[id] {
                let originalWindow = Self.integer(raw["context_window"])
                let window = Self.integer(saved["context_window"])
                if window != originalWindow { model.customWindow = window }
                let originalCompact = Self.integer(raw["auto_compact_token_limit"])
                let compact = Self.integer(saved["auto_compact_token_limit"])
                if compact != originalCompact { model.customCompact = compact }
                // Explicit custom values can equal the numeric model defaults. Preserve the user's mode.
                let preference = prefs[id] as? [String: Any]
                if let useDefault = preference?["window_default"] as? Bool, !useDefault {
                    guard let window else { throw Self.error("\(id)：助手状态声明自定义容量，但模型目录缺少数值。") }
                    model.customWindow = window
                }
                if let useDefault = preference?["compact_default"] as? Bool, !useDefault {
                    guard let compact else { throw Self.error("\(id)：助手状态声明自定义压缩，但模型目录缺少数值。") }
                    model.customCompact = compact
                }
            }
            Self.applyPreferences(prefs[id] as? [String: Any], to: model)
            models.append(model)
        }
        if !active.isEmpty && !models.contains(where: { $0.id == active }) { _ = try addManual(id: active) }
        let rootWindow = try Self.rootNumber(text, key: "model_context_window")
        let rootCompact = try Self.rootNumber(text, key: "model_auto_compact_token_limit")
        hasGlobalOverrides = rootWindow != nil || rootCompact != nil
        unassignedGlobalWindow = rootWindow
        unassignedGlobalCompact = rootCompact
        if let currentModel = models.first(where: { $0.id == active }) {
            if let rootWindow { currentModel.customWindow = rootWindow }
            if let rootCompact { currentModel.customCompact = rootCompact }
            if !currentModel.catalogSupported { Self.applyPreferences(prefs[active] as? [String: Any], to: currentModel) }
        }
        for model in models { model.markLoaded() }
        loaded = true
    }

    @discardableResult
    func addManual(id: String) throws -> ModelChoice {
        guard id.range(of: "^[A-Za-z0-9][A-Za-z0-9._:/-]{0,180}$", options: .regularExpression) != nil else {
            throw Self.error("模型标识仅允许字母、数字、点、下划线、斜杠、冒号和短横线。")
        }
        if let existing = models.first(where: { $0.id == id }) { return existing }
        let model = ModelChoice(id: id, source: "手动标识；默认容量未知，仅支持活动模型根级设置", visibility: "manual")
        model.catalogSupported = false
        models.append(model)
        return model
    }

    func refreshDefaults(path: URL) throws {
        guard loaded else { throw Self.error("请先读取配置，再更新模型信息。") }
        let source = path.standardizedFileURL
        guard let data = try ConfigEngine.snapshot(source) else { throw Self.error("模型目录不存在：\(source.path)") }
        let next = try Self.entries(data, label: "更新的官方模型目录")
        let description = Self.sourceDescription(source, data: data)
        let nextIDs = Set(next.map { $0["slug"] as! String })
        for raw in next {
            let id = raw["slug"] as! String
            let model = models.first(where: { $0.id == id }) ?? ModelChoice(id: id)
            if !models.contains(where: { $0 === model }) { models.append(model) }
            Self.applyMetadata(raw, to: model, source: description)
        }
        for model in models where model.catalogSupported && !nextIDs.contains(model.id) {
            model.catalogSupported = false
            model.visibility = "manual"
            model.defaultWindow = nil
            model.defaultCompact = nil
            model.defaultDeclaredCompact = nil
            model.maxWindow = nil
            model.source = "已从新目录移除；默认值未知，仅支持活动模型根级设置"
        }
        baseline = next
        sourceDescription = description
        sourceSnapshots = [source.path: data]
        defaultsRefreshed = true
    }

    func validate(_ model: ModelChoice) throws {
        if let value = model.customWindow {
            guard value > 0 && value <= 2_000_000_000 else { throw Self.error("\(model.id)：容量必须是正整数 token。") }
            if let limit = model.maxWindow, value > limit {
                throw Self.error("\(model.id)：容量超过 Codex 可配置上限 \(Self.format(limit))。请调整或恢复默认。")
            }
        }
        if let value = model.customCompact {
            guard value > 0 && value <= 2_000_000_000 else { throw Self.error("\(model.id)：压缩阈值必须是正整数 token。") }
            if let window = model.window, value > Self.defaultThreshold(window) {
                throw Self.error("\(model.id)：本版 Codex 将阈值限制到容量的 90%，请输入不超过 \(Self.format(Self.defaultThreshold(window))) 的值。")
            }
        }
        guard model.ratio >= Decimal(1) && model.ratio <= Decimal(90) else { throw Self.error("\(model.id)：联动比例须在 1% 到 90% 之间。") }
    }

    func restoreAllDefaults() {
        for model in models { model.restoreDefaults() }
        // This explicit action also removes global overrides whose model cannot be determined.
        unassignedGlobalWindow = nil
        unassignedGlobalCompact = nil
    }

    func plan(switchModel: Bool, selected: ModelChoice?) throws -> [FileChange] {
        guard loaded else { throw Self.error("配置和模型资料尚未就绪，请重新读取。") }
        if switchModel && (selected == nil || !models.contains(where: { $0 === selected })) {
            throw Self.error("请选择一个要切换的模型。")
        }
        for (path, data) in snapshots {
            guard try ConfigEngine.snapshot(URL(fileURLWithPath: path)) == data else {
                throw Self.error("文件已被其他程序更改，请重新读取后再保存：\(path)")
            }
        }
        for path in absentSnapshots {
            guard try ConfigEngine.snapshot(URL(fileURLWithPath: path)) == nil else {
                throw Self.error("文件已被其他程序创建，请重新读取后再保存：\(path)")
            }
        }
        for (path, data) in sourceSnapshots {
            guard try ConfigEngine.snapshot(URL(fileURLWithPath: path)) == data else {
                throw Self.error("模型来源已被其他程序更改，请更新模型信息后再保存：\(path)")
            }
        }
        let targetID = switchModel ? selected!.id : activeModel
        let target = models.first(where: { $0.id == targetID })
        let knownCustom = models.contains { $0.catalogSupported && $0.modified }
        for model in models where model.catalogSupported { try validate(model) }
        if let target { try validate(target) }
        for model in models where !model.catalogSupported && model.modified && model.id != targetID {
            throw Self.error("\(model.id)：手动模型没有官方目录信息，请选择该模型并勾选设为 Codex 默认模型后保存，或恢复其默认值。")
        }
        if knownCustom, let target, !target.catalogSupported && target.modified {
            throw Self.error("手动模型的根级上下文参数会覆盖全部模型。请先恢复已管理模型的默认参数，再为手动模型单独保存。")
        }
        var rootChanges: [String: String?] = [:]
        var changes: [FileChange] = []
        // updateValue is intentional: assigning nil by subscript would remove the edit itself.
        rootChanges.updateValue(nil, forKey: "model_context_window")
        rootChanges.updateValue(nil, forKey: "model_auto_compact_token_limit")
        if knownCustom {
            var edited = baseline
            for index in edited.indices {
                let id = edited[index]["slug"] as! String
                guard let model = models.first(where: { $0.id == id }) else { throw Self.error("模型列表与目录不一致，请重新读取。") }
                if let value = model.customWindow { edited[index]["context_window"] = value }
                if let value = model.customCompact { edited[index]["auto_compact_token_limit"] = value }
            }
            rootChanges.updateValue(ConfigEngine.quote(managedPath.path), forKey: "model_catalog_json")
            try addChange(managedPath, after: Self.json(["models": edited]), to: &changes)
            if !managed || defaultsRefreshed { try addChange(defaultsPath, after: Self.json(["models": baseline]), to: &changes) }
        } else if managed {
            rootChanges.updateValue(originalCatalog.map(ConfigEngine.quote), forKey: "model_catalog_json")
        }
        if let target, !target.catalogSupported && target.modified && !knownCustom {
            rootChanges.updateValue(target.customWindow.map(String.init), forKey: "model_context_window")
            rootChanges.updateValue(target.customCompact.map(String.init), forKey: "model_auto_compact_token_limit")
        }
        if target == nil && !switchModel && !knownCustom {
            // Without a declared active model, there is no safe per-model attribution.
            rootChanges.updateValue(unassignedGlobalWindow.map(String.init), forKey: "model_context_window")
            rootChanges.updateValue(unassignedGlobalCompact.map(String.init), forKey: "model_auto_compact_token_limit")
        }
        if switchModel { rootChanges.updateValue(ConfigEngine.quote(selected!.id), forKey: "model") }
        let state: [String: Any] = [
            "version": 2,
            "original_catalog": originalCatalog as Any? ?? NSNull(),
            "source": sourceDescription,
            "ui": Dictionary(uniqueKeysWithValues: models.map { ($0.id, ["linked": $0.linked, "ratio": NSDecimalNumber(decimal: $0.ratio), "window_default": $0.customWindow == nil, "compact_default": $0.customCompact == nil] as [String: Any]) })
        ]
        // UI preferences are independent from catalog activation, including all-default configurations.
        try addChange(statePath, after: Self.json(state), to: &changes)
        let text = try ConfigEngine.patchRoot(rootText, changes: rootChanges)
        let bom = rootBytes.starts(with: [0xEF, 0xBB, 0xBF])
        let bytes = ConfigEngine.encode(text, bom: bom)
        if bytes != rootBytes { changes.append(FileChange(path: configPath, before: rootBytes, after: bytes)) }
        return changes
    }

    func save(backupRoot: URL, switchModel: Bool, selected: ModelChoice?) throws -> SaveResult {
        let changes = try plan(switchModel: switchModel, selected: selected)
        var requested = changes
        var guardedPaths = Set(changes.map { $0.path.path })
        for (path, data) in snapshots.merging(sourceSnapshots, uniquingKeysWith: { first, _ in first }) where guardedPaths.insert(path).inserted {
            requested.append(FileChange(path: URL(fileURLWithPath: path), before: data, after: data))
        }
        for path in absentSnapshots where guardedPaths.insert(path).inserted {
            requested.append(FileChange(path: URL(fileURLWithPath: path), before: nil, after: nil))
        }
        let result = try ConfigEngine.saveBatch(requested, backupRoot: backupRoot)
        for change in changes {
            if let after = change.after { snapshots[change.path.path] = after; absentSnapshots.remove(change.path.path) }
            else { snapshots.removeValue(forKey: change.path.path); absentSnapshots.insert(change.path.path) }
            if change.path == configPath, let after = change.after {
                rootBytes = after
                rootText = try ConfigEngine.decode(after)
            }
        }
        if switchModel, let selected { activeModel = selected.id }
        managed = (try ConfigEngine.readRoot(rootText, key: "model_catalog_json")).map { Self.resolve($0, relativeTo: configPath.deletingLastPathComponent()).path } == managedPath.path
        hasGlobalOverrides = try ConfigEngine.readRoot(rootText, key: "model_context_window") != nil || ConfigEngine.readRoot(rootText, key: "model_auto_compact_token_limit") != nil
        for model in models {
            if !model.catalogSupported && model.id != activeModel { model.restoreDefaults() }
            model.markLoaded()
        }
        defaultsRefreshed = false
        return result
    }

    private func capture(_ path: URL) throws {
        if let data = try ConfigEngine.snapshot(path) { snapshots[path.path] = data }
        else { absentSnapshots.insert(path.path) }
    }

    private func addChange(_ path: URL, after: Data, to changes: inout [FileChange]) throws {
        let before = snapshots[path.path]
        guard before != nil || absentSnapshots.contains(path.path) else { throw Self.error("缺少文件读取快照，请重新读取：\(path.path)") }
        if before != after { changes.append(FileChange(path: path, before: before, after: after)) }
    }

    private static func error(_ message: String) -> ModelManagerError { ModelManagerError(message: message) }
    private static func resolve(_ path: String, relativeTo home: URL) -> URL {
        if path.hasPrefix("/") { return URL(fileURLWithPath: path).standardizedFileURL }
        return home.appendingPathComponent(path).standardizedFileURL
    }
    private static func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
    }
    private static func document(_ data: Data, label: String) throws -> [String: Any] {
        do {
            guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw error("\(label)须为 JSON 对象。") }
            return value
        } catch let failure as ModelManagerError { throw failure }
        catch { throw self.error("\(label)格式损坏：\(error.localizedDescription)") }
    }
    private static func entries(_ data: Data, label: String) throws -> [[String: Any]] {
        let object = try document(data, label: label)
        guard let entries = object["models"] as? [[String: Any]], !entries.isEmpty else { throw error("\(label)缺少非空官方 models 数组。") }
        var ids = Set<String>()
        for entry in entries {
            guard let id = entry["slug"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ids.insert(id.lowercased()).inserted else { throw error("\(label)包含空模型标识或重复 slug。") }
            for key in ["context_window", "max_context_window", "auto_compact_token_limit", "effective_context_window_percent"] {
                if let raw = entry[key], !(raw is NSNull), integer(raw) == nil { throw error("\(id)：\(key)须为整数。") }
            }
        }
        return entries
    }
    private static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let decimal = number.decimalValue
        guard decimal >= Decimal(Int64.min), decimal <= Decimal(Int64.max) else { return nil }
        var copy = decimal
        var rounded = Decimal()
        NSDecimalRound(&rounded, &copy, 0, .plain)
        return decimal == rounded ? number.int64Value : nil
    }
    private static func rootNumber(_ text: String, key: String) throws -> Int64? {
        guard let text = try ConfigEngine.readRoot(text, key: key) else { return nil }
        guard let value = Int64(text.replacingOccurrences(of: "_", with: "")) else { throw error("\(key)须为整数，请先检查配置。") }
        return value
    }
    private static func applyMetadata(_ raw: [String: Any], to model: ModelChoice, source: String) {
        model.catalogSupported = true
        model.name = raw["display_name"] as? String ?? model.id
        model.source = source
        model.visibility = raw["visibility"] as? String ?? "list"
        model.defaultWindow = integer(raw["context_window"]) ?? integer(raw["max_context_window"])
        model.defaultDeclaredCompact = integer(raw["auto_compact_token_limit"])
        model.defaultCompact = model.defaultWindow.map { min(model.defaultDeclaredCompact ?? defaultThreshold($0), defaultThreshold($0)) } ?? model.defaultDeclaredCompact
        model.maxWindow = integer(raw["max_context_window"])
        model.effectivePercent = Int(integer(raw["effective_context_window_percent"]) ?? 100)
    }
    private static func applyPreferences(_ preferences: [String: Any]?, to model: ModelChoice) {
        guard let preferences else { return }
        if let linked = preferences["linked"] as? Bool { model.linked = linked }
        if let number = preferences["ratio"] as? NSNumber {
            let ratio = number.decimalValue
            if ratio >= Decimal(1) && ratio <= Decimal(90) { model.ratio = ratio }
        } else if let string = preferences["ratio"] as? String, let ratio = Decimal(string: string), ratio >= Decimal(1) && ratio <= Decimal(90) {
            model.ratio = ratio
        }
    }
    private static func sourceDescription(_ path: URL, data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let fetched = object["fetched_at"] as? String {
            return "\(path.path)  \(fetched)"
        }
        return path.path
    }
}
