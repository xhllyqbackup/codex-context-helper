using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Web.Script.Serialization;

namespace CodexContextV2
{
    public class EnvironmentCheck
    {
        public string Name, Status, Detail, Action;
    }

    // Read-only diagnostics: no probes, services, authentication files or network requests.
    public static class EnvironmentChecks
    {
        const long MaxReadBytes = 16000000;

        public static List<EnvironmentCheck> Scan(string configPath, string backupPath, string catalogOverride)
        {
            var results = new List<EnvironmentCheck>();
            string configuredCatalog = null;

            Add(results, "Windows 系统", delegate(EnvironmentCheck c) {
                bool windows = Environment.OSVersion.Platform == PlatformID.Win32NT;
                c.Status = windows ? "正常" : "需处理";
                c.Detail = windows ? "当前程序运行于 Windows。" : "本便携版面向 Windows。";
                c.Action = windows ? "无需处理。" : "请在 Windows 电脑上运行本便携版。";
            });
            Add(results, ".NET 运行环境", delegate(EnvironmentCheck c) {
                bool supported = Environment.Version.Major >= 4;
                c.Status = supported ? "正常" : "需处理";
                c.Detail = "当前程序已启动；CLR " + Environment.Version + "，" + (Environment.Is64BitProcess ? "64" : "32") + " 位进程。";
                c.Action = supported ? "当前运行环境可运行本程序；无需安装额外后台服务。" : "请安装受 Windows 支持的 .NET Framework 4.x。";
            });
            Add(results, "Codex 本地资料", delegate(EnvironmentCheck c) {
                string home = Environment.GetEnvironmentVariable("CODEX_HOME");
                if (String.IsNullOrWhiteSpace(home)) home = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex");
                home = FullPath(home);
                if (!Directory.Exists(home)) {
                    c.Status = "未验证"; c.Detail = "未找到默认 Codex 资料目录：" + home + "。";
                    c.Action = "可先打开 Codex 完成初始化，或选择已有配置文件；助手仍可打开。"; return;
                }
                File.GetAttributes(home);
                bool evidence = File.Exists(Path.Combine(home, "config.toml")) || File.Exists(Path.Combine(home, "models_cache.json"));
                c.Status = evidence ? "正常" : "未验证";
                c.Detail = "发现 Codex 资料目录" + (evidence ? "及配置或模型缓存" : "，但未发现配置或模型缓存") + "：" + home + "。";
                c.Action = "此项仅检查本地资料，不代表已登录、已安装成功或拥有模型使用权限。";
            });
            Add(results, "配置文件读取", delegate(EnvironmentCheck c) {
                string path = FullPath(configPath);
                if (!File.Exists(path)) {
                    c.Status = "需处理"; c.Detail = "未找到所选配置文件，或当前用户无法访问：" + path + "。";
                    c.Action = "先在 Codex 初始化配置，或点击“选择文件”选择已有 config.toml。"; return;
                }
                string text = ReadUtf8(path);
                // Reuse the editor's conservative root scanner, not an unofficial TOML parser.
                configuredCatalog = ConfigEngine.ReadRoot(text, "model_catalog_json");
                ConfigEngine.ReadRoot(text, "model");
                c.Status = "正常"; c.Detail = "配置可读，根级参数可安全识别：" + path + "。";
                c.Action = "此项只检查本工具可识别的根级结构；完整配置是否有效由 Codex 加载核验。";
            });
            Add(results, "模型资料读取", delegate(EnvironmentCheck c) {
                string config = FullPath(configPath);
                string home = Path.GetDirectoryName(config);
                string source = configuredCatalog;
                if (String.IsNullOrWhiteSpace(source)) source = String.IsNullOrWhiteSpace(catalogOverride) ? Path.Combine(home, "models_cache.json") : catalogOverride;
                if (!Path.IsPathRooted(source)) source = Path.Combine(home, source);
                source = FullPath(source);
                if (!File.Exists(source)) {
                    c.Status = "需处理"; c.Detail = "未找到模型资料文件，或当前用户无法访问：" + source + "。";
                    c.Action = "在 Codex 刷新模型后重新检测，或导入官方模型目录 JSON；不影响助手打开。"; return;
                }
                var serializer = new JavaScriptSerializer { MaxJsonLength = (int)MaxReadBytes, RecursionLimit = 100 };
                var doc = serializer.Deserialize<Dictionary<string, object>>(ReadUtf8(source));
                object value;
                if (doc == null || !doc.TryGetValue("models", out value) || !(value is IList)) throw new FormatException("模型资料缺少 models 数组。");
                var models = (IList)value;
                if (models.Count == 0) throw new FormatException("模型资料的 models 数组为空。");
                foreach (object entry in models) {
                    var model = entry as Dictionary<string, object>; object slug;
                    if (model == null || !model.TryGetValue("slug", out slug) || !(slug is string) || String.IsNullOrWhiteSpace((string)slug))
                        throw new FormatException("模型资料包含缺少模型标识的条目。");
                }
                c.Status = "正常"; c.Detail = "JSON 可读，包含 " + models.Count + " 个模型：" + source + "。";
                c.Action = "本地目录不等于账号可用模型或服务端容量；实际使用由 Codex 核验。";
            });
            Add(results, "配置保存条件", delegate(EnvironmentCheck c) {
                string path = FullPath(configPath);
                if (Directory.Exists(path)) throw new IOException("所选配置路径是文件夹。");
                bool blocked; string issue = AttributeIssue(path, true, out blocked);
                c.Status = blocked ? "需处理" : "未验证";
                c.Detail = issue ?? "未发现配置文件只读属性或路径链接；只检查了文件和父目录属性。";
                c.Action = blocked ? "请选择普通可访问路径；只读文件需由用户解除只读，再重新检测。" : "未创建写入探针；写入权限、文件占用及文件变化仍需保存时核验。";
            });
            Add(results, "备份位置", delegate(EnvironmentCheck c) {
                string path = FullPath(backupPath);
                if (File.Exists(path)) throw new IOException("备份位置是文件，须选择文件夹。");
                bool blocked; string issue = AttributeIssue(path, false, out blocked);
                c.Status = blocked ? "需处理" : "未验证";
                c.Detail = issue ?? (Directory.Exists(path) ? "备份文件夹存在，目录属性可读取：" : "备份文件夹尚不存在，保存时将尝试创建：") + path + "。";
                c.Action = blocked ? "点击“更改位置”选择普通可访问的备份文件夹。" : "未创建文件或目录；实际创建及写入权限仍需保存时核验。";
            });
            Add(results, "程序偏好保存位置", delegate(EnvironmentCheck c) {
                string programDir = Environment.GetEnvironmentVariable("CODEX_CONTEXT_HELPER_DIR");
                if (String.IsNullOrWhiteSpace(programDir)) programDir = AppDomain.CurrentDomain.BaseDirectory;
                string path = FullPath(Path.Combine(programDir, "save"));
                if (File.Exists(path)) throw new IOException("程序的 save 路径是文件，无法保存偏好。请把便携版移到可写文件夹。");
                bool blocked; string issue = AttributeIssue(path, false, out blocked);
                c.Status = blocked ? "需处理" : "未验证";
                c.Detail = issue ?? (Directory.Exists(path) ? "偏好文件夹存在，目录属性可读取：" : "偏好文件夹尚不存在，保存偏好时将尝试创建：") + path + "。";
                c.Action = blocked ? "把便携版放到普通可访问文件夹后重新打开。" : "未创建目录或读取偏好内容；写入权限仍需保存偏好时核验。";
            });
            return results;
        }

        static void Add(List<EnvironmentCheck> results, string name, Action<EnvironmentCheck> run)
        {
            var c = new EnvironmentCheck { Name = name, Status = "未验证", Detail = "", Action = "" };
            try { run(c); }
            catch (Exception ex) {
                c.Status = "需处理";
                c.Detail = "此项检测未完成：" + ex.Message;
                c.Action = "检查此项路径或文件后重新检测；其他项目继续检测，助手仍可打开。";
            }
            results.Add(c);
        }

        static string FullPath(string input)
        {
            if (String.IsNullOrWhiteSpace(input)) throw new ArgumentException("未指定路径。");
            return Path.GetFullPath(input);
        }

        static string ReadUtf8(string path)
        {
            CheckSensitivePath(path);
            using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) {
                if (stream.Length > MaxReadBytes) throw new IOException("文件过大，本次只读检测上限为 16 MB。");
                using (var reader = new BinaryReader(stream)) {
                    byte[] bytes = reader.ReadBytes((int)MaxReadBytes + 1);
                    if (bytes.Length > MaxReadBytes) throw new IOException("文件过大，本次只读检测上限为 16 MB。");
                    return ConfigEngine.Decode(bytes);
                }
            }
        }

        static void CheckSensitivePath(string path)
        {
            string file = Path.GetFileName(path);
            if (String.Equals(file, "auth.json", StringComparison.OrdinalIgnoreCase) || String.Equals(file, "credentials.json", StringComparison.OrdinalIgnoreCase) || String.Equals(file, "history.jsonl", StringComparison.OrdinalIgnoreCase))
                throw new IOException("此路径是身份验证或历史资料，环境检测不会读取。请选择官方模型目录 JSON。");
            string normalized = path.Replace(Path.AltDirectorySeparatorChar, Path.DirectorySeparatorChar);
            foreach (string part in normalized.Split(Path.DirectorySeparatorChar))
                if (String.Equals(part, "sessions", StringComparison.OrdinalIgnoreCase) || String.Equals(part, "archived_sessions", StringComparison.OrdinalIgnoreCase) || String.Equals(part, "chats", StringComparison.OrdinalIgnoreCase))
                    throw new IOException("此路径位于聊天资料目录，环境检测不会读取。请选择官方模型目录 JSON。");
        }

        // Walk only attributes of the named path and ancestors; never enumerate or follow a tree.
        static string AttributeIssue(string path, bool isConfig, out bool blocked)
        {
            blocked = false;
            string cursor = path;
            string readOnlyDirectory = null;
            bool foundAncestor = false;
            while (!String.IsNullOrEmpty(cursor)) {
                if (File.Exists(cursor) || Directory.Exists(cursor)) {
                    FileAttributes attrs = File.GetAttributes(cursor);
                    foundAncestor = true;
                    if ((attrs & FileAttributes.Directory) == 0 && !String.Equals(cursor, path, StringComparison.OrdinalIgnoreCase)) {
                        blocked = true; return "路径的父位置是文件，无法创建或保存到此位置：" + cursor + "。";
                    }
                    if ((attrs & FileAttributes.ReparsePoint) != 0) { blocked = true; return "路径包含 Junction 或其他链接，保存会拒绝此路径：" + cursor + "。"; }
                    if (isConfig && String.Equals(cursor, path, StringComparison.OrdinalIgnoreCase) && (attrs & FileAttributes.ReadOnly) != 0)
                        { blocked = true; return "配置文件设置了只读属性：" + cursor + "。"; }
                    // Directory ReadOnly is not an ACL/write permission verdict on Windows.
                    if ((attrs & FileAttributes.Directory) != 0 && (attrs & FileAttributes.ReadOnly) != 0)
                        if (readOnlyDirectory == null) readOnlyDirectory = "目录带有只读属性；Windows 的此属性不能直接判断写入权限，仍需保存时核验：" + cursor + "。";
                }
                string parent = Path.GetDirectoryName(cursor);
                if (String.Equals(parent, cursor, StringComparison.OrdinalIgnoreCase)) break;
                cursor = parent;
            }
            if (!foundAncestor) throw new DirectoryNotFoundException("无法访问路径所在磁盘或父目录。请检查路径及磁盘是否可用。");
            return readOnlyDirectory;
        }
    }
}
