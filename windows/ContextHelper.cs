using System;
using System.Reflection;

[assembly: AssemblyTitle("Codex 模型与上下文配置助手")]
[assembly: AssemblyProduct("Codex 模型与上下文配置助手便携版")]
[assembly: AssemblyVersion("2.3.0.0")]
[assembly: AssemblyFileVersion("2.3.0.0")]

// Stable entry point; UI, model metadata and safe file edits are separate modules.
static class Program {
    [STAThread]
    static int Main(string[] args) { return ProgramV2.Main(args); }
}
