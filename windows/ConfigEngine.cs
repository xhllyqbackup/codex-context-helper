using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Web.Script.Serialization;

namespace CodexContextV2
{
    public class FileChange
    {
        public string Path;
        public byte[] Before;
        public byte[] After;
    }

    public class SaveResult
    {
        public string BackupDirectory;
        public string ManifestPath;
        public int ChangedFiles;
    }

    // Edits explicit root values only. It is intentionally not a TOML reserializer.
    public static class ConfigEngine
    {
        private static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);

        private sealed class RootEntry
        {
            public string Key;
            public int Start, End, ValueStart, ValueEnd, CommentStart;
        }

        private sealed class RootDocument
        {
            public List<RootEntry> Entries = new List<RootEntry>();
            public HashSet<string> DottedRoots = new HashSet<string>(StringComparer.Ordinal);
            public int TableStart = -1;
        }

        private sealed class Edit
        {
            public int Start, End;
            public string Value;
        }

        public sealed class BackupManifest
        {
            public int Version = 1;
            public string CreatedUtc;
            public string Status;
            public List<BackupEntry> Files = new List<BackupEntry>();
        }

        public sealed class BackupEntry
        {
            public string Path;
            public bool BeforeExists;
            public string BackupFile;
            public string Sha256;
            public bool AfterExists;
            public string AfterSha256;
        }

        private sealed class PendingFile
        {
            public string Path;
            public byte[] Before, After;
            public FileStream Stream;
            public string TempPath, RollbackPath;
            public byte[] RollbackBytes;
            public bool Applied;
            public bool Completed;
        }

        public static byte[] Encode(string text)
        {
            if (text == null) throw new ArgumentNullException("text");
            return Utf8.GetBytes(text);
        }

        public static byte[] Encode(string text, bool bom)
        {
            if (text == null) throw new ArgumentNullException("text");
            if (text.Length > 0 && text[0] == '\ufeff') text = text.Substring(1);
            return Utf8.GetBytes(bom ? "\ufeff" + text : text);
        }

        public static string Decode(byte[] bytes)
        {
            if (bytes == null) throw new ArgumentNullException("bytes");
            // U+FEFF remains in the text so Encode(Decode(bytes)) preserves a BOM.
            return Utf8.GetString(bytes);
        }

        public static bool Same(byte[] a, byte[] b)
        {
            if (a == null || b == null) return a == b;
            if (a.Length != b.Length) return false;
            for (int i = 0; i < a.Length; i++) if (a[i] != b[i]) return false;
            return true;
        }

        public static string ReadRoot(string text, string key)
        {
            ValidateKey(key);
            RootDocument doc = ScanRoot(text);
            foreach (RootEntry entry in doc.Entries)
            {
                if (entry.Key != key) continue;
                string value = text.Substring(entry.ValueStart, entry.ValueEnd - entry.ValueStart);
                if (value.Length > 0 && (value[0] == '\'' || value[0] == '"'))
                    return Unquote(value);
                return value;
            }
            return null;
        }

        public static string PatchRoot(string text, IDictionary<string, string> values)
        {
            if (values == null) throw new ArgumentNullException("values");
            RootDocument doc = ScanRoot(text);
            Dictionary<string, RootEntry> existing = new Dictionary<string, RootEntry>(StringComparer.Ordinal);
            foreach (RootEntry entry in doc.Entries) existing.Add(entry.Key, entry);
            List<Edit> edits = new List<Edit>();
            List<string> addedKeys = new List<string>();
            foreach (KeyValuePair<string, string> pair in values)
            {
                ValidateKey(pair.Key);
                if (pair.Value != null) ValidateLiteral(pair.Value);
                RootEntry entry;
                if (existing.TryGetValue(pair.Key, out entry))
                {
                    if (pair.Value != null)
                        edits.Add(new Edit { Start = entry.ValueStart, End = entry.ValueEnd, Value = pair.Value });
                    else
                    {
                        string comment = "";
                        if (entry.CommentStart >= 0)
                        {
                            int indentEnd = entry.Start;
                            while (indentEnd < text.Length && IsSpace(text[indentEnd])) indentEnd++;
                            comment = text.Substring(entry.Start, indentEnd - entry.Start)
                                + text.Substring(entry.CommentStart, entry.End - entry.CommentStart);
                        }
                        edits.Add(new Edit { Start = entry.Start, End = entry.End, Value = comment });
                    }
                }
                else if (pair.Value != null)
                {
                    if (doc.DottedRoots.Contains(pair.Key))
                        throw new FormatException("新增根级配置键与现有点式配置冲突：" + pair.Key);
                    addedKeys.Add(pair.Key);
                }
            }
            if (addedKeys.Count > 0)
            {
                addedKeys.Sort(StringComparer.Ordinal);
                int at = doc.TableStart < 0 ? text.Length : doc.TableStart;
                string newline = DetectNewline(text);
                StringBuilder addition = new StringBuilder();
                if (at > 0 && text[at - 1] != '\n' && text[at - 1] != '\r' && text[at - 1] != '\ufeff')
                    addition.Append(newline);
                foreach (string key in addedKeys)
                    addition.Append(key).Append(" = ").Append(values[key]).Append(newline);
                if (doc.TableStart >= 0) addition.Append(newline);
                edits.Add(new Edit { Start = at, End = at, Value = addition.ToString() });
            }
            edits.Sort(delegate(Edit a, Edit b) { return b.Start.CompareTo(a.Start); });
            StringBuilder output = new StringBuilder(text);
            foreach (Edit edit in edits) output.Remove(edit.Start, edit.End - edit.Start).Insert(edit.Start, edit.Value);
            return output.ToString();
        }

        private static void ValidateKey(string key)
        {
            if (String.IsNullOrEmpty(key)) throw new ArgumentException("配置键不能为空。");
            foreach (char c in key)
                if (!IsBare(c)) throw new ArgumentException("仅支持明确的根级配置键：" + key);
        }

        private static void ValidateLiteral(string value)
        {
            string candidate = "test_key = " + value;
            RootDocument doc = ScanRoot(candidate);
            if (doc.TableStart >= 0 || doc.Entries.Count != 1 || doc.Entries[0].CommentStart >= 0
                || doc.Entries[0].ValueEnd != candidate.TrimEnd().Length)
                throw new FormatException("配置值必须是一个完整的 TOML 字面量。");
        }

        private static bool IsBare(char c)
        {
            return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
                || c >= '0' && c <= '9' || c == '_' || c == '-';
        }

        private static bool IsSpace(char c) { return c == ' ' || c == '\t'; }
        private static bool IsNewline(char c) { return c == '\r' || c == '\n'; }

        private static int SkipLine(string text, int i)
        {
            while (i < text.Length && !IsNewline(text[i])) i++;
            if (i < text.Length && text[i] == '\r') i++;
            if (i < text.Length && text[i] == '\n') i++;
            return i;
        }

        private static string DetectNewline(string text)
        {
            int at = text.IndexOf('\n');
            if (at >= 0) return at > 0 && text[at - 1] == '\r' ? "\r\n" : "\n";
            return text.IndexOf('\r') >= 0 ? "\r" : Environment.NewLine;
        }

        private static RootDocument ScanRoot(string text)
        {
            if (text == null) throw new ArgumentNullException("text");
            RootDocument doc = new RootDocument();
            HashSet<string> seen = new HashSet<string>(StringComparer.Ordinal);
            HashSet<string> rootNames = new HashSet<string>(StringComparer.Ordinal);
            int i = text.Length > 0 && text[0] == '\ufeff' ? 1 : 0;
            while (i < text.Length)
            {
                int lineStart = i;
                while (i < text.Length && IsSpace(text[i])) i++;
                if (i == text.Length) break;
                if (text[i] == '#' || IsNewline(text[i])) { i = SkipLine(text, i); continue; }
                if (text[i] == '[')
                {
                    CheckTableHeader(text, i);
                    doc.TableStart = lineStart;
                    break;
                }
                List<string> parts = new List<string>();
                while (true)
                {
                    if (i >= text.Length) throw new FormatException("根级配置键不完整。");
                    int keyStart = i;
                    if (text[i] == '"' || text[i] == '\'')
                    {
                        i = ScanString(text, i, false);
                        parts.Add(Unquote(text.Substring(keyStart, i - keyStart)));
                    }
                    else
                    {
                        while (i < text.Length && IsBare(text[i])) i++;
                        if (i == keyStart) throw new FormatException("无法安全识别根级配置键。");
                        parts.Add(text.Substring(keyStart, i - keyStart));
                    }
                    while (i < text.Length && IsSpace(text[i])) i++;
                    if (i < text.Length && text[i] == '.')
                    {
                        i++;
                        while (i < text.Length && IsSpace(text[i])) i++;
                        continue;
                    }
                    break;
                }
                if (i >= text.Length || text[i] != '=') throw new FormatException("根级配置键缺少等号。");
                string normalized = SerializeKeyParts(parts);
                if (!seen.Add(normalized)) throw new FormatException("根级配置存在重复键：" + String.Join(".", parts.ToArray()));
                if (parts.Count == 1)
                {
                    if (rootNames.Contains(parts[0])) throw new FormatException("根级配置键与点式配置冲突：" + parts[0]);
                    rootNames.Add(parts[0]);
                }
                else
                {
                    foreach (RootEntry prior in doc.Entries)
                        if (prior.Key == parts[0]) throw new FormatException("点式配置与根级键冲突：" + parts[0]);
                    rootNames.Add(parts[0]);
                    doc.DottedRoots.Add(parts[0]);
                }
                i++;
                while (i < text.Length && IsSpace(text[i])) i++;
                int valueStart = i;
                int comment = -1;
                int brackets = 0, braces = 0;
                while (i < text.Length)
                {
                    char c = text[i];
                    if (c == '"' || c == '\'') { i = ScanString(text, i, true); continue; }
                    if (c == '#')
                    {
                        if (brackets == 0 && braces == 0) { comment = i; break; }
                        i = SkipLine(text, i); continue;
                    }
                    if (IsNewline(c) && brackets == 0 && braces == 0) break;
                    if (c == '[') brackets++;
                    else if (c == ']') { brackets--; if (brackets < 0) throw new FormatException("配置数组括号不匹配。"); }
                    else if (c == '{') braces++;
                    else if (c == '}') { braces--; if (braces < 0) throw new FormatException("配置内联表括号不匹配。"); }
                    i++;
                }
                if (brackets != 0 || braces != 0) throw new FormatException("配置值不完整，未执行修改。");
                int valueEnd = i;
                while (valueEnd > valueStart && Char.IsWhiteSpace(text[valueEnd - 1])) valueEnd--;
                if (valueEnd == valueStart) throw new FormatException("根级配置值为空。");
                int end = SkipLine(text, i);
                if (parts.Count == 1)
                    doc.Entries.Add(new RootEntry { Key = parts[0], Start = lineStart, End = end,
                        ValueStart = valueStart, ValueEnd = valueEnd, CommentStart = comment });
                i = end;
            }
            return doc;
        }

        private static string SerializeKeyParts(List<string> parts)
        {
            StringBuilder result = new StringBuilder();
            foreach (string part in parts) result.Append(part.Length).Append(':').Append(part);
            return result.ToString();
        }

        private static void CheckTableHeader(string text, int i)
        {
            int open = 1;
            i++;
            if (i < text.Length && text[i] == '[') { open = 2; i++; }
            while (i < text.Length && !IsNewline(text[i]))
            {
                if (text[i] == '"' || text[i] == '\'') { i = ScanString(text, i, false); continue; }
                if (text[i] == ']')
                {
                    i++;
                    if (open == 2 && (i >= text.Length || text[i++] != ']'))
                        throw new FormatException("配置表头括号不匹配。");
                    while (i < text.Length && IsSpace(text[i])) i++;
                    if (i < text.Length && text[i] != '#' && !IsNewline(text[i]))
                        throw new FormatException("配置表头后存在无法识别的内容。");
                    return;
                }
                if (text[i] == '#') break;
                i++;
            }
            throw new FormatException("配置表头不完整。");
        }

        private static int ScanString(string text, int start, bool allowMultiline)
        {
            char quote = text[start];
            bool triple = start + 2 < text.Length && text[start + 1] == quote && text[start + 2] == quote;
            if (triple && !allowMultiline) throw new FormatException("配置键不支持多行字符串。");
            int i = start + (triple ? 3 : 1);
            while (i < text.Length)
            {
                if (text[i] == quote)
                {
                    if (!triple) return i + 1;
                    int n = 1;
                    while (i + n < text.Length && text[i + n] == quote) n++;
                    if (n >= 3)
                    {
                        if (n > 5) throw new FormatException("多行字符串末尾引号数量无效。");
                        return i + n;
                    }
                    i += n; continue;
                }
                if (quote == '"' && text[i] == '\\')
                {
                    i++;
                    if (i >= text.Length) break;
                    if (!triple && IsNewline(text[i])) throw new FormatException("单行字符串包含换行。");
                    i++; continue;
                }
                if (!triple && IsNewline(text[i])) throw new FormatException("单行字符串包含换行。");
                i++;
            }
            throw new FormatException("配置字符串未结束，未执行修改。");
        }

        private static string Unquote(string value)
        {
            char q = value[0];
            bool triple = value.Length >= 6 && value[1] == q && value[2] == q;
            int end = ScanString(value, 0, true);
            if (end != value.Length) throw new FormatException("字符串值后存在额外内容。");
            int padding = triple ? 3 : 1;
            string inner = value.Substring(padding, value.Length - padding * 2);
            if (triple)
            {
                if (inner.StartsWith("\r\n", StringComparison.Ordinal)) inner = inner.Substring(2);
                else if (inner.StartsWith("\n", StringComparison.Ordinal)) inner = inner.Substring(1);
            }
            if (q == '\'') return inner;
            StringBuilder result = new StringBuilder();
            for (int i = 0; i < inner.Length; i++)
            {
                if (inner[i] != '\\') { result.Append(inner[i]); continue; }
                i++;
                if (i >= inner.Length) throw new FormatException("字符串转义不完整。");
                char c = inner[i];
                if (triple && (IsNewline(c) || IsSpace(c)))
                {
                    int j = i;
                    while (j < inner.Length && IsSpace(inner[j])) j++;
                    if (j >= inner.Length || !IsNewline(inner[j])) throw new FormatException("多行字符串续行转义无效。");
                    while (j < inner.Length && Char.IsWhiteSpace(inner[j])) j++;
                    i = j - 1; continue;
                }
                switch (c)
                {
                    case 'b': result.Append('\b'); break;
                    case 't': result.Append('\t'); break;
                    case 'n': result.Append('\n'); break;
                    case 'f': result.Append('\f'); break;
                    case 'r': result.Append('\r'); break;
                    case '"': result.Append('"'); break;
                    case '\\': result.Append('\\'); break;
                    case 'u':
                    case 'U':
                        int digits = c == 'u' ? 4 : 8;
                        if (i + digits >= inner.Length) throw new FormatException("Unicode 转义不完整。");
                        uint code;
                        if (!UInt32.TryParse(inner.Substring(i + 1, digits), System.Globalization.NumberStyles.HexNumber,
                            System.Globalization.CultureInfo.InvariantCulture, out code)
                            || code > 0x10ffff || code >= 0xd800 && code <= 0xdfff)
                            throw new FormatException("Unicode 转义无效。");
                        result.Append(Char.ConvertFromUtf32((int)code));
                        i += digits; break;
                    default: throw new FormatException("无法识别的 TOML 转义。");
                }
            }
            return result.ToString();
        }

        public static SaveResult SaveBatch(IList<FileChange> changes, string backupRoot)
        {
            if (changes == null) throw new ArgumentNullException("changes");
            string root = SafePath(backupRoot);
            AssertSafePath(root, true);
            if (File.Exists(root)) throw new IOException("备份位置不是文件夹。");
            List<PendingFile> pending = new List<PendingFile>();
            HashSet<string> paths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            SaveResult result = new SaveResult();
            BackupManifest manifest = null;
            bool committed = false;
            try
            {
                // Allow atomic rename, but exclude writes to the inode being read.
                // A rename can replace that inode: path snapshots and displaced-file checks detect it.
                foreach (FileChange change in changes)
                {
                    if (change == null) throw new ArgumentException("修改清单包含空项。");
                    string path = SafePath(change.Path);
                    AssertSafePath(path, false);
                    if (!paths.Add(path)) throw new ArgumentException("修改清单包含重复路径：" + path);
                    if (IsWithin(path, root)) throw new IOException("配置目标不能位于备份目录内：" + path);
                    if (IsWithin(root, path)) throw new IOException("备份目录与配置文件路径冲突。");
                    if (Directory.Exists(path)) throw new IOException("配置目标是文件夹：" + path);
                    PendingFile item = new PendingFile { Path = path, Before = Copy(change.Before), After = Copy(change.After) };
                    pending.Add(item);
                    if (File.Exists(path))
                    {
                        if ((File.GetAttributes(path) & FileAttributes.ReadOnly) != 0)
                            throw new IOException("配置文件为只读：" + path);
                        item.Stream = OpenReadLock(path);
                        if (!Same(ReadStream(item.Stream), item.Before)) throw Conflict(path);
                    }
                    else if (item.Before != null) throw Conflict(path);
                }
                int count = 0;
                foreach (PendingFile item in pending) if (!Same(item.Before, item.After)) count++;
                result.ChangedFiles = count;
                if (count == 0) return result;
                EnsureDirectory(root);
                string directory = System.IO.Path.Combine(root,
                    DateTime.UtcNow.ToString("yyyyMMdd-HHmmss-fff", System.Globalization.CultureInfo.InvariantCulture)
                    + "-" + Guid.NewGuid().ToString("N").Substring(0, 12));
                if (Directory.Exists(directory) || File.Exists(directory)) throw new IOException("备份目录名称冲突。");
                Directory.CreateDirectory(directory);
                AssertSafePath(directory, true);
                result.BackupDirectory = directory;
                result.ManifestPath = System.IO.Path.Combine(directory, "manifest.json");
                manifest = new BackupManifest { CreatedUtc = DateTime.UtcNow.ToString("o"), Status = "prepared" };
                int index = 0;
                foreach (PendingFile item in pending)
                {
                    if (Same(item.Before, item.After)) continue;
                    BackupEntry entry = new BackupEntry { Path = item.Path, BeforeExists = item.Before != null,
                        AfterExists = item.After != null, Sha256 = Hash(item.Before), AfterSha256 = Hash(item.After) };
                    if (item.Before != null)
                    {
                        entry.BackupFile = "file-" + (++index).ToString("D4") + ".bin";
                        WriteNewVerified(System.IO.Path.Combine(directory, entry.BackupFile), item.Before);
                    }
                    manifest.Files.Add(entry);
                }
                WriteManifest(result.ManifestPath, manifest, true);
                foreach (PendingFile item in pending)
                {
                    if (Same(item.Before, item.After) || item.After == null) continue;
                    EnsureDirectory(System.IO.Path.GetDirectoryName(item.Path));
                    item.TempPath = OwnedTempPath(item.Path, "write");
                    WriteNewVerified(item.TempPath, item.After);
                }
                // Recheck the full set before any configuration write, including new-file expectations.
                foreach (PendingFile item in pending) VerifyExpected(item);
                foreach (PendingFile item in pending)
                {
                    if (Same(item.Before, item.After)) continue;
                    VerifyExpected(item);
                    if (item.After == null)
                    {
                        item.RollbackPath = OwnedTempPath(item.Path, "rollback");
                        File.Move(item.Path, item.RollbackPath);
                        item.Applied = true;
                        item.RollbackBytes = ReadCurrent(item.RollbackPath);
                        CloseLock(item);
                        if (!Same(item.RollbackBytes, item.Before)) throw Conflict(item.Path);
                        if (File.Exists(item.Path)) throw new IOException("未能删除配置文件：" + item.Path);
                    }
                    else
                    {
                        if (item.Before == null)
                        {
                            File.Move(item.TempPath, item.Path); // Create without overwriting a racing creator.
                            item.TempPath = null;
                            item.Applied = true;
                        }
                        else
                        {
                            item.RollbackPath = OwnedTempPath(item.Path, "rollback");
                            File.Replace(item.TempPath, item.Path, item.RollbackPath);
                            item.TempPath = null;
                            item.Applied = true;
                            item.RollbackBytes = ReadCurrent(item.RollbackPath);
                            CloseLock(item);
                            // This catches a replacement between the final snapshot and File.Replace.
                            // Rollback restores what was actually displaced, preserving that external change.
                            if (!Same(item.RollbackBytes, item.Before)) throw Conflict(item.Path);
                        }
                        item.Stream = OpenReadLock(item.Path);
                        if (!Same(ReadCurrent(item.Path), item.After)) throw new IOException("配置写入核对失败：" + item.Path);
                    }
                    item.Completed = true;
                }
                foreach (PendingFile item in pending)
                {
                    if (item.After == null)
                    {
                        if (File.Exists(item.Path)) throw Conflict(item.Path);
                    }
                    else if (!Same(ReadCurrent(item.Path), item.After)) throw Conflict(item.Path);
                }
                manifest.Status = "committed";
                WriteManifest(result.ManifestPath, manifest, false);
                committed = true;
                return result;
            }
            catch (Exception original)
            {
                List<string> errors = new List<string>();
                for (int i = pending.Count - 1; i >= 0; i--)
                {
                    PendingFile item = pending[i];
                    if (!item.Applied) continue;
                    try { RollBack(item); }
                    catch (Exception rollback) { errors.Add(item.Path + "：" + rollback.Message); }
                }
                if (manifest != null && result.ManifestPath != null && File.Exists(result.ManifestPath))
                {
                    manifest.Status = errors.Count == 0 ? "rolled_back" : "rollback_incomplete";
                    try { WriteManifest(result.ManifestPath, manifest, false); }
                    catch (Exception update) { errors.Add("备份清单状态：" + update.Message); }
                }
                if (errors.Count > 0)
                    throw new IOException("保存失败：" + original.Message + "；部分回滚失败："
                        + String.Join("；", errors.ToArray()) + "。请保留备份：" + result.BackupDirectory, original);
                throw new IOException("保存失败，已写入的配置已回滚：" + original.Message, original);
            }
            finally
            {
                foreach (PendingFile item in pending)
                {
                    CloseLock(item);
                    CleanOwnedTemp(item.TempPath);
                    // A failed rollback retains its displaced file for manual recovery.
                    if (committed || !item.Applied) CleanOwnedTemp(item.RollbackPath);
                }
            }
        }

        public static SaveResult Restore(string manifestPath, string backupRoot)
        {
            string path = SafePath(manifestPath);
            AssertSafePath(path, false);
            JavaScriptSerializer serializer = new JavaScriptSerializer();
            serializer.MaxJsonLength = Int32.MaxValue;
            BackupManifest manifest = serializer.Deserialize<BackupManifest>(Decode(File.ReadAllBytes(path)));
            if (manifest == null || manifest.Version != 1 || manifest.Files == null || manifest.Files.Count == 0)
                throw new FormatException("备份清单无效或不受支持。");
            string directory = System.IO.Path.GetDirectoryName(path);
            HashSet<string> targets = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            List<FileChange> changes = new List<FileChange>();
            foreach (BackupEntry entry in manifest.Files)
            {
                if (entry == null) throw new FormatException("备份清单包含空项。");
                string target = SafePath(entry.Path);
                if (!String.Equals(target, entry.Path, StringComparison.OrdinalIgnoreCase) || !targets.Add(target))
                    throw new FormatException("备份目标路径非规范路径或重复。");
                AssertSafePath(target, false);
                if (Directory.Exists(target)) throw new IOException("备份目标是文件夹。");
                if (IsWithin(target, directory)) throw new FormatException("备份清单不能指向其自身目录。");
                byte[] after = null;
                if (entry.BeforeExists)
                {
                    if (String.IsNullOrEmpty(entry.BackupFile)
                        || entry.BackupFile != System.IO.Path.GetFileName(entry.BackupFile)
                        || !entry.BackupFile.StartsWith("file-", StringComparison.Ordinal)
                        || !entry.BackupFile.EndsWith(".bin", StringComparison.Ordinal))
                        throw new FormatException("备份文件名称无效。");
                    string stored = SafePath(System.IO.Path.Combine(directory, entry.BackupFile));
                    AssertSafePath(stored, false);
                    after = File.ReadAllBytes(stored);
                    if (!String.Equals(Hash(after), entry.Sha256, StringComparison.OrdinalIgnoreCase))
                        throw new IOException("备份文件哈希不匹配，拒绝恢复：" + entry.BackupFile);
                }
                else if (entry.BackupFile != null || entry.Sha256 != null)
                    throw new FormatException("首次创建文件的备份状态不一致。");
                changes.Add(new FileChange { Path = target,
                    Before = File.Exists(target) ? File.ReadAllBytes(target) : null, After = after });
            }
            return SaveBatch(changes, backupRoot);
        }

        private static byte[] Copy(byte[] bytes)
        {
            return bytes == null ? null : (byte[])bytes.Clone();
        }

        private static string Hash(byte[] bytes)
        {
            if (bytes == null) return null;
            using (SHA256 hash = SHA256.Create())
                return BitConverter.ToString(hash.ComputeHash(bytes)).Replace("-", "").ToLowerInvariant();
        }

        private static IOException Conflict(string path)
        {
            return new IOException("文件已被其他程序更改或存在状态改变，请重新读取后再保存：" + path);
        }

        private static string SafePath(string path)
        {
            if (String.IsNullOrWhiteSpace(path) || !System.IO.Path.IsPathRooted(path))
                throw new ArgumentException("必须使用明确的绝对文件路径。");
            string result = System.IO.Path.GetFullPath(path);
            // Alternate data streams are not configuration files.
            if (result.IndexOf(':', 2) >= 0) throw new ArgumentException("不支持文件备用数据流路径。");
            string volumeRoot = System.IO.Path.GetPathRoot(result);
            return String.Equals(result, volumeRoot, StringComparison.OrdinalIgnoreCase) ? result
                : result.TrimEnd(System.IO.Path.DirectorySeparatorChar, System.IO.Path.AltDirectorySeparatorChar);
        }

        private static bool IsWithin(string path, string directory)
        {
            return String.Equals(path, directory, StringComparison.OrdinalIgnoreCase)
                || path.StartsWith(directory.TrimEnd('\\', '/') + System.IO.Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase);
        }

        private static void AssertSafePath(string path, bool directory)
        {
            string current = path;
            while (!String.IsNullOrEmpty(current))
            {
                try
                {
                    FileAttributes attrs = File.GetAttributes(current);
                    if ((attrs & FileAttributes.ReparsePoint) != 0)
                        throw new IOException("不支持 Junction、符号链接或其他 reparse 路径：" + current);
                    if (String.Equals(current, path, StringComparison.OrdinalIgnoreCase)
                        && directory && (attrs & FileAttributes.Directory) == 0)
                        throw new IOException("备份位置不是文件夹：" + current);
                    if (!String.Equals(current, path, StringComparison.OrdinalIgnoreCase)
                        && (attrs & FileAttributes.Directory) == 0)
                        throw new IOException("文件父路径不是文件夹：" + current);
                }
                catch (FileNotFoundException) { }
                catch (DirectoryNotFoundException) { }
                string parent = System.IO.Path.GetDirectoryName(current);
                if (String.Equals(parent, current, StringComparison.OrdinalIgnoreCase)) break;
                current = parent;
            }
        }

        private static void EnsureDirectory(string directory)
        {
            AssertSafePath(directory, true);
            Directory.CreateDirectory(directory);
            AssertSafePath(directory, true);
        }

        private static byte[] ReadStream(FileStream stream)
        {
            if (stream.Length > Int32.MaxValue) throw new IOException("配置文件过大。");
            stream.Position = 0;
            byte[] data = new byte[(int)stream.Length];
            int offset = 0;
            while (offset < data.Length)
            {
                int read = stream.Read(data, offset, data.Length - offset);
                if (read == 0) throw new EndOfStreamException("配置文件读取不完整。");
                offset += read;
            }
            return data;
        }

        private static FileStream OpenReadLock(string path)
        {
            AssertSafePath(path, false);
            return new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
        }

        private static byte[] ReadCurrent(string path)
        {
            using (FileStream stream = OpenReadLock(path)) return ReadStream(stream);
        }

        private static void CloseLock(PendingFile item)
        {
            if (item.Stream != null) { item.Stream.Dispose(); item.Stream = null; }
        }

        private static string OwnedTempPath(string path, string purpose)
        {
            string temp = System.IO.Path.Combine(System.IO.Path.GetDirectoryName(path),
                "." + System.IO.Path.GetFileName(path) + ".context-helper-" + purpose + "-" + Guid.NewGuid().ToString("N") + ".tmp");
            AssertSafePath(temp, false);
            if (File.Exists(temp) || Directory.Exists(temp)) throw new IOException("临时文件名称冲突。");
            return temp;
        }

        private static void CleanOwnedTemp(string path)
        {
            if (path == null) return;
            try { AssertSafePath(path, false); if (File.Exists(path)) File.Delete(path); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }

        private static void WriteStream(FileStream stream, byte[] bytes)
        {
            stream.Position = 0;
            stream.Write(bytes, 0, bytes.Length);
            stream.SetLength(bytes.Length);
            stream.Flush(true);
        }

        private static void WriteNewVerified(string path, byte[] bytes)
        {
            AssertSafePath(path, false);
            using (FileStream stream = new FileStream(path, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.Read))
            {
                WriteStream(stream, bytes);
                if (!Same(ReadStream(stream), bytes)) throw new IOException("备份写入核对失败：" + path);
            }
        }

        private static void WriteManifest(string path, BackupManifest manifest, bool create)
        {
            JavaScriptSerializer serializer = new JavaScriptSerializer();
            serializer.MaxJsonLength = Int32.MaxValue;
            byte[] bytes = Encode(serializer.Serialize(manifest));
            AssertSafePath(path, false);
            using (FileStream stream = new FileStream(path, create ? FileMode.CreateNew : FileMode.Open,
                FileAccess.ReadWrite, FileShare.Read))
            {
                WriteStream(stream, bytes);
                if (!Same(ReadStream(stream), bytes)) throw new IOException("备份清单写入核对失败。");
            }
        }

        private static void VerifyExpected(PendingFile item)
        {
            AssertSafePath(item.Path, false);
            if (item.Before == null)
            {
                if (File.Exists(item.Path) || Directory.Exists(item.Path)) throw Conflict(item.Path);
            }
            else if (!File.Exists(item.Path) || !Same(ReadCurrent(item.Path), item.Before)) throw Conflict(item.Path);
        }

        private static void RollBack(PendingFile item)
        {
            CloseLock(item);
            AssertSafePath(item.Path, false);
            if (item.Before == null)
            {
                if (!File.Exists(item.Path)) { item.Applied = false; return; }
                if (!Same(ReadCurrent(item.Path), item.After)) throw Conflict(item.Path);
                string captured = OwnedTempPath(item.Path, "undo-create");
                File.Move(item.Path, captured);
                byte[] displaced = ReadCurrent(captured);
                if (!Same(displaced, item.After))
                {
                    // The racing replacement remains recoverable even if a new target appeared.
                    if (!File.Exists(item.Path)) File.Move(captured, item.Path);
                    throw new IOException("撤销首次创建时发现并发替换，保留外部版本：" + captured);
                }
                CleanOwnedTemp(captured);
                if (File.Exists(item.Path)) throw Conflict(item.Path);
            }
            else
            {
                if (item.RollbackPath == null || !File.Exists(item.RollbackPath))
                    throw new IOException("缺少事务回滚源，请使用备份恢复。");
                byte[] expectedRestore = item.RollbackBytes ?? ReadCurrent(item.RollbackPath);
                if (File.Exists(item.Path))
                {
                    if (item.After == null || !Same(ReadCurrent(item.Path), item.After))
                        throw new IOException("目标再次变化，未覆盖该版本；回滚源保存在：" + item.RollbackPath);
                    string captured = OwnedTempPath(item.Path, "undo-check");
                    File.Replace(item.RollbackPath, item.Path, captured);
                    item.RollbackPath = null;
                    byte[] displaced = ReadCurrent(captured);
                    if (!Same(displaced, item.After))
                    {
                        // A rename won the rollback window: preserve its version instead of claiming rollback.
                        File.Replace(captured, item.Path, null);
                        throw new IOException("回滚期间发现并发替换，已保留外部版本：" + item.Path);
                    }
                    CleanOwnedTemp(captured);
                }
                else
                {
                    File.Move(item.RollbackPath, item.Path);
                    item.RollbackPath = null;
                }
                if (!Same(ReadCurrent(item.Path), expectedRestore)) throw new IOException("回滚字节核对失败。");
            }
            item.Applied = false;
        }
    }
}
