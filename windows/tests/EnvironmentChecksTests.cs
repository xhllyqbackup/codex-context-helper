using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using CodexContextV2;

class EnvironmentChecksTests
{
    static int passed;
    static string root, config, backup, cache;
    static void Check(bool okay, string name)
    {
        if (!okay) throw new Exception("FAIL " + name);
        passed++; Console.WriteLine("PASS " + name);
    }
    static EnvironmentCheck Item(List<EnvironmentCheck> items, string name)
    {
        return items.Single(x => x.Name == name);
    }
    static List<EnvironmentCheck> Scan(string cfg, string bak, string catalog)
    {
        var items = EnvironmentChecks.Scan(cfg, bak, catalog);
        Check(items.Count == 8, "every scan returns all eight independent checks");
        Check(items.All(x => !String.IsNullOrEmpty(x.Name) && !String.IsNullOrEmpty(x.Detail) && !String.IsNullOrEmpty(x.Action)), "every check has a name detail and action");
        Check(items.All(x => x.Status == "正常" || x.Status == "需处理" || x.Status == "未验证"), "only documented diagnostic statuses are returned");
        return items;
    }
    static void Write(string path, string text) { File.WriteAllBytes(path, ConfigEngine.Encode(text)); }
    static string Hash(byte[] bytes) { using (var sha = SHA256.Create()) return BitConverter.ToString(sha.ComputeHash(bytes)); }
    static string Fingerprint()
    {
        return String.Join("\n", Directory.GetFiles(root, "*", SearchOption.AllDirectories).OrderBy(x => x).Select(x => x + " " + Hash(File.ReadAllBytes(x))).ToArray())
            + "\nDIRS\n" + String.Join("\n", Directory.GetDirectories(root, "*", SearchOption.AllDirectories).OrderBy(x => x).ToArray());
    }
    static int Main(string[] args)
    {
        string originalHome = Environment.GetEnvironmentVariable("CODEX_HOME");
        string originalProgram = Environment.GetEnvironmentVariable("CODEX_CONTEXT_HELPER_DIR");
        try {
            if (args.Length == 0) throw new ArgumentException("Pass an isolated test fixture directory.");
            root = Path.GetFullPath(args[0]);
            if (Directory.Exists(root) || File.Exists(root)) throw new IOException("Use a fresh nonexistent fixture directory.");
            Directory.CreateDirectory(root);
            Environment.SetEnvironmentVariable("CODEX_HOME", Path.Combine(root, "absent-codex-home"));
            Environment.SetEnvironmentVariable("CODEX_CONTEXT_HELPER_DIR", Path.Combine(root, "helper"));
            Directory.CreateDirectory(Path.Combine(root, "helper"));
            config = Path.Combine(root, "config.toml"); cache = Path.Combine(root, "models_cache.json"); backup = Path.Combine(root, "absent-backups");
            Write(config, "model = \"test-model\"\n[features]\nexample = true\n");
            Write(cache, "{\"models\":[{\"slug\":\"test-model\",\"context_window\":272000}]}\n");
            string before = Fingerprint();
            var items = Scan(config, backup, null);
            Check(Item(items, "Windows 系统").Status == "正常", "running Windows is detected");
            Check(Item(items, ".NET 运行环境").Status == "正常", "already-running CLR is detected without an installer");
            Check(Item(items, "Codex 本地资料").Status == "未验证", "missing default Codex home does not throw");
            Check(Item(items, "配置文件读取").Status == "正常", "readable config root is identified");
            Check(Item(items, "模型资料读取").Status == "正常", "nonempty model cache is readable");
            Check(Item(items, "配置保存条件").Status == "未验证", "attributes never falsely confirm write permission");
            Check(Item(items, "备份位置").Status == "未验证" && Item(items, "备份位置").Detail.Contains("保存时将尝试创建"), "missing backups are informational until save");
            Check(Item(items, "程序偏好保存位置").Detail.Contains(Path.Combine(root, "helper", "save")), "native-launcher helper location is respected");
            Check(before == Fingerprint(), "successful scan does not create or modify any fixture files or directories");

            items = Scan(Path.Combine(root, "missing-config.toml"), backup, null);
            Check(Item(items, "配置文件读取").Status == "需处理", "missing selected config produces a useful item");
            Check(Item(items, "模型资料读取").Status == "正常", "model scan continues independently after missing config");
            items = Scan(Path.Combine(root, "no-dependencies", "config.toml"), backup, null);
            Check(Item(items, "配置文件读取").Status == "需处理" && Item(items, "模型资料读取").Status == "需处理", "missing config and model dependencies still return the full report");

            Write(cache, "{\"models\":[]}");
            items = Scan(config, backup, null);
            Check(Item(items, "模型资料读取").Status == "需处理" && Item(items, "模型资料读取").Detail.Contains("为空"), "empty models is explained");
            Write(cache, "{broken JSON");
            items = Scan(config, backup, null);
            Check(Item(items, "模型资料读取").Status == "需处理", "bad JSON does not abort other checks");
            Write(cache, "{\"models\":{\"slug\":\"not-array\"}}");
            items = Scan(config, backup, null);
            Check(Item(items, "模型资料读取").Status == "需处理", "models object is not accepted as an array");
            Write(cache, "{\"models\":[{}]}");
            items = Scan(config, backup, null);
            Check(Item(items, "模型资料读取").Status == "需处理", "missing model identifiers are explained");
            Write(cache, "{\"models\":[{\"slug\":\"test-model\"}]}");

            File.SetAttributes(config, FileAttributes.ReadOnly);
            items = Scan(config, backup, null);
            Check(Item(items, "配置文件读取").Status == "正常", "read-only config is still readable");
            Check(Item(items, "配置保存条件").Status == "需处理" && Item(items, "配置保存条件").Detail.Contains("只读"), "read-only config warns before save");
            Check((File.GetAttributes(config) & FileAttributes.ReadOnly) != 0, "scan preserves read-only attributes");
            File.SetAttributes(config, FileAttributes.Normal);

            Write(config, "model = \"unterminated\n");
            items = Scan(config, backup, cache);
            Check(Item(items, "配置文件读取").Status == "需处理", "unsafe TOML root produces an item");
            Check(Item(items, "模型资料读取").Status == "正常", "explicit model catalog is checked despite unsafe config");
            Write(config, "model = \"test-model\"\nmodel_catalog_json = \"missing-models.json\"\n");
            items = Scan(config, backup, cache);
            Check(Item(items, "模型资料读取").Status == "需处理" && Item(items, "模型资料读取").Detail.Contains("missing-models.json"), "configured catalog follows official precedence over override");
            Write(config, "model = \"test-model\"\nmodel_catalog_json = \"models_cache.json\"\n");
            items = Scan(config, backup, null);
            Check(Item(items, "模型资料读取").Status == "正常", "relative official catalog path is resolved beside config");
            Write(config, "model = \"test-model\"\n");

            string auth = Path.Combine(root, "auth.json"); Write(auth, "This fixture is deliberately not JSON; contents must not be parsed.");
            using (var locked = new FileStream(auth, FileMode.Open, FileAccess.Read, FileShare.None)) {
                items = Scan(config, backup, auth);
                Check(Item(items, "模型资料读取").Detail.Contains("不会读取"), "authentication path is rejected before any file read");
                items = Scan(auth, backup, cache);
                Check(Item(items, "配置文件读取").Detail.Contains("不会读取"), "authentication files are not read through the config argument either");
            }
            using (var locked = new FileStream(config, FileMode.Open, FileAccess.Read, FileShare.None)) {
                items = Scan(config, backup, cache);
                Check(Item(items, "配置文件读取").Status == "需处理", "unreadable locked config is caught per item");
                Check(Item(items, "模型资料读取").Status == "正常", "file-lock failure does not stop model checks");
            }
            items = Scan("bad\0config", "bad\0backup", "bad\0catalog");
            Check(Item(items, "配置文件读取").Status == "需处理" && Item(items, "备份位置").Status == "需处理", "invalid paths are caught independently");
            items = Scan(config, cache, null);
            Check(Item(items, "备份位置").Status == "需处理", "a file cannot be used as a backup folder");
            items = Scan(config, Path.Combine(cache, "backups"), null);
            Check(Item(items, "备份位置").Status == "需处理", "a file cannot be an ancestor of a backup folder");
            File.SetAttributes(Path.Combine(root, "helper"), FileAttributes.ReadOnly);
            items = Scan(config, backup, null);
            Check(Item(items, "程序偏好保存位置").Status == "未验证" && Item(items, "程序偏好保存位置").Detail.Contains("只读属性"), "directory read-only flag does not pretend to establish ACL permissions");
            File.SetAttributes(Path.Combine(root, "helper"), FileAttributes.Directory);

            if (args.Length > 1) {
                string junction = Path.GetFullPath(args[1]);
                Check((File.GetAttributes(junction) & FileAttributes.ReparsePoint) != 0, "external fixture is a Junction or reparse point");
                items = Scan(Path.Combine(junction, "config.toml"), Path.Combine(junction, "backups"), cache);
                Check(Item(items, "配置保存条件").Status == "需处理", "config ancestor Junction is detected without a write probe");
                Check(Item(items, "备份位置").Status == "需处理", "backup ancestor Junction is detected without creating directories");
            }

            before = Fingerprint();
            Scan(config, backup, null);
            Check(before == Fingerprint(), "final scan leaves fixture byte hashes and directory inventory unchanged");
            Console.WriteLine("ALL PASS " + passed);
            return 0;
        }
        catch (Exception ex) { Console.WriteLine(ex); return 1; }
        finally {
            Environment.SetEnvironmentVariable("CODEX_HOME", originalHome);
            Environment.SetEnvironmentVariable("CODEX_CONTEXT_HELPER_DIR", originalProgram);
        }
    }
}
