import Foundation
import CryptoKit
import Darwin

struct FileChange {
    let path: URL
    let before: Data?
    let after: Data?
}

struct SaveResult {
    let backupDirectory: URL
    let changedFiles: Int
}

enum ConfigEngine {
    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct Manifest: Codable {
        let version: Int
        let createdAt: String
        let entries: [ManifestEntry]
    }

    private struct ManifestEntry: Codable {
        let path: String
        let existed: Bool
        let originalHash: String?
        let originalSize: Int?
        let backupFile: String?
        let savedHash: String?
        let savedExisted: Bool
    }

    static func decode(_ data: Data) throws -> String {
        guard String(data: data, encoding: .utf8) != nil else {
            throw Failure(message: "配置不是有效的 UTF-8；已拒绝修改。")
        }
        // Foundation's encoding initializer strips a leading BOM; the validated decoder does not.
        return String(decoding: data, as: UTF8.self)
    }

    static func encode(_ string: String, bom: Bool) -> Data {
        var body = string
        if body.first == "\u{FEFF}" { body.removeFirst() }
        var result = bom ? Data([0xEF, 0xBB, 0xBF]) : Data()
        result.append(Data(body.utf8))
        return result
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func quote(_ string: String) -> String {
        var result = "\""
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x22: result += "\\\""
            case 0x5C: result += "\\\\"
            case 0x08: result += "\\b"
            case 0x09: result += "\\t"
            case 0x0A: result += "\\n"
            case 0x0C: result += "\\f"
            case 0x0D: result += "\\r"
            case 0x00...0x1F, 0x7F: result += String(format: "\\u%04X", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }

    static func readRoot(_ string: String, key: String) throws -> String? {
        try validateRootName(key)
        let document = try TOMLDocument(string)
        if document.complexRoots.contains(key) {
            throw Failure(message: "根键 \(key) 由点键或表定义，不能作为标量读取。")
        }
        guard let entry = document.roots[key] else { return nil }
        let raw = String(document.characters[entry.valueRange])
        return try scalar(raw, allowBoolean: false)
    }

    static func patchRoot(_ string: String, changes: [String: String?]) throws -> String {
        let document = try TOMLDocument(string)
        var replacements: [(Range<Int>, String)] = []
        var additions: [(String, String)] = []
        for key in changes.keys.sorted() {
            try validateRootName(key)
            if document.complexRoots.contains(key) {
                throw Failure(message: "根键 \(key) 由点键或表定义，已拒绝覆盖。")
            }
            let desired = changes[key]!
            if let desired { _ = try scalar(desired, allowBoolean: true) }
            if let entry = document.roots[key] {
                _ = try scalar(String(document.characters[entry.valueRange]), allowBoolean: true)
                if let desired {
                    replacements.append((entry.valueRange, desired))
                } else {
                    // Keep a trailing annotation as a standalone comment when removing its key.
                    let tail = Array(document.characters[entry.valueRange.upperBound..<entry.statementRange.upperBound])
                    let comment = tail.firstIndex(of: "#").map { String(tail[$0...]) } ?? ""
                    replacements.append((entry.statementRange, comment))
                }
            } else if let desired {
                additions.append((key, desired))
            }
        }
        if !additions.isEmpty {
            let offset = document.insertionOffset
            let newline = string.contains("\r\n") ? "\r\n" : "\n"
            var insertion = additions.map { "\($0.0) = \($0.1)" }.joined(separator: newline) + newline
            if offset > 0, !isNewline(document.characters[offset - 1]), document.characters[offset - 1] != "\u{FEFF}" {
                insertion = newline + insertion
            }
            replacements.append((offset..<offset, insertion))
        }
        var result = document.characters
        // At equal offsets apply insertion first so replacing a preceding range remains stable.
        for replacement in replacements.sorted(by: {
            if $0.0.lowerBound == $1.0.lowerBound { return $0.0.isEmpty && !$1.0.isEmpty }
            return $0.0.lowerBound > $1.0.lowerBound
        }) {
            result.replaceSubrange(replacement.0, with: Array(replacement.1))
        }
        let output = String(result)
        _ = try TOMLDocument(output)
        return output
    }

    static func snapshot(_ url: URL) throws -> Data? {
        let url = try checkedURL(url)
        let parent: Int32
        do { parent = try directoryFD(url.deletingLastPathComponent(), create: false) }
        catch let error as POSIXFailure where error.code == ENOENT { return nil }
        defer { close(parent) }
        return try readFile(parent: parent, name: url.lastPathComponent)
    }

    static func saveBatch(_ requested: [FileChange], backupRoot: URL) throws -> SaveResult {
        var seen = Set<String>()
        let changes = try requested.map { change -> FileChange in
            let path = try checkedURL(change.path)
            guard seen.insert(path.path).inserted else { throw Failure(message: "同一批保存包含重复文件：\(path.path)") }
            guard try snapshot(path) == change.before else { throw Failure(message: "文件已被其他程序修改，请重新读取：\(path.path)") }
            // Unchanged entries are read-only concurrency guards (for example an imported catalog).
            // Verify every snapshot, but require write permission only for actual mutations.
            if change.before != change.after { try writableTarget(path) }
            return FileChange(path: path, before: change.before, after: change.after)
        }.filter { $0.before != $0.after }
        let backupRoot = try checkedURL(backupRoot)
        let rootFD = try directoryFD(backupRoot, create: true)
        defer { close(rootFD) }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backup = backupRoot.appendingPathComponent("\(stamp)-\(UUID().uuidString)", isDirectory: true)
        let backupFD = try directoryFD(backup, create: true)
        close(backupFD)
        var entries: [ManifestEntry] = []
        for (index, change) in changes.enumerated() {
            let name = change.before == nil ? nil : String(format: "original-%04d.bin", index)
            if let bytes = change.before, let name {
                try replace(FileChange(path: backup.appendingPathComponent(name), before: nil, after: bytes))
            }
            entries.append(ManifestEntry(path: change.path.path, existed: change.before != nil,
                                         originalHash: change.before.map(hash), originalSize: change.before?.count,
                                         backupFile: name, savedHash: change.after.map(hash), savedExisted: change.after != nil))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifest = Manifest(version: 1, createdAt: ISO8601DateFormatter().string(from: Date()), entries: entries)
        try replace(FileChange(path: backup.appendingPathComponent("manifest.json"), before: nil, after: encoder.encode(manifest)))
        var attempted: [FileChange] = []
        do {
            // Detect an external edit while backups were being created, before touching any target.
            for change in changes {
                guard try snapshot(change.path) == change.before else {
                    throw Failure(message: "备份期间文件发生变化，请重新读取：\(change.path.path)")
                }
            }
            for change in changes {
                attempted.append(change)
                try replace(change)
            }
        } catch {
            var remaining: [String] = []
            for change in attempted.reversed() {
                do {
                    guard try snapshot(change.path) == change.after else {
                        remaining.append(change.path.path)
                        continue
                    }
                    try replace(FileChange(path: change.path, before: change.after, after: change.before))
                } catch { remaining.append(change.path.path) }
            }
            let suffix = remaining.isEmpty ? "已恢复本批次中仍未再次变化的文件。" : "以下文件已再次变化或无法回滚，未强行覆盖：\(remaining.joined(separator: "、"))。"
            throw Failure(message: "保存失败：\(error.localizedDescription) \(suffix) 原始备份：\(backup.path)")
        }
        return SaveResult(backupDirectory: backup, changedFiles: changes.count)
    }

    static func planRestore(backupDirectory: URL, allowedRoot: URL) throws -> [FileChange] {
        let backup = try checkedURL(backupDirectory)
        let allowed = try checkedURL(allowedRoot)
        // Inspect every existing ancestor even when the restore target does not yet exist.
        do { let fd = try directoryFD(allowed, create: false); close(fd) }
        catch let error as POSIXFailure where error.code == ENOENT { }
        guard let bytes = try snapshot(backup.appendingPathComponent("manifest.json")) else {
            throw Failure(message: "备份缺少 manifest.json。")
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: bytes)
        guard manifest.version == 1 else { throw Failure(message: "不支持的备份版本。") }
        var seen = Set<String>()
        var plan: [FileChange] = []
        for entry in manifest.entries {
            guard entry.path.hasPrefix("/"), !entry.path.split(separator: "/").contains("..") else {
                throw Failure(message: "备份清单包含路径穿越。")
            }
            let target = try checkedURL(URL(fileURLWithPath: entry.path))
            guard target.path.hasPrefix(allowed.path + "/"), seen.insert(target.path).inserted else {
                throw Failure(message: "备份目标越出允许目录或重复：\(target.path)")
            }
            let original: Data?
            if entry.existed {
                guard let file = entry.backupFile, file.hasPrefix("original-"), file.hasSuffix(".bin"),
                      !file.contains("/"), !file.contains("\\"), !file.contains(".."),
                      let expectedHash = entry.originalHash, let expectedSize = entry.originalSize,
                      let stored = try snapshot(backup.appendingPathComponent(file)),
                      stored.count == expectedSize, hash(stored) == expectedHash else {
                    throw Failure(message: "原始备份缺失、路径不安全或哈希不匹配：\(entry.path)")
                }
                original = stored
            } else {
                guard entry.backupFile == nil, entry.originalHash == nil, entry.originalSize == nil else {
                    throw Failure(message: "备份的不存在状态不一致。")
                }
                original = nil
            }
            guard entry.savedExisted == (entry.savedHash != nil) else { throw Failure(message: "备份的保存状态不一致。") }
            plan.append(FileChange(path: target, before: try snapshot(target), after: original))
        }
        return plan
    }

    // Directory descriptors and O_NOFOLLOW prevent symlink traversal during reads and writes.
    private struct POSIXFailure: LocalizedError {
        let code: Int32
        let action: String
        var errorDescription: String? { "\(action)：\(String(cString: strerror(code)))" }
    }

    private static func checkedURL(_ url: URL) throws -> URL {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.pathComponents.contains(".."),
              !url.lastPathComponent.isEmpty, url.lastPathComponent != "/" else {
            throw Failure(message: "只允许明确的绝对本地文件路径。")
        }
        let normalized = url.standardizedFileURL
        let pieces = normalized.pathComponents
        guard !pieces.contains("Mobile Documents"), !pieces.contains("com~apple~CloudDocs"),
              !pieces.contains("CloudDocs"), !normalized.path.contains("com.apple.CloudDocs") else {
            throw Failure(message: "iCloud 云盘需要人工确认，本次操作已拒绝访问。")
        }
        return normalized
    }

    private static func directoryFD(_ url: URL, create: Bool) throws -> Int32 {
        let url = url.path == "/" ? url : try checkedURL(url)
        var current = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { throw POSIXFailure(code: errno, action: "打开文件系统根目录") }
        do {
            for component in url.pathComponents.dropFirst() {
                var next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if next < 0, errno == ENOENT, create {
                    guard mkdirat(current, component, 0o700) == 0 || errno == EEXIST else {
                        throw POSIXFailure(code: errno, action: "创建目录 \(url.path)")
                    }
                    next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
                guard next >= 0 else { throw POSIXFailure(code: errno, action: "安全访问目录 \(url.path)") }
                close(current)
                current = next
            }
            return current
        } catch { close(current); throw error }
    }

    private static func readFile(parent: Int32, name: String) throws -> Data? {
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw POSIXFailure(code: errno, action: "安全读取 \(name)") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw POSIXFailure(code: errno, action: "检查文件 \(name)") }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw Failure(message: "目标必须是普通文件：\(name)") }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw POSIXFailure(code: errno, action: "读取文件 \(name)") }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        var after = stat()
        guard fstat(fd, &after) == 0, info.st_size == after.st_size,
              info.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              info.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              info.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              info.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            throw Failure(message: "读取期间文件发生变化：\(name)")
        }
        return data
    }

    private static func writableTarget(_ path: URL) throws {
        let parent: Int32
        do { parent = try directoryFD(path.deletingLastPathComponent(), create: false) }
        catch let error as POSIXFailure where error.code == ENOENT { return }
        defer { close(parent) }
        try writableTarget(parent: parent, name: path.lastPathComponent, path: path.path)
    }

    private static func writableTarget(parent: Int32, name: String, path: String) throws {
        var info = stat()
        if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return }
            throw POSIXFailure(code: errno, action: "检查写权限 \(path)")
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw Failure(message: "只允许修改普通文件：\(path)") }
        // A writable parent permits rename over 0444. Respect the file's explicit read-only state.
        guard (info.st_mode & 0o222) != 0, faccessat(parent, name, W_OK, AT_EACCESS) == 0 else {
            throw Failure(message: "文件是只读状态或当前用户无写权限，已拒绝覆盖：\(path)")
        }
    }

    private static func replace(_ change: FileChange) throws {
        let path = try checkedURL(change.path)
        let parentURL = path.deletingLastPathComponent()
        let parent = try directoryFD(parentURL, create: change.after != nil)
        defer { close(parent) }
        guard try readFile(parent: parent, name: path.lastPathComponent) == change.before else {
            throw Failure(message: "保存前文件发生变化：\(path.path)")
        }
        try writableTarget(parent: parent, name: path.lastPathComponent, path: path.path)
        var oldInfo = stat()
        let existed = fstatat(parent, path.lastPathComponent, &oldInfo, AT_SYMLINK_NOFOLLOW) == 0
        let temporary = ".context-helper-\(UUID().uuidString).tmp"
        var staged = false
        defer { if staged { _ = unlinkat(parent, temporary, 0) } }
        if let data = change.after {
            let fd = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw POSIXFailure(code: errno, action: "创建同目录临时文件") }
            staged = true
            do {
                try data.withUnsafeBytes { buffer in
                    var offset = 0
                    while offset < buffer.count {
                        let count = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                        if count < 0, errno == EINTR { continue }
                        guard count > 0 else { throw POSIXFailure(code: errno, action: "写入临时文件") }
                        offset += count
                    }
                }
                if existed, fchmod(fd, oldInfo.st_mode & 0o777) != 0 { throw POSIXFailure(code: errno, action: "保留文件权限") }
                guard fsync(fd) == 0 else { throw POSIXFailure(code: errno, action: "同步临时文件") }
                close(fd)
            } catch { close(fd); throw error }
            guard try readFile(parent: parent, name: temporary) == data else { throw Failure(message: "临时文件校验失败。") }
        }
        guard try readFile(parent: parent, name: path.lastPathComponent) == change.before else {
            throw Failure(message: "写入前文件已再次变化：\(path.path)")
        }
        try writableTarget(parent: parent, name: path.lastPathComponent, path: path.path)
        let currentParent = try directoryFD(parentURL, create: false)
        var first = stat(), second = stat()
        let sameParent = fstat(parent, &first) == 0 && fstat(currentParent, &second) == 0 && first.st_dev == second.st_dev && first.st_ino == second.st_ino
        close(currentParent)
        guard sameParent else { throw Failure(message: "保存期间父目录发生变化。") }
        if change.after != nil {
            guard renameat(parent, temporary, parent, path.lastPathComponent) == 0 else { throw POSIXFailure(code: errno, action: "原子替换配置") }
            staged = false
        } else if change.before != nil {
            guard unlinkat(parent, path.lastPathComponent, 0) == 0 else { throw POSIXFailure(code: errno, action: "移除本次恢复的不再存在文件") }
        }
        guard fsync(parent) == 0 else { throw POSIXFailure(code: errno, action: "同步配置目录") }
        guard try snapshot(path) == change.after else { throw Failure(message: "写后校验失败或文件已再次变化：\(path.path)") }
    }

    // This parser records spans; it never reserializes unrelated TOML.
    private struct RootEntry {
        let valueRange: Range<Int>
        let statementRange: Range<Int>
    }

    private struct TOMLDocument {
        let characters: [Character]
        var roots: [String: RootEntry] = [:]
        var complexRoots = Set<String>()
        var insertionOffset: Int

        init(_ text: String) throws {
            characters = Array(text)
            insertionOffset = characters.count
            var cursor = characters.first == "\u{FEFF}" ? 1 : 0
            var table: [String] = []
            var leaves = Set<[String]>()
            var tables = Set<[String]>()
            var arraySerial = 0
            var arrayTables = Set<[String]>()
            var arrayScope: [String]? = nil
            while cursor < characters.count {
                let lineStart = cursor
                while cursor < characters.count, characters[cursor] == " " || characters[cursor] == "\t" || characters[cursor] == "\r" { cursor += 1 }
                if cursor == characters.count { break }
                if isNewline(characters[cursor]) { cursor += 1; continue }
                if characters[cursor] == "#" {
                    while cursor < characters.count, !isNewline(characters[cursor]) { cursor += 1 }
                    if cursor < characters.count { cursor += 1 }
                    continue
                }
                let start = cursor
                let statement = try scanStatement(characters, start: start)
                cursor = statement.end
                let raw = String(characters[start..<statement.contentEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.first == "[" {
                    if insertionOffset == characters.count { insertionOffset = lineStart }
                    let array = raw.hasPrefix("[[")
                    let delimiter = array ? 2 : 1
                    guard raw.hasSuffix(array ? "]]" : "]"), raw.count > delimiter * 2 else { throw Failure(message: "TOML 表头格式不支持或不完整。") }
                    table = try keyPath(String(raw.dropFirst(delimiter).dropLast(delimiter)))
                    guard !leaves.contains(where: { isPrefix($0, of: table) }) else { throw Failure(message: "TOML 点键与表冲突。") }
                    if array {
                        guard !tables.contains(table) else { throw Failure(message: "TOML 表与数组表冲突。") }
                        arrayTables.insert(table)
                    } else {
                        guard !arrayTables.contains(table), tables.insert(table).inserted else { throw Failure(message: "TOML 包含重复或冲突表头。") }
                    }
                    if array {
                        arraySerial += 1
                        arrayScope = table + ["#array-\(arraySerial)"]
                    } else { arrayScope = nil }
                    complexRoots.insert(table[0])
                    continue
                }
                let equal = try assignmentEqual(characters, range: start..<statement.contentEnd)
                let path = try keyPath(String(characters[start..<equal]))
                let full = (arrayScope ?? table) + path
                guard !leaves.contains(where: { isPrefix($0, of: full) || isPrefix(full, of: $0) }),
                      !tables.contains(where: { isPrefix(full, of: $0) }) else { throw Failure(message: "TOML 包含重复键或点键冲突。") }
                leaves.insert(full)
                var valueStart = equal + 1
                while valueStart < statement.contentEnd, characters[valueStart].isWhitespace { valueStart += 1 }
                guard valueStart < statement.contentEnd else { throw Failure(message: "TOML 键没有值。") }
                if table.isEmpty {
                    if path.count == 1 {
                        roots[path[0]] = RootEntry(valueRange: valueStart..<statement.contentEnd, statementRange: lineStart..<statement.end)
                    } else { complexRoots.insert(path[0]) }
                }
            }
        }
    }

    private static func isPrefix(_ first: [String], of second: [String]) -> Bool {
        first.count <= second.count && Array(second.prefix(first.count)) == first
    }

    private static func isNewline(_ character: Character) -> Bool {
        character == "\n" || character == "\r\n"
    }

    private static func scanStatement(_ chars: [Character], start: Int) throws -> (end: Int, contentEnd: Int) {
        var index = start, last = start
        var quote: Character? = nil
        var triple = false, escaped = false
        var brackets: [Character] = []
        while index < chars.count {
            let c = chars[index]
            if let q = quote {
                last = index + 1
                if q == "\"", escaped { escaped = false; index += 1; continue }
                if q == "\"", c == "\\" { escaped = true; index += 1; continue }
                if c == q {
                    if triple {
                        if index + 2 < chars.count, chars[index + 1] == q, chars[index + 2] == q {
                            quote = nil; index += 3; last = index; continue
                        }
                    } else { quote = nil }
                }
                if !triple, isNewline(c) || c == "\r" { throw Failure(message: "TOML 单行字符串意外换行。") }
                index += 1; continue
            }
            if c == "#" {
                while index < chars.count, !isNewline(chars[index]) { index += 1 }
                if brackets.isEmpty { return (index < chars.count ? index + 1 : index, last) }
                continue
            }
            if c == "\"" || c == "'" {
                quote = c
                triple = index + 2 < chars.count && chars[index + 1] == c && chars[index + 2] == c
                index += triple ? 3 : 1; last = index; continue
            }
            if c == "[" || c == "{" { brackets.append(c) }
            if c == "]" || c == "}" {
                guard brackets.popLast() == (c == "]" ? "[" : "{") else { throw Failure(message: "TOML 括号不匹配。") }
            }
            if isNewline(c), brackets.isEmpty { return (index + 1, last) }
            if !c.isWhitespace { last = index + 1 }
            index += 1
        }
        guard quote == nil, brackets.isEmpty else { throw Failure(message: "TOML 字符串或集合未结束。") }
        return (index, last)
    }

    private static func assignmentEqual(_ chars: [Character], range: Range<Int>) throws -> Int {
        var quote: Character? = nil, escaped = false
        for index in range {
            let c = chars[index]
            if let q = quote {
                if q == "\"", escaped { escaped = false; continue }
                if q == "\"", c == "\\" { escaped = true; continue }
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" { quote = c }
            else if c == "=" { return index }
        }
        throw Failure(message: "TOML 语句缺少等号。")
    }

    private static func validateRootName(_ name: String) throws {
        guard matches(name, "^[A-Za-z0-9_-]+$") else { throw Failure(message: "只允许单个 TOML 根键。") }
    }

    private static func keyPath(_ raw: String) throws -> [String] {
        let chars = Array(raw)
        var index = 0
        var pieces: [String] = []
        while index < chars.count {
            while index < chars.count, chars[index] == " " || chars[index] == "\t" { index += 1 }
            guard index < chars.count else { throw Failure(message: "TOML 点键不完整。") }
            let start = index
            let piece: String
            if chars[index] == "\"" || chars[index] == "'" {
                let quote = chars[index]
                index += 1
                var escaped = false, ended = false
                while index < chars.count {
                    let c = chars[index]
                    if quote == "\"", escaped { escaped = false; index += 1; continue }
                    if quote == "\"", c == "\\" { escaped = true; index += 1; continue }
                    index += 1
                    if c == quote { ended = true; break }
                }
                guard ended else { throw Failure(message: "TOML 引号键未结束。") }
                piece = try parseString(String(chars[start..<index]))
            } else {
                while index < chars.count, chars[index] != ".", chars[index] != " ", chars[index] != "\t" { index += 1 }
                piece = String(chars[start..<index])
                try validateRootName(piece)
            }
            pieces.append(piece)
            while index < chars.count, chars[index] == " " || chars[index] == "\t" { index += 1 }
            if index == chars.count { break }
            guard chars[index] == "." else { throw Failure(message: "TOML 键格式不支持。") }
            index += 1
            guard index < chars.count else { throw Failure(message: "TOML 点键不完整。") }
        }
        guard !pieces.isEmpty else { throw Failure(message: "TOML 键为空。") }
        return pieces
    }

    private static func matches(_ string: String, _ pattern: String) -> Bool {
        string.range(of: pattern, options: .regularExpression) != nil
    }

    private static func scalar(_ raw: String, allowBoolean: Bool) throws -> String {
        let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.first == "\"" || raw.first == "'" { return try parseString(raw) }
        if allowBoolean, raw == "true" || raw == "false" { return raw }
        let integer = "^[+-]?(?:0|[1-9](?:_?[0-9])*)$"
        let float = "^[+-]?(?:(?:0|[1-9](?:_?[0-9])*)\\.[0-9](?:_?[0-9])*(?:[eE][+-]?[0-9](?:_?[0-9])*)?|(?:0|[1-9](?:_?[0-9])*)[eE][+-]?[0-9](?:_?[0-9])*)$"
        if matches(raw, integer) || matches(raw, float) || matches(raw, "^[+-]?(?:inf|nan)$") {
            return raw.replacingOccurrences(of: "_", with: "")
        }
        for (prefix, radix, pattern) in [("0x", 16, "^0x[0-9a-fA-F](?:_?[0-9a-fA-F])*$"), ("0o", 8, "^0o[0-7](?:_?[0-7])*$"), ("0b", 2, "^0b[01](?:_?[01])*$")] {
            if matches(raw, pattern), let value = UInt64(raw.dropFirst(prefix.count).replacingOccurrences(of: "_", with: ""), radix: radix) { return String(value) }
        }
        throw Failure(message: "目标根键使用了不支持的复杂值或无效标量；已拒绝修改。")
    }

    private static func parseString(_ raw: String) throws -> String {
        let chars = Array(raw)
        guard let quote = chars.first, quote == "\"" || quote == "'" else { throw Failure(message: "无效 TOML 字符串。") }
        let triple = chars.count >= 6 && chars.prefix(3).allSatisfy { $0 == quote }
        let delimiter = triple ? 3 : 1
        guard chars.count >= delimiter * 2, chars.suffix(delimiter).allSatisfy({ $0 == quote }) else { throw Failure(message: "TOML 字符串未结束。") }
        var body = Array(chars[delimiter..<(chars.count - delimiter)])
        if triple {
            if let first = body.first, isNewline(first) { body.removeFirst() }
        }
        var result = "", index = 0
        while index < body.count {
            let c = body[index]
            if !triple, c == quote || isNewline(c) || c == "\r" { throw Failure(message: "无效单行 TOML 字符串。") }
            if triple, c == quote, index + 2 < body.count, body[index + 1] == quote, body[index + 2] == quote { throw Failure(message: "TOML 字符串带有多余结束符。") }
            if c.unicodeScalars.contains(where: { ($0.value < 0x20 && $0.value != 9 && !(triple && ($0.value == 10 || $0.value == 13))) || $0.value == 0x7F }) { throw Failure(message: "TOML 字符串含未转义控制字符。") }
            if quote == "'" || c != "\\" { result.append(c); index += 1; continue }
            index += 1
            guard index < body.count else { throw Failure(message: "TOML 转义不完整。") }
            let escaped = body[index]
            if triple, escaped.isWhitespace {
                var whitespace = index
                while whitespace < body.count, body[whitespace] == " " || body[whitespace] == "\t" { whitespace += 1 }
                guard whitespace < body.count, isNewline(body[whitespace]) || body[whitespace] == "\r" else { throw Failure(message: "无效 TOML 多行续行。") }
                while whitespace < body.count, body[whitespace].isWhitespace { whitespace += 1 }
                index = whitespace; continue
            }
            switch escaped {
            case "b": result.append("\u{8}")
            case "t": result.append("\t")
            case "n": result.append("\n")
            case "f": result.append("\u{C}")
            case "r": result.append("\r")
            case "\"": result.append("\"")
            case "\\": result.append("\\")
            case "u", "U":
                let count = escaped == "u" ? 4 : 8
                guard index + count < body.count else { throw Failure(message: "TOML Unicode 转义不完整。") }
                let hex = String(body[(index + 1)...(index + count)])
                guard matches(hex, "^[0-9a-fA-F]+$"), let number = UInt32(hex, radix: 16), let scalar = UnicodeScalar(number) else { throw Failure(message: "无效 TOML Unicode 转义。") }
                result.unicodeScalars.append(scalar)
                index += count
            default: throw Failure(message: "不支持的 TOML 字符串转义。")
            }
            index += 1
        }
        return result
    }
}
