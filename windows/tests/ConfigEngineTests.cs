using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using CodexContextV2;

class EngineTests
{
    static int passed;
    static string root;
    static void Check(bool okay, string name)
    {
        if (!okay) throw new Exception("FAIL: " + name);
        passed++; Console.WriteLine("PASS " + name);
    }
    static void Throws(Action action, string name)
    {
        bool raised = false;
        try { action(); } catch (Exception) { raised = true; }
        Check(raised, name);
    }
    static Dictionary<string, string> Values(string key, string value)
    {
        return new Dictionary<string, string> { { key, value } };
    }
    static byte[] B(string value) { return ConfigEngine.Encode(value); }
    static void Write(string path, string value) { File.WriteAllBytes(path, B(value)); }
    static FileChange Change(string path, string old, string value)
    {
        return new FileChange { Path = path, Before = old == null ? null : B(old), After = value == null ? null : B(value) };
    }
    static void Main(string[] args)
    {
        try { Run(args); }
        catch (Exception ex)
        {
            Console.WriteLine("ERROR TYPE " + ex.GetType().FullName);
            try { Console.WriteLine("ERROR MESSAGE " + ex.Message); } catch { Console.WriteLine("ERROR MESSAGE unavailable"); }
            try { Console.WriteLine("ERROR STACK " + ex.StackTrace); } catch { Console.WriteLine("ERROR STACK unavailable"); }
            Environment.ExitCode = 1;
        }
    }
    static void Run(string[] args)
    {
        root = Path.Combine(Path.GetDirectoryName(typeof(EngineTests).Assembly.Location), "run-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        Console.WriteLine("FIXTURE " + root);
        string text = "\ufeff# ''' comment is not a string\r\n\"model\"  = 'old' # keep\r\nmodel_context_window = 123\r\n[profiles.test]\r\nmodel = \"nested\"\r\n";
        string patch = ConfigEngine.PatchRoot(text, Values("model", "\"new\""));
        Check(patch == text.Replace("'old'", "\"new\""), "quoted root replace preserves BOM/comments/nested table");
        Check(ConfigEngine.ReadRoot(patch, "model") == "new", "root read dequotes basic string");
        string remove = ConfigEngine.PatchRoot(text, Values("model", null));
        Check(remove.Contains("# keep\r\n") && !remove.Contains("'old'") && remove.Contains("model = \"nested\""), "delete root preserves comment and nested value");
        Check(ConfigEngine.ReadRoot(text, "model_auto_compact_token_limit") == null, "missing root returns null");
        Check(ConfigEngine.Same(ConfigEngine.Encode(ConfigEngine.Decode(B(text))), B(text)), "UTF8 BOM byte roundtrip");
        Check(ConfigEngine.Same(ConfigEngine.Encode("\ufeffmodel=1", false), B("model=1")), "explicit no-BOM encoding removes BOM");
        Check(ConfigEngine.Same(ConfigEngine.Encode("\ufeffmodel=1", true), B("\ufeffmodel=1")), "explicit BOM encoding avoids duplicate BOM");
        Check(ConfigEngine.Same(null, null) && !ConfigEngine.Same(null, new byte[0]), "null versus empty byte-array semantics");
        string multi = "other = '''\n[fake]\nmodel = \"fake\"\n'''\nmodel = \"old\"\n[real]\nmodel = \"nested\"\n";
        Check(ConfigEngine.ReadRoot(multi, "model") == "old", "literal multiline does not create a table");
        string multiPatch = ConfigEngine.PatchRoot(multi, Values("model_context_window", "900000"));
        Check(multiPatch.Contains("model_context_window = 900000\n\n[real]") && multiPatch.Contains("[fake]\nmodel = \"fake\""), "root insertion follows multiline content");
        string basicMulti = "other = \"\"\"\n[fake]\nquoted = \\\"hi\\\"\n\"\"\"\nmodel = \"old\"\n";
        Check(ConfigEngine.ReadRoot(basicMulti, "model") == "old", "basic multiline with escapes");
        string array = "other = [\n '[fake]', # ''' comment\n { value = \"#string\" }\n]\nmodel = \"old\"\n";
        Check(ConfigEngine.ReadRoot(array, "model") == "old", "multiline array and inline table scanning");
        Check(ConfigEngine.ReadRoot("\"\\u006dodel\" = \"fixture-model-1\"\n", "model") == "fixture-model-1", "escaped quoted key canonicalization");
        Check(ConfigEngine.ReadRoot("model = \"a\\u0042\\U0001f600\"", "model") == "aB" + Char.ConvertFromUtf32(0x1f600), "TOML unicode value escapes");
        Check(ConfigEngine.ReadRoot("model = \"\"\"\nhello\\\n  world\"\"\"", "model") == "helloworld", "multiline whitespace continuation");
        Check(ConfigEngine.PatchRoot("\ufeff", Values("model", "\"new\"")).StartsWith("\ufeffmodel = "), "BOM-only file insertion");
        Throws(delegate { ConfigEngine.PatchRoot("model = \"a\"\n'model' = \"b\"", Values("model", "\"c\"")); }, "duplicate plain/quoted root refused");
        Throws(delegate { ConfigEngine.ReadRoot("model.x = 1\nmodel = \"b\"", "model"); }, "dotted/root collision refused");
        Throws(delegate { ConfigEngine.PatchRoot("model.x = 1", Values("model", "\"b\"")); }, "insertion cannot collide with existing dotted root");
        Throws(delegate { ConfigEngine.PatchRoot("other = '''unclosed", Values("model", "\"c\"")); }, "unclosed multiline refused");
        Throws(delegate { ConfigEngine.PatchRoot("", Values("model", "\"safe\"\n[evil]")); }, "literal table injection refused");
        Throws(delegate { ConfigEngine.PatchRoot("", Values("model", "\"safe\"\nother=1")); }, "literal root injection refused");
        string config = Path.Combine(root, "config.toml"), catalog = Path.Combine(root, "catalog.json");
        string backups = Path.Combine(root, "backups");
        Write(config, text);
        SaveResult save = ConfigEngine.SaveBatch(new List<FileChange> { Change(config, text, patch), Change(catalog, null, "{\"test\":1}") }, backups);
        Check(save.ChangedFiles == 2 && File.Exists(save.ManifestPath), "batch save existing and new file");
        Check(ConfigEngine.Same(File.ReadAllBytes(config), B(patch)) && File.ReadAllText(catalog) == "{\"test\":1}", "saved bytes read back");
        ConfigEngine.BackupManifest manifest = new JavaScriptSerializer().Deserialize<ConfigEngine.BackupManifest>(File.ReadAllText(save.ManifestPath));
        Check(manifest.Status == "committed" && manifest.Files.Count == 2 && manifest.Files[0].BeforeExists && !manifest.Files[1].BeforeExists, "manifest records original existence");
        Check(ConfigEngine.Same(File.ReadAllBytes(Path.Combine(save.BackupDirectory, manifest.Files[0].BackupFile)), B(text)), "backup preserves original exact bytes");
        SaveResult restored = ConfigEngine.Restore(save.ManifestPath, backups);
        Check(restored.ChangedFiles == 2 && ConfigEngine.Same(File.ReadAllBytes(config), B(text)) && !File.Exists(catalog), "restore old bytes and remove first-created file");
        Check(File.Exists(restored.ManifestPath), "restore backs up current values first");
        ConfigEngine.Restore(restored.ManifestPath, backups);
        Check(ConfigEngine.Same(File.ReadAllBytes(config), B(patch)) && File.Exists(catalog), "restore reversal restores created file");
        SaveResult noop = ConfigEngine.SaveBatch(new List<FileChange> { Change(config, patch, patch) }, backups);
        Check(noop.ChangedFiles == 0 && noop.ManifestPath == null, "no-op does not create backup");
        Write(config, "external");
        Throws(delegate { ConfigEngine.SaveBatch(new List<FileChange> { Change(config, patch, "next"), Change(catalog, "{\"test\":1}", "next") }, backups); }, "stale original precheck refused");
        Check(File.ReadAllText(config) == "external" && File.ReadAllText(catalog) == "{\"test\":1}", "failed precheck leaves full batch unchanged");
        Throws(delegate { ConfigEngine.SaveBatch(new List<FileChange> { Change(catalog, "{\"test\":1}", "next"), Change(catalog.ToUpperInvariant(), "{\"test\":1}", "next") }, backups); }, "duplicate case-insensitive path refused");
        Throws(delegate { ConfigEngine.SaveBatch(new List<FileChange> { Change(config, "external", "next") }, root); }, "target inside backup root refused");
        Throws(delegate { ConfigEngine.SaveBatch(new List<FileChange> { Change(Path.Combine(root, "ads.toml") + ":stream", null, "next") }, backups); }, "alternate data stream refused");
        string stored = Path.Combine(save.BackupDirectory, manifest.Files[0].BackupFile);
        Write(stored, "tampered");
        Throws(delegate { ConfigEngine.Restore(save.ManifestPath, backups); }, "tampered backup hash refused");
        Check(File.ReadAllText(config) == "external", "tampered restore changes no target");
        string locked = Path.Combine(root, "locked.toml"); Write(locked, "locked");
        using (FileStream lockStream = new FileStream(locked, FileMode.Open, FileAccess.Read, FileShare.Read))
            Throws(delegate { ConfigEngine.SaveBatch(new List<FileChange> { Change(config, "external", "next"), Change(locked, "locked", "next") }, backups); }, "external rename lock refuses atomic replacement");
        Check(File.ReadAllText(config) == "external", "rename-lock failure rolls back previous target");
        TestMidTransactionRollback(backups);
        TestTwoFileRollback(backups);
        Console.WriteLine("ALL PASS " + passed);
    }
    static void TestMidTransactionRollback(string backups)
    {
        string first = Path.Combine(root, "rollback-first.bin"), race = Path.Combine(root, "rollback-race.toml");
        Write(first, "original");
        byte[] large = new byte[16 * 1024 * 1024];
        for (int i = 0; i < large.Length; i++) large[i] = (byte)'X';
        bool injected = false, finished = false;
        Exception watcherError = null;
        Thread watcher = new Thread(delegate()
        {
            try
            {
                while (!Volatile.Read(ref finished))
                {
                    using (FileStream read = new FileStream(first, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                    {
                        if (read.ReadByte() == 'X')
                        {
                            Write(race, "external-created"); injected = true; break;
                        }
                    }
                    Thread.Sleep(1);
                }
            }
            catch (Exception ex) { watcherError = ex; }
        });
        watcher.Start();
        bool threw = false;
        try
        {
            ConfigEngine.SaveBatch(new List<FileChange> {
                new FileChange { Path = first, Before = B("original"), After = large },
                Change(race, null, "our-new") }, backups);
        }
        catch (IOException) { threw = true; }
        finally { Volatile.Write(ref finished, true); watcher.Join(); }
        Check(watcherError == null && injected && threw, "concurrent new-file creation caught during transaction");
        Check(File.ReadAllText(first) == "original" && File.ReadAllText(race) == "external-created", "partial write rolls back; external-created file preserved");
    }
    static void TestTwoFileRollback(string backups)
    {
        string first = Path.Combine(root, "two-first.toml"), second = Path.Combine(root, "two-second.bin");
        string third = Path.Combine(root, "two-third.toml");
        Write(first, "first-original"); Write(second, "second-original");
        byte[] large = new byte[16 * 1024 * 1024];
        for (int i = 0; i < large.Length; i++) large[i] = (byte)'X';
        bool injected = false, finished = false;
        Exception watcherError = null;
        Thread watcher = new Thread(delegate()
        {
            try
            {
                while (!Volatile.Read(ref finished))
                {
                    using (FileStream read = new FileStream(second, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                    {
                        if (read.ReadByte() == 'X') { Write(third, "external-created"); injected = true; break; }
                    }
                    Thread.Sleep(1);
                }
            }
            catch (Exception ex) { watcherError = ex; }
        });
        watcher.Start();
        bool threw = false;
        try
        {
            ConfigEngine.SaveBatch(new List<FileChange> {
                Change(first, "first-original", "first-new"),
                new FileChange { Path = second, Before = B("second-original"), After = large },
                Change(third, null, "third-new") }, backups);
        }
        catch (IOException) { threw = true; }
        finally { Volatile.Write(ref finished, true); watcher.Join(); }
        Check(watcherError == null && injected && threw, "failure after two atomic file replacements injected");
        Check(File.ReadAllText(first) == "first-original" && File.ReadAllText(second) == "second-original"
            && File.ReadAllText(third) == "external-created", "two replaced paths atomically restored; concurrent third preserved");
        Check(Directory.GetFiles(root, "*.context-helper-*.tmp").Length == 0, "successful rollback clears only owned temporary files");
    }
}
