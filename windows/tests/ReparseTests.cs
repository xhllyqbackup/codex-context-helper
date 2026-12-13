using System;
using System.Collections.Generic;
using System.IO;
using CodexContextV2;
class ReparseTests
{
    static void Main(string[] args)
    {
        string junction = args[0], backups = args[1];
        if ((File.GetAttributes(junction) & FileAttributes.ReparsePoint) == 0)
            throw new Exception("Fixture is not a reparse point.");
        string probe = Path.Combine(junction, "context-helper-guard-read-only-test-no-create.toml");
        if (File.Exists(probe)) throw new Exception("Probe path unexpectedly exists.");
        bool blocked = false;
        try
        {
            // Even a broken guard cannot write: expected existing bytes, absent target, and a no-op change.
            ConfigEngine.SaveBatch(new List<FileChange> { new FileChange { Path = probe,
                Before = new byte[0], After = new byte[0] } }, backups);
        }
        catch (IOException ex) { blocked = ex.ToString().Contains("reparse"); }
        if (!blocked) throw new Exception("FAIL target Junction guard");
        Console.WriteLine("PASS target ancestor Junction refused before mutation");
        blocked = false;
        try { ConfigEngine.SaveBatch(new List<FileChange>(), Path.Combine(junction, "context-helper-no-create-backups")); }
        catch (IOException ex) { blocked = ex.ToString().Contains("reparse"); }
        if (!blocked) throw new Exception("FAIL backup Junction guard");
        Console.WriteLine("PASS backup ancestor Junction refused before mutation");
        if (File.Exists(probe)) throw new Exception("Unexpected mutation.");
        Console.WriteLine("PASS no files written in existing Junction");
        Console.WriteLine("ALL PASS 3");
    }
}
