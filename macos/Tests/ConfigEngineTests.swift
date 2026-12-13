import Foundation

enum ConfigEngineTests {
    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func run() throws -> Int {
        var passed = 0
        func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            guard try condition() else { throw Failure(message: "ConfigEngine 测试失败：\(message)") }
            passed += 1
        }
        func rejects(_ message: String, _ action: () throws -> Void) throws {
            do { try action() }
            catch { passed += 1; return }
            throw Failure(message: "ConfigEngine 应拒绝：\(message)")
        }

        let base = PublicTestPaths.root
        let root = base.appendingPathComponent("ConfigEngine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        print("ConfigEngine 隔离测试目录：\(root.path)")

        let source = "\u{FEFF}# 保留开头注释\r\nmodel = \"old\" # 用户标注\r\nmodel_context_window = 128_000\r\n\r\n[model_providers.custom]\r\nname = '自定义'\r\nbase_url = \"https://example.invalid\"\r\n"
        let original = ConfigEngine.encode(source, bom: true)
        try check(try ConfigEngine.decode(original) == source, "UTF-8 BOM 解码保持原字符串")
        try check(ConfigEngine.encode(source, bom: true).prefix(6) != Data([0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF]), "BOM 不重复")
        try rejects("非法 UTF-8") { _ = try ConfigEngine.decode(Data([0xFF, 0xFE])) }
        try check(try ConfigEngine.readRoot(source, key: "model") == "old", "读取根字符串")
        try check(try ConfigEngine.readRoot(source, key: "model_context_window") == "128000", "读取带下划线数值")
        try check(try ConfigEngine.readRoot(source, key: "missing") == nil, "不存在的根键")
        let patched = try ConfigEngine.patchRoot(source, changes: ["model": ConfigEngine.quote("new"), "model_auto_compact_token_limit": "100000"])
        try check(patched.hasPrefix("\u{FEFF}# 保留开头注释\r\nmodel = \"new\" # 用户标注\r\n"), "BOM、CRLF、注释保持")
        try check(patched.contains("[model_providers.custom]\r\nname = '自定义'\r\nbase_url = \"https://example.invalid\"\r\n"), "嵌套表原字节文本保持")
        try check(try ConfigEngine.readRoot(patched, key: "model_auto_compact_token_limit") == "100000", "新根键置于表前")
        var removals: [String: String?] = [:]
        removals.updateValue(nil, forKey: "model")
        let removed = try ConfigEngine.patchRoot(source, changes: removals)
        try check(try ConfigEngine.readRoot(removed, key: "model") == nil, "nil 确实删除键")
        try check(removed.contains("# 用户标注\r\n"), "删键后保留尾注释")
        let multiline = "model = \"\"\"\nold\nmodel\"\"\" # 说明\nvalues = [\n  \"x\", # 集合注释\n  { a = 1, b = 'b' },\n]\n[features]\nenabled = true\n"
        try check(try ConfigEngine.readRoot(multiline, key: "model") == "old\nmodel", "读取多行字符串")
        let multiPatch = try ConfigEngine.patchRoot(multiline, changes: ["model": ConfigEngine.quote("next")])
        try check(multiPatch.contains("model = \"next\" # 说明\nvalues = [\n  \"x\", # 集合注释\n  { a = 1, b = 'b' },\n]\n"), "复杂非目标根值原文保持")
        let special = "引号\"、斜线\\、换行\n、控制\u{1}、emoji 🌟"
        try check(try ConfigEngine.readRoot("model = \(ConfigEngine.quote(special))\n", key: "model") == special, "字符串转义往返")
        try check(try ConfigEngine.readRoot("model_context_window = 0xF_F\n", key: "model_context_window") == "255", "十六进制数值解码")
        let noNewline = try ConfigEngine.patchRoot("model = 'old'", changes: ["model_context_window": "42"])
        try check(noNewline == "model = 'old'\nmodel_context_window = 42\n", "无尾换行文件新增键")
        try rejects("重复根键") { _ = try ConfigEngine.patchRoot("model='a'\n\"model\"='b'\n", changes: ["model": "'c'"]) }
        try rejects("点键覆盖根键") { _ = try ConfigEngine.patchRoot("model.other='a'\n", changes: ["model": "'c'"]) }
        try rejects("根键与点键冲突") { _ = try ConfigEngine.patchRoot("model='a'\nmodel.other='b'\n", changes: ["model": "'c'"]) }
        try rejects("表定义根键") { _ = try ConfigEngine.patchRoot("[model]\nname='a'\n", changes: ["model": "'c'"]) }
        try rejects("重复表") { _ = try ConfigEngine.patchRoot("[features]\na=true\n[features]\nb=false\n", changes: ["model": "'c'"]) }
        try rejects("表和数组表冲突") { _ = try ConfigEngine.patchRoot("[[providers]]\na=1\n[providers]\nb=2\n", changes: ["model": "'c'"]) }
        try rejects("复杂目标值") { _ = try ConfigEngine.patchRoot("model=['a','b']\n", changes: ["model": "'c'"]) }
        try rejects("字符串内注入新键") { _ = try ConfigEngine.patchRoot("model='a'\n", changes: ["model": "'b'\nevil=true"]) }
        try rejects("未结束多行字符串") { _ = try ConfigEngine.patchRoot("model=\"\"\"broken\n", changes: ["model": "'c'"]) }

        let configRoot = root.appendingPathComponent(".codex", isDirectory: true)
        let backups = root.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: configRoot, withIntermediateDirectories: true)
        let config = configRoot.appendingPathComponent("config.toml")
        let catalog = configRoot.appendingPathComponent("models.json")
        try original.write(to: config)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: config.path)
        let next = ConfigEngine.encode(patched, bom: true)
        let result = try ConfigEngine.saveBatch([FileChange(path: config, before: original, after: next), FileChange(path: catalog, before: nil, after: Data("{\"models\":[]}".utf8))], backupRoot: backups)
        try check(result.changedFiles == 2, "跨文件批次完成")
        try check(try ConfigEngine.snapshot(config) == next, "保存后目标字节准确")
        try check(try ConfigEngine.snapshot(result.backupDirectory.appendingPathComponent("original-0000.bin")) == original, "备份保留原始 BOM 字节")
        let permissions = try FileManager.default.attributesOfItem(atPath: config.path)[.posixPermissions] as? NSNumber
        try check(permissions?.intValue == 0o640, "保留原文件权限")
        let restore = try ConfigEngine.planRestore(backupDirectory: result.backupDirectory, allowedRoot: configRoot)
        _ = try ConfigEngine.saveBatch(restore, backupRoot: backups)
        try check(try ConfigEngine.snapshot(config) == original, "恢复原始字节")
        try check(try ConfigEngine.snapshot(catalog) == nil, "恢复原本不存在的文件")
        try rejects("过期并发快照") { _ = try ConfigEngine.saveBatch([FileChange(path: config, before: next, after: Data())], backupRoot: backups) }
        try check(try ConfigEngine.snapshot(config) == original, "拒绝过期快照没有修改文件")
        try rejects("重复批次路径") { _ = try ConfigEngine.saveBatch([FileChange(path: config, before: original, after: next), FileChange(path: config, before: original, after: next)], backupRoot: backups) }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: config.path)
        try rejects("父目录可写时显式只读文件仍不能被 rename 覆盖") { _ = try ConfigEngine.saveBatch([FileChange(path: config, before: original, after: next)], backupRoot: backups) }
        try check(try ConfigEngine.snapshot(config) == original, "只读拒绝后字节保持")
        try check((try FileManager.default.attributesOfItem(atPath: config.path)[.posixPermissions] as? NSNumber)?.intValue == 0o444, "只读拒绝后权限保持")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: config.path)
        let readOnlySource = configRoot.appendingPathComponent("official-models.json")
        let sourceBytes = Data("{\"models\":[{\"slug\":\"official-test\"}]}".utf8)
        try sourceBytes.write(to: readOnlySource)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnlySource.path)
        let guardedSave = try ConfigEngine.saveBatch([
            FileChange(path: readOnlySource, before: sourceBytes, after: sourceBytes),
            FileChange(path: config, before: original, after: next)
        ], backupRoot: backups)
        try check(guardedSave.changedFiles == 1, "只读来源仅作并发guard不计入变化文件")
        try check(try ConfigEngine.snapshot(config) == next, "只读来源guard允许另一配置正常保存")
        try check(try ConfigEngine.snapshot(readOnlySource) == sourceBytes, "只读官方模型来源字节保持")
        try check((try FileManager.default.attributesOfItem(atPath: readOnlySource.path)[.posixPermissions] as? NSNumber)?.intValue == 0o444, "只读官方模型来源权限保持")
        _ = try ConfigEngine.saveBatch(ConfigEngine.planRestore(backupDirectory: guardedSave.backupDirectory, allowedRoot: configRoot), backupRoot: backups)
        let linkParent = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: linkParent, withDestinationURL: configRoot)
        try rejects("符号链接父目录") { _ = try ConfigEngine.snapshot(linkParent.appendingPathComponent("config.toml")) }
        let leafLink = configRoot.appendingPathComponent("linked.toml")
        try FileManager.default.createSymbolicLink(at: leafLink, withDestinationURL: config)
        try rejects("符号链接目标文件") { _ = try ConfigEngine.snapshot(leafLink) }
        try rejects("iCloud 路径") { _ = try ConfigEngine.snapshot(root.appendingPathComponent("Mobile Documents/config.toml")) }

        let manifestURL = result.backupDirectory.appendingPathComponent("manifest.json")
        let manifestBytes = try Data(contentsOf: manifestURL)
        var manifest = try JSONSerialization.jsonObject(with: manifestBytes) as! [String: Any]
        var entries = manifest["entries"] as! [[String: Any]]
        let goodEntries = entries
        entries[0]["path"] = root.appendingPathComponent("elsewhere.toml").path
        manifest["entries"] = entries
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        try rejects("恢复越出允许根目录") { _ = try ConfigEngine.planRestore(backupDirectory: result.backupDirectory, allowedRoot: configRoot) }
        entries = goodEntries
        entries[0]["path"] = configRoot.path + "/../elsewhere.toml"
        manifest["entries"] = entries
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        try rejects("恢复清单路径穿越") { _ = try ConfigEngine.planRestore(backupDirectory: result.backupDirectory, allowedRoot: configRoot) }
        try manifestBytes.write(to: manifestURL)
        let originalBackup = result.backupDirectory.appendingPathComponent("original-0000.bin")
        try Data("tampered".utf8).write(to: originalBackup)
        try rejects("原始备份哈希破坏") { _ = try ConfigEngine.planRestore(backupDirectory: result.backupDirectory, allowedRoot: configRoot) }
        try original.write(to: originalBackup)

        let locked = configRoot.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let second = locked.appendingPathComponent("second.toml")
        let secondBytes = Data("model='second'\n".utf8)
        try secondBytes.write(to: second)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        try rejects("第二个文件写失败") {
            _ = try ConfigEngine.saveBatch([FileChange(path: config, before: original, after: next), FileChange(path: second, before: secondBytes, after: Data("model='changed'\n".utf8))], backupRoot: backups)
        }
        try check(try ConfigEngine.snapshot(config) == original, "后续写失败时第一文件安全回滚")
        try check(try ConfigEngine.snapshot(second) == secondBytes, "失败文件保持原始字节")
        print("ConfigEngine：\(passed) 项检查通过")
        return passed
    }
}
