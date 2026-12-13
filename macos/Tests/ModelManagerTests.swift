import Foundation

enum ModelManagerTests {
    private struct TestFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    private static var passed = 0
    private static var checks: [String] = []

    static func run() throws -> Int {
        passed = 0
        checks = []
        let root = PublicTestPaths.root
            .appendingPathComponent("models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let catalog = sampleCatalog()

        try check(try ModelManager.parseTokens("272.001", kilos: true) == 272001, "fractional K retains single-token precision")
        try check(try ModelManager.parseTokens("900,000", kilos: false) == 900000, "integer token input accepts grouping")
        try check(ModelManager.input(272001, kilos: true) == "272.001" && ModelManager.input(272001, kilos: false) == "272001", "K/token display round trip")
        try rejects("fractional token rejected") { _ = try ModelManager.parseTokens("0.0001", kilos: true) }
        try rejects("non-number rejected") { _ = try ModelManager.parseTokens("12bad", kilos: true) }
        try rejects("zero and unfinished numeric input rejected") { _ = try ModelManager.parseTokens(".", kilos: true) }
        try rejects("trailing decimal point remains an unfinished draft") { _ = try ModelManager.parseTokens("12.", kilos: true) }

        let standard = try fixture(root, "standard", catalog: catalog)
        let model = try loaded(standard)
        let sol = try choice(model, "gpt-6.1-sol")
        let astra = try choice(model, "gpt-6-astra")
        try check(sol.defaultWindow == 272000 && sol.defaultCompact == 244800 && sol.maxWindow == 872000 && !sol.modified && !sol.dirty, "default values and independent Codex limit read dynamically")
        try check(astra.defaultCompact == 250000 && astra.effectivePercent == 95, "explicit lower default compression preserved")
        sol.customCompact = 100000
        try check(sol.customWindow == nil && sol.window == 272000 && sol.compact == 100000, "default capacity plus custom compression remains independent")
        sol.restoreDefaults()
        sol.customWindow = 300000
        try check(sol.customCompact == nil && sol.compact == 270000, "custom capacity plus default compression recomputes from capacity")
        astra.customWindow = 500000
        try check(astra.compact == 250000, "declared lower default compression remains lower after capacity increase")
        sol.restoreDefaults()
        astra.restoreDefaults()

        let originalConfig = try Data(contentsOf: standard)
        sol.linked = false
        sol.ratio = Decimal(75)
        let preferencesPlan = try model.plan(switchModel: false, selected: sol)
        try check(sol.dirty && preferencesPlan.count == 1 && preferencesPlan[0].path.lastPathComponent == "state.json", "all-default mode-only edits save helper state without activating catalog")
        _ = try model.save(backupRoot: standard.deletingLastPathComponent().appendingPathComponent("backups"), switchModel: false, selected: sol)
        let prefsReload = try loaded(standard)
        let prefsSol = try choice(prefsReload, "gpt-6.1-sol")
        try check(!prefsSol.linked && prefsSol.ratio == Decimal(75) && !prefsSol.dirty && !prefsReload.managed && Data(contentsOf: standard) == originalConfig, "all-default UI preferences survive reload and leave config bytes unchanged")

        let configured = try fixture(root, "configured", config: "# keep comment\nmodel = \"gpt-6.1-sol\"\nmodel_context_window = 300000 # root comment\nmodel_auto_compact_token_limit = 240000\nmodel_reasoning_effort = \"medium\"\n\n[features]\nexample = true\n", catalog: catalog)
        let configuredManager = try loaded(configured)
        let configuredSol = try choice(configuredManager, "gpt-6.1-sol")
        let configuredAstra = try choice(configuredManager, "gpt-6-astra")
        configuredSol.customWindow = 800000
        configuredSol.customCompact = 640000
        configuredAstra.customWindow = 400000
        configuredAstra.customCompact = 320000
        _ = try configuredManager.save(backupRoot: configured.deletingLastPathComponent().appendingPathComponent("backups"), switchModel: false, selected: configuredSol)
        let savedText = try ConfigEngine.decode(Data(contentsOf: configured))
        try check(try ConfigEngine.readRoot(savedText, key: "model_context_window") == nil && ConfigEngine.readRoot(savedText, key: "model_auto_compact_token_limit") == nil && savedText.contains("model_reasoning_effort = \"medium\"") && savedText.contains("# root comment") && savedText.contains("[features]\nexample = true"), "catalog activation removes global overrides and retains unrelated TOML")
        let savedCatalog = try document(Data(contentsOf: configuredManager.managedPath))
        let savedEntries = savedCatalog["models"] as! [[String: Any]]
        let originals = catalog["models"] as! [[String: Any]]
        var metadataPreserved = savedCatalog.count == 1 && savedCatalog["identity"] == nil && savedEntries.count == originals.count
        for original in originals {
            let id = original["slug"] as! String
            var expected = original
            var actual = savedEntries.first(where: { $0["slug"] as? String == id })!
            if id == "gpt-6.1-sol" || id == "gpt-6-astra" {
                expected.removeValue(forKey: "context_window")
                expected.removeValue(forKey: "auto_compact_token_limit")
                actual.removeValue(forKey: "context_window")
                actual.removeValue(forKey: "auto_compact_token_limit")
            }
            metadataPreserved = metadataPreserved && NSDictionary(dictionary: expected).isEqual(to: actual)
        }
        try check(metadataPreserved, "full per-model metadata retained and cache identity excluded")
        let catalogReload = try loaded(configured)
        try check(try choice(catalogReload, "gpt-6.1-sol").customWindow == 800000 && choice(catalogReload, "gpt-6-astra").customCompact == 320000, "two independent models reload saved catalog values")

        let equalDefaultConfig = try fixture(root, "equal-default-custom", catalog: catalog)
        let equalDefault = try loaded(equalDefaultConfig)
        let equalAstra = try choice(equalDefault, "gpt-6-astra")
        equalAstra.customWindow = equalAstra.defaultWindow
        equalAstra.customCompact = equalAstra.defaultDeclaredCompact
        _ = try equalDefault.save(backupRoot: equalDefaultConfig.deletingLastPathComponent().appendingPathComponent("backups"), switchModel: false, selected: equalAstra)
        let equalReload = try loaded(equalDefaultConfig)
        let equalReloadAstra = try choice(equalReload, "gpt-6-astra")
        try check(equalReloadAstra.customWindow == 400000 && equalReloadAstra.customCompact == 250000 && equalReloadAstra.modified && !equalReloadAstra.dirty, "explicit custom values equal to defaults retain both independent mode switches after reload")

        let originalDirectory = try fixture(root, "original-directory", config: "model = \"gpt-6.1-sol\"\nmodel_catalog_json = \"original.json\"\n", catalog: catalog)
        try JSONSerialization.data(withJSONObject: ["models": originals], options: [.sortedKeys]).write(to: originalDirectory.deletingLastPathComponent().appendingPathComponent("original.json"))
        let originalManager = try loaded(originalDirectory)
        let originalSol = try choice(originalManager, "gpt-6.1-sol")
        originalSol.customWindow = 500000
        originalSol.linked = false
        originalSol.ratio = Decimal(70)
        let originalBackups = originalDirectory.deletingLastPathComponent().appendingPathComponent("backups")
        _ = try originalManager.save(backupRoot: originalBackups, switchModel: false, selected: originalSol)
        for model in originalManager.models { model.restoreDefaults() }
        _ = try originalManager.save(backupRoot: originalBackups, switchModel: false, selected: originalSol)
        let restored = try loaded(originalDirectory)
        try check(try ConfigEngine.readRoot(ConfigEngine.decode(Data(contentsOf: originalDirectory)), key: "model_catalog_json") == "original.json" && !restored.managed && !choice(restored, "gpt-6.1-sol").linked, "restore-all retains original relative catalog source and mode preferences")

        let unknownConfig = try fixture(root, "unknown-active", config: "model = \"vendor.unknown\"\n", catalog: catalog)
        let unknownManager = try loaded(unknownConfig)
        let unknown = try choice(unknownManager, "vendor.unknown")
        try check(!unknown.catalogSupported && unknown.defaultWindow == nil && unknown.maxWindow == nil, "unknown active model has no fabricated metadata")
        unknown.customWindow = 100000
        unknown.customCompact = 80000
        _ = try unknownManager.save(backupRoot: unknownConfig.deletingLastPathComponent().appendingPathComponent("backups"), switchModel: false, selected: unknown)
        try check(try ConfigEngine.readRoot(ConfigEngine.decode(Data(contentsOf: unknownConfig)), key: "model_context_window") == "100000" && !unknownManager.managed, "active unknown model saves official root values without redundant model switch")
        let activeUnknownReload = try loaded(unknownConfig)
        try check(try choice(activeUnknownReload, "vendor.unknown").customCompact == 80000, "unknown model root values reload")
        let knownTarget = try choice(activeUnknownReload, "gpt-6.1-sol")
        try rejects("saved unknown custom values cannot be silently discarded by switching another model") { _ = try activeUnknownReload.plan(switchModel: true, selected: knownTarget) }

        let coexistConfig = try fixture(root, "coexist", catalog: catalog)
        let coexist = try loaded(coexistConfig)
        let coexistSol = try choice(coexist, "gpt-6.1-sol")
        let manual = try coexist.addManual(id: "vendor_new/model")
        coexistSol.customWindow = 500000
        manual.customWindow = 100000
        try rejects("unknown root overrides cannot pollute known customized catalog") { _ = try coexist.plan(switchModel: true, selected: manual) }
        manual.restoreDefaults()
        _ = try coexist.save(backupRoot: coexistConfig.deletingLastPathComponent().appendingPathComponent("backups"), switchModel: true, selected: manual)
        let coexistText = try ConfigEngine.decode(Data(contentsOf: coexistConfig))
        try check(try ConfigEngine.readRoot(coexistText, key: "model") == manual.id && ConfigEngine.readRoot(coexistText, key: "model_context_window") == nil && ConfigEngine.readRoot(coexistText, key: "model_catalog_json") != nil, "unknown default-only switch coexists with customized official catalog")

        let inactiveConfig = try fixture(root, "unknown-inactive", catalog: catalog)
        let inactiveManager = try loaded(inactiveConfig)
        let inactive = try inactiveManager.addManual(id: "new-model")
        inactive.customWindow = 100000
        try rejects("inactive unknown custom values require explicit default model selection") { _ = try inactiveManager.plan(switchModel: false, selected: inactive) }
        _ = try inactiveManager.save(backupRoot: inactiveConfig.deletingLastPathComponent().appendingPathComponent("backups"), switchModel: true, selected: inactive)
        try check(inactiveManager.activeModel == inactive.id && inactiveManager.hasGlobalOverrides, "unknown single-model fallback switches and saves explicitly")

        let noModelConfig = try fixture(root, "global-without-model", config: "model_context_window = 300000\nmodel_auto_compact_token_limit = 240000\n", catalog: catalog)
        let noModel = try loaded(noModelConfig)
        let noModelBytes = try Data(contentsOf: noModelConfig)
        noModel.models[0].linked = false
        _ = try noModel.save(backupRoot: noModelConfig.deletingLastPathComponent().appendingPathComponent("backups"), switchModel: false, selected: noModel.models[0])
        try check(try Data(contentsOf: noModelConfig) == noModelBytes, "unattributed global overrides remain unchanged during preference-only save")
        noModel.models[0].customWindow = 600000
        _ = try noModel.save(backupRoot: noModelConfig.deletingLastPathComponent().appendingPathComponent("backups"), switchModel: false, selected: noModel.models[0])
        let noModelCatalogText = try ConfigEngine.decode(Data(contentsOf: noModelConfig))
        try check(try ConfigEngine.readRoot(noModelCatalogText, key: "model_context_window") == nil && ConfigEngine.readRoot(noModelCatalogText, key: "model_auto_compact_token_limit") == nil && ConfigEngine.readRoot(noModelCatalogText, key: "model_catalog_json") != nil, "catalog activation without explicit model always removes unassigned global overrides")
        let resetUnassignedConfig = try fixture(root, "reset-unassigned", config: "model_context_window = 300000\nmodel_auto_compact_token_limit = 240000\n", catalog: catalog)
        let resetUnassigned = try loaded(resetUnassignedConfig)
        resetUnassigned.models[0].linked = false
        resetUnassigned.models[0].ratio = Decimal(65)
        resetUnassigned.restoreAllDefaults()
        _ = try resetUnassigned.save(backupRoot: resetUnassignedConfig.deletingLastPathComponent().appendingPathComponent("backups"), switchModel: false, selected: resetUnassigned.models[0])
        let resetUnassignedText = try ConfigEngine.decode(Data(contentsOf: resetUnassignedConfig))
        let resetUnassignedReload = try loaded(resetUnassignedConfig)
        try check(try ConfigEngine.readRoot(resetUnassignedText, key: "model_context_window") == nil && ConfigEngine.readRoot(resetUnassignedText, key: "model_auto_compact_token_limit") == nil && !resetUnassignedReload.models[0].linked && resetUnassignedReload.models[0].ratio == Decimal(65), "explicit restore-all removes unattributed globals while retaining UI preferences")

        let outOfRangeConfig = try fixture(root, "loaded-out-of-range", config: "model = \"gpt-6.1-sol\"\nmodel_context_window = 900000\nmodel_auto_compact_token_limit = 890000\n", catalog: catalog)
        let outOfRange = try loaded(outOfRangeConfig)
        let loadedRaw = try choice(outOfRange, "gpt-6.1-sol")
        try check(loadedRaw.customWindow == 900000 && loadedRaw.compact == 890000 && !loadedRaw.dirty, "display retains loaded out-of-range raw values without staging changes")
        try rejects("out-of-range loaded configuration blocked before save") { _ = try outOfRange.plan(switchModel: false, selected: loadedRaw) }

        var duplicate = catalog
        var duplicateEntries = originals
        duplicateEntries.append(originals[0])
        duplicate["models"] = duplicateEntries
        let duplicateConfig = try fixture(root, "duplicate", catalog: duplicate)
        try rejects("duplicate official slugs rejected") { _ = try loaded(duplicateConfig) }
        let emptyConfig = try fixture(root, "empty", catalog: ["models": []])
        try rejects("empty official models array rejected") { _ = try loaded(emptyConfig) }
        var wrongType = catalog
        var wrongEntries = originals
        wrongEntries[0]["context_window"] = true
        wrongType["models"] = wrongEntries
        let wrongConfig = try fixture(root, "wrong-number", catalog: wrongType)
        try rejects("boolean capacity not accepted as numeric one") { _ = try loaded(wrongConfig) }

        let refreshConfig = try fixture(root, "refresh", catalog: catalog)
        let refreshed = try loaded(refreshConfig)
        let kept = try choice(refreshed, "gpt-6.1-sol")
        kept.customWindow = 500000
        var freshSol = originals[0]
        freshSol["base_instructions"] = "fresh official instructions"
        var fresh = originals[1]
        fresh["slug"] = "brand-new-model"
        let refreshedPath = refreshConfig.deletingLastPathComponent().appendingPathComponent("fresh.json")
        try JSONSerialization.data(withJSONObject: ["models": [freshSol, fresh]], options: [.sortedKeys]).write(to: refreshedPath)
        try refreshed.refreshDefaults(path: refreshedPath)
        try check(kept.customWindow == 500000 && refreshed.models.contains(where: { $0.id == "brand-new-model" && $0.catalogSupported }) && !choice(refreshed, "gpt-6-astra").catalogSupported && choice(refreshed, "gpt-6-astra").defaultWindow == nil, "refresh retains custom values, imports new models, and marks removed models unknown")
        _ = try refreshed.save(backupRoot: refreshConfig.deletingLastPathComponent().appendingPathComponent("backups"), switchModel: false, selected: kept)
        let freshSaved = try document(Data(contentsOf: refreshed.managedPath))["models"] as! [[String: Any]]
        try check(freshSaved.first(where: { $0["slug"] as? String == "gpt-6.1-sol" })?["base_instructions"] as? String == "fresh official instructions", "refresh updates complete official metadata rather than freezing old capabilities")
        let removedConfig = try fixture(root, "removed-custom", catalog: catalog)
        let removed = try loaded(removedConfig)
        let removedAstra = try choice(removed, "gpt-6-astra")
        removedAstra.customWindow = 500000
        _ = try removed.save(backupRoot: removedConfig.deletingLastPathComponent().appendingPathComponent("backups"), switchModel: false, selected: removedAstra)
        try removed.refreshDefaults(path: refreshedPath)
        try rejects("refresh cannot silently drop previously saved custom model removed from catalog") { _ = try removed.plan(switchModel: false, selected: removed.models[0]) }

        let staleConfig = try fixture(root, "stale-config", catalog: catalog)
        let stale = try loaded(staleConfig)
        stale.models[0].linked = false
        try Data("model = \"gpt-6-astra\"\n".utf8).write(to: staleConfig)
        try rejects("external config edit blocks even preference-only save plan") { _ = try stale.plan(switchModel: false, selected: stale.models[0]) }
        let staleSourceConfig = try fixture(root, "stale-source", catalog: catalog)
        let staleSource = try loaded(staleSourceConfig)
        try Data("{}".utf8).write(to: staleSourceConfig.deletingLastPathComponent().appendingPathComponent("models_cache.json"))
        try rejects("external official source edit blocks stale model metadata save") { _ = try staleSource.plan(switchModel: false, selected: staleSource.models[0]) }

        let report: [String: Any] = ["passed": passed, "failed": 0, "fixture_root": root.path, "checks": checks]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: root.appendingPathComponent("results.json"))
        print("ModelManagerTests: \(passed) passed; evidence \(root.path)")
        return passed
    }

    private static func check(_ expression: @autoclosure () throws -> Bool, _ name: String) throws {
        guard try expression() else { throw TestFailure(message: "ModelManagerTests failed: \(name)") }
        passed += 1
        checks.append(name)
    }
    private static func rejects(_ name: String, action: () throws -> Void) throws {
        do { try action() }
        catch { passed += 1; checks.append(name); return }
        throw TestFailure(message: "ModelManagerTests failed: \(name) was accepted")
    }
    private static func loaded(_ config: URL) throws -> ModelManager {
        let manager = ModelManager()
        try manager.load(configPath: config)
        return manager
    }
    private static func choice(_ manager: ModelManager, _ id: String) throws -> ModelChoice {
        guard let result = manager.models.first(where: { $0.id == id }) else { throw TestFailure(message: "Missing test model: \(id)") }
        return result
    }
    private static func document(_ data: Data) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw TestFailure(message: "Test JSON object missing") }
        return value
    }
    private static func fixture(_ root: URL, _ name: String, config: String = "model = \"gpt-6.1-sol\"\n", catalog: [String: Any]) throws -> URL {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("config.toml")
        try Data(config.utf8).write(to: path)
        try JSONSerialization.data(withJSONObject: catalog, options: [.sortedKeys]).write(to: directory.appendingPathComponent("models_cache.json"))
        return path
    }
    private static func sampleCatalog() -> [String: Any] {
        ["identity": "synthetic-test-identity", "fetched_at": "2026-10-11T00:00:00Z", "models": [
            ["slug": "gpt-6.1-sol", "display_name": "Sol", "context_window": 272000, "max_context_window": 872000,
             "effective_context_window_percent": 95, "visibility": "list", "base_instructions": "保留完整官方提示词 / unicode",
             "supported_reasoning_levels": [["effort": "medium", "description": "unchanged"]], "capabilities": ["images": true, "tools": ["shell", "search"]]],
            ["slug": "gpt-6-astra", "display_name": "Astra", "context_window": 400000, "max_context_window": 600000,
             "auto_compact_token_limit": 250000, "effective_context_window_percent": 95, "visibility": "list", "base_instructions": "astra original"],
            ["slug": "hidden-model", "display_name": "Hidden", "context_window": 200000, "max_context_window": 272000,
             "visibility": "hide", "base_instructions": "hidden original", "optional": NSNull()]
        ] as [[String: Any]]]
    }
}
