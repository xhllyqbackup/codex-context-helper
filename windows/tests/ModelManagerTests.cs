using System;
using System.IO;
using System.Linq;
using System.Collections;
using System.Collections.Generic;
using System.Security.Cryptography;
using System.Web.Script.Serialization;
using CodexContextV2;

public static class ModelManagerTests
{
    static int passed, failed;
    static string runRoot, cachePath;
    static readonly List<object> results = new List<object>();
    static readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = 16000000, RecursionLimit = 100 };
    static readonly string rootText = "# isolated fixture\r\nmodel = \"fixture-model-1\"\r\nmodel_context_window = 900000 # preserve this comment\r\nmodel_auto_compact_token_limit = 720000\r\nmodel_reasoning_effort = \"medium\"\r\napproval_policy = \"never\"\r\nsandbox_mode = \"read-only\"\r\n\r\n[features]\r\nmulti_agent = true\r\n";

    static void Assert(bool ok, string message) { if (!ok) throw new Exception(message); }
    static void Equal(object actual, object expected, string message) { Assert(Object.Equals(actual, expected), message + "; actual=" + actual + "; expected=" + expected); }
    static void ExpectFailure(Action action, string message) { bool failedAsExpected = false; try { action(); } catch { failedAsExpected = true; } Assert(failedAsExpected, message); }
    static void Test(string name, Action action)
    {
        try { action(); passed++; results.Add(new { name = name, status = "passed" }); Console.WriteLine("PASS " + name); }
        catch (Exception e) { failed++; results.Add(new { name = name, status = "failed", error = e.Message }); Console.WriteLine("FAIL " + name + ": " + e.Message); }
    }
    static string Hash(string path) { using (SHA256 hash = SHA256.Create()) return BitConverter.ToString(hash.ComputeHash(File.ReadAllBytes(path))).Replace("-", "").ToLowerInvariant(); }
    static string Fixture(string name, string text)
    {
        string folder = Path.Combine(runRoot, name); Directory.CreateDirectory(folder);
        string cfg = Path.Combine(folder, "config.toml"); File.WriteAllBytes(cfg, ConfigEngine.Encode(text));
        File.Copy(cachePath, Path.Combine(folder, "models_cache.json")); return cfg;
    }
    static ModelManager Load(string path) { var manager = new ModelManager(); manager.Load(path, null); return manager; }
    static ModelChoice Model(ModelManager manager, string id) { return manager.Models.Single(x => x.Id == id); }
    static List<Dictionary<string, object>> Entries(string path)
    {
        var doc = ModelManager.Parse(File.ReadAllText(path)); var list = new List<Dictionary<string, object>>();
        foreach (object item in (IEnumerable)doc["models"]) list.Add((Dictionary<string, object>)item); return list;
    }
    static Dictionary<string, object> Entry(string path, string id) { return Entries(path).Single(x => Convert.ToString(x["slug"]) == id); }
    static void SetTwo(ModelManager manager)
    {
        var first = Model(manager, "fixture-model-1"); first.CustomWindow = 800000; first.CustomCompact = 640000;
        var second = Model(manager, "fixture-model-2"); second.CustomWindow = 400000; second.CustomCompact = 320000;
    }
    static void VerifyCatalogPreservation(string baselinePath, string managedPath)
    {
        var original = Entries(baselinePath); var changed = Entries(managedPath);
        Equal(changed.Count, original.Count, "catalog retains all visible and hidden models");
        foreach (var b in original)
        {
            string id = Convert.ToString(b["slug"]); var c = changed.Single(x => Convert.ToString(x["slug"]) == id);
            foreach (var pair in b)
            {
                if ((id == "fixture-model-1" || id == "fixture-model-2") && (pair.Key == "context_window" || pair.Key == "auto_compact_token_limit")) continue;
                Assert(c.ContainsKey(pair.Key), "missing official field " + id + "/" + pair.Key);
                Equal(json.Serialize(c[pair.Key]), json.Serialize(pair.Value), "official field preserved " + id + "/" + pair.Key);
            }
            foreach (var key in c.Keys) Assert(b.ContainsKey(key) || key == "auto_compact_token_limit", "unexpected model field " + key);
        }
        var managed = ModelManager.Parse(File.ReadAllText(managedPath));
        Assert(managed.Count == 1 && managed.ContainsKey("models"), "catalog contains only official models root, no cache identity or helper state");
    }

    public static int Main(string[] args)
    {
        if (args.Length != 2) { Console.Error.WriteLine("usage: ModelManagerTests.exe <test output directory> <read-only models_cache.json>"); return 2; }
        runRoot = Path.Combine(Path.GetFullPath(args[0]), "run-" + DateTime.UtcNow.ToString("yyyyMMdd-HHmmss-fff") + "-" + Guid.NewGuid().ToString("N").Substring(0, 8));
        Directory.CreateDirectory(runRoot); cachePath = Path.Combine(runRoot, "original-models-cache.json");
        string sourceHash = Hash(args[1]); File.Copy(args[1], cachePath);
        string cfg = Fixture("main", rootText); ModelManager manager = null; SaveResult saved = null;
        string backupRoot = Path.Combine(runRoot, "backups");

        Test("cache copied without modifying source", delegate { Equal(Hash(cachePath), sourceHash, "copy hash"); Equal(Hash(args[1]), sourceHash, "source hash unchanged"); });
        Test("load model metadata and explicit root values", delegate
        {
            manager = Load(cfg); Assert(manager.Models.Count >= 7, "model list loaded");
            var active = Model(manager, "fixture-model-1"); Equal(active.DefaultWindow, (long?)272000, "default window"); Equal(active.DefaultCompact, (long?)244800, "90 percent default threshold");
            Equal(active.MaxWindow, (long?)872000, "official max"); Equal(active.EffectivePercent, 95, "usable percent"); Equal(active.CustomWindow, (long?)900000, "root override retained visibly");
        });
        Test("900K blocked by official model maximum before save", delegate
        {
            ExpectFailure(delegate { manager.Plan(false, null); }, "excess capacity must be rejected");
            Equal(File.ReadAllText(cfg), rootText, "root untouched on validation failure"); Assert(!File.Exists(manager.ManagedPath), "catalog not created on validation failure");
        });
        Test("80 percent and manual thresholds remain within runtime bounds", delegate
        {
            SetTwo(manager); Equal(Model(manager, "fixture-model-1").Compact, (long?)640000, "first threshold");
            Equal(Model(manager, "fixture-model-2").Compact, (long?)320000, "second threshold");
            var second = Model(manager, "fixture-model-2"); second.CustomCompact = 360001;
            ExpectFailure(delegate { manager.Validate(second); }, "runtime 90 percent upper limit checked"); second.CustomCompact = 320000;
        });
        Test("save two per-model values with complete official metadata", delegate
        {
            saved = manager.Save(backupRoot, false, null); Equal(saved.ChangedFiles, 4, "catalog baseline helper-state root saved");
            string text = File.ReadAllText(cfg); Assert(ConfigEngine.ReadRoot(text, "model_context_window") == null, "global window removed"); Assert(ConfigEngine.ReadRoot(text, "model_auto_compact_token_limit") == null, "global threshold removed");
            Equal(ConfigEngine.ReadRoot(text, "model_catalog_json"), manager.ManagedPath, "official catalog path");
            Equal(ConfigEngine.ReadRoot(text, "model_reasoning_effort"), "medium", "unrelated root preserved"); Assert(text.Contains("# preserve this comment"), "root comment preserved"); Assert(text.EndsWith("[features]\r\nmulti_agent = true\r\n"), "table bytes preserved");
            VerifyCatalogPreservation(cachePath, manager.ManagedPath);
            Equal(Convert.ToInt64(Entry(manager.ManagedPath, "fixture-model-1")["context_window"]), 800000L, "first window in official directory");
            Equal(Convert.ToInt64(Entry(manager.ManagedPath, "fixture-model-2")["auto_compact_token_limit"]), 320000L, "second threshold in official directory");
        });
        Test("reload retains independent per-model overrides", delegate
        {
            manager = Load(cfg); Assert(manager.Managed, "managed directory detected");
            Equal(Model(manager, "fixture-model-1").CustomWindow, (long?)800000, "first reload window"); Equal(Model(manager, "fixture-model-1").CustomCompact, (long?)640000, "first reload compact");
            Equal(Model(manager, "fixture-model-2").CustomWindow, (long?)400000, "second reload window"); Equal(Model(manager, "fixture-model-2").CustomCompact, (long?)320000, "second reload compact");
            Equal(Model(manager, "fixture-model-3").CustomWindow, null, "third model untouched"); Assert(!manager.Models.Any(x => x.Dirty), "reload clean");
        });
        Test("all restore-default removes catalog override and preserves other settings", delegate
        {
            foreach (var m in manager.Models) { m.CustomWindow = null; m.CustomCompact = null; }
            manager.Save(backupRoot, false, null); string text = File.ReadAllText(cfg);
            Assert(ConfigEngine.ReadRoot(text, "model_catalog_json") == null, "managed catalog selector removed"); Assert(ConfigEngine.ReadRoot(text, "model_context_window") == null, "global window absent"); Assert(ConfigEngine.ReadRoot(text, "model_auto_compact_token_limit") == null, "global threshold absent");
            Equal(ConfigEngine.ReadRoot(text, "model"), "fixture-model-1", "selected default unchanged"); Equal(ConfigEngine.ReadRoot(text, "model_reasoning_effort"), "medium", "other root preserved");
            manager = Load(cfg); Assert(!manager.Managed && !manager.Models.Any(x => x.Modified), "defaults reloaded");
        });
        Test("restore transaction backup returns original bytes and removes newly created files", delegate
        {
            ConfigEngine.Restore(saved.ManifestPath, backupRoot);
            Equal(File.ReadAllText(cfg), rootText, "original root exact bytes restored");
            Assert(!File.Exists(manager.ManagedPath) && !File.Exists(manager.BasePath) && !File.Exists(manager.StatePath), "initially absent generated files restored to absent");
        });
        Test("concurrent root edit aborts before new catalog writes", delegate
        {
            string concurrentCfg = Fixture("concurrent-root", rootText); var concurrent = Load(concurrentCfg); SetTwo(concurrent);
            string otherText = rootText + "# edited by another process\r\n"; File.WriteAllBytes(concurrentCfg, ConfigEngine.Encode(otherText));
            ExpectFailure(delegate { concurrent.Save(backupRoot, false, null); }, "concurrent edit must abort");
            Equal(File.ReadAllText(concurrentCfg), otherText, "concurrent edit preserved"); Assert(!File.Exists(concurrent.ManagedPath), "no partial new catalog write");
        });
        Test("concurrent existing catalog edit aborts and preserves root", delegate
        {
            string concurrentCfg = Fixture("concurrent-catalog", rootText); var concurrent = Load(concurrentCfg); SetTwo(concurrent); concurrent.Save(backupRoot, false, null); concurrent = Load(concurrentCfg);
            byte[] beforeRoot = File.ReadAllBytes(concurrentCfg); Model(concurrent, "fixture-model-2").CustomWindow = 500000;
            string altered = File.ReadAllText(concurrent.ManagedPath) + " "; File.WriteAllText(concurrent.ManagedPath, altered);
            ExpectFailure(delegate { concurrent.Save(backupRoot, false, null); }, "concurrent catalog must abort");
            Assert(ConfigEngine.Same(beforeRoot, File.ReadAllBytes(concurrentCfg)), "root preserved"); Equal(File.ReadAllText(concurrent.ManagedPath), altered, "concurrent catalog preserved");
        });
        Test("K conversion round-trips integer tokens", delegate
        {
            Equal(ModelManager.ParseTokens("258.4", true), 258400L, "fractional K conversion"); Equal(ModelManager.ParseTokens("900,000", false), 900000L, "comma token input");
            Equal(ModelManager.Input(258400, true), "258.4", "K display input"); ExpectFailure(delegate { ModelManager.ParseTokens("0.0001", true); }, "fractional token rejected");
        });
        Test("explicit official threshold below 90 percent is retained as effective default", delegate
        {
            string explicitCfg = Fixture("explicit-metadata", rootText.Replace("model_context_window = 900000 # preserve this comment\r\n", "").Replace("model_auto_compact_token_limit = 720000\r\n", ""));
            string path = Path.Combine(Path.GetDirectoryName(explicitCfg), "models_cache.json"); var doc = ModelManager.Parse(File.ReadAllText(path));
            foreach (object item in (IEnumerable)doc["models"]) { var entry = (Dictionary<string, object>)item; if (Convert.ToString(entry["slug"]) == "fixture-model-1") entry["auto_compact_token_limit"] = 200000; }
            File.WriteAllText(path, json.Serialize(doc)); var explicitManager = Load(explicitCfg); var m = Model(explicitManager, "fixture-model-1");
            Equal(m.DefaultCompact, (long?)200000, "metadata default threshold"); Equal(m.Compact, (long?)200000, "effective default threshold");
            m.CustomWindow = 400000; Equal(m.Compact, (long?)200000, "explicit baseline limit stays active when changing capacity alone");
        });
        Test("refresh model metadata updates current and newly discovered usable percentages", delegate
        {
            string refreshCfg = Fixture("refresh-metadata", rootText.Replace("model_context_window = 900000 # preserve this comment\r\n", "").Replace("model_auto_compact_token_limit = 720000\r\n", ""));
            string source = Path.Combine(Path.GetDirectoryName(refreshCfg), "models_cache.json");
            var all = Entries(source); var initial = all.Where(x => Convert.ToString(x["slug"]) != "fixture-model-4").ToList();
            File.WriteAllText(source, json.Serialize(new Dictionary<string, object> { { "models", initial } }));
            var refresh = Load(refreshCfg); SetTwo(refresh); refresh.Save(backupRoot, false, null); refresh = Load(refreshCfg);
            all.Single(x => Convert.ToString(x["slug"]) == "fixture-model-1")["effective_context_window_percent"] = 91;
            string refreshedPath = Path.Combine(Path.GetDirectoryName(refreshCfg), "refreshed-models.json"); File.WriteAllText(refreshedPath, json.Serialize(new Dictionary<string, object> { { "models", all } }));
            refresh.RefreshDefaults(refreshedPath);
            Equal(Model(refresh, "fixture-model-1").EffectivePercent, 91, "existing model updated effective percent"); Equal(Model(refresh, "fixture-model-4").EffectivePercent, 95, "new model effective percent from official field");
            refresh.Save(backupRoot, false, null); refresh = Load(refreshCfg);
            Equal(Model(refresh, "fixture-model-1").EffectivePercent, 91, "refreshed baseline persisted"); Equal(Model(refresh, "fixture-model-1").CustomWindow, (long?)800000, "custom override retained after refresh");
            VerifyCatalogPreservation(refreshedPath, refresh.ManagedPath);
        });
        Test("empty official model arrays are rejected before refresh mutation", delegate
        {
            string emptyCfg = Fixture("empty-catalog", rootText); var unchanged = Load(emptyCfg); SetTwo(unchanged);
            string emptyPath = Path.Combine(Path.GetDirectoryName(emptyCfg), "empty-models.json"); File.WriteAllText(emptyPath, "{\"models\":[]}");
            int countBefore = unchanged.Models.Count; string sourceBefore = unchanged.SourceDescription;
            ExpectFailure(delegate { unchanged.RefreshDefaults(emptyPath); }, "empty catalog rejected by same rule as official runtime");
            Equal(unchanged.Models.Count, countBefore, "model list unchanged on empty refresh"); Equal(unchanged.SourceDescription, sourceBefore, "metadata source unchanged on empty refresh");
            Assert(unchanged.Models.All(x => x.CatalogSupported), "existing official models remain usable");
        });
        Test("runtime fixture prepared using actual manager output", delegate
        {
            string runtimeCfg = Fixture("runtime", rootText.Replace("model_context_window = 900000 # preserve this comment\r\n", "").Replace("model_auto_compact_token_limit = 720000\r\n", ""));
            var runtime = Load(runtimeCfg); SetTwo(runtime); runtime.Save(backupRoot, false, null);
            VerifyCatalogPreservation(cachePath, runtime.ManagedPath);
            File.WriteAllText(Path.Combine(runRoot, "runtime-fixture.json"), json.Serialize(new { config = runtimeCfg, catalog = runtime.ManagedPath, cache_sha256 = sourceHash, windows = new Dictionary<string, long> { { "fixture-model-1", 800000 }, { "fixture-model-2", 400000 } }, thresholds = new Dictionary<string, long> { { "fixture-model-1", 640000 }, { "fixture-model-2", 320000 } } }));
        });
        File.WriteAllText(Path.Combine(runRoot, "test-results.json"), json.Serialize(new { passed = passed, failed = failed, source_cache_sha256 = sourceHash, run_root = runRoot, cases = results }));
        Console.WriteLine("RESULT passed=" + passed + " failed=" + failed + " run_root=" + runRoot);
        return failed == 0 ? 0 : 1;
    }
}
