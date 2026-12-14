// Stands in for claude.exe in tests/voice.ps1: records how it was run in
// $FAKE_OUT, then answers as `claude -p` does. claude-fail holds what a
// failing run prints, claude-sleep the seconds a slow one takes.
using System;
using System.Collections;
using System.IO;
using System.Text;
using System.Threading;

class FakeClaude
{
    static int Main(string[] args)
    {
        string d = Environment.GetEnvironmentVariable("FAKE_OUT");
        File.WriteAllLines(Path.Combine(d, "claude-args"), args);
        File.WriteAllText(Path.Combine(d, "claude-cwd"), Directory.GetCurrentDirectory());
        StringBuilder env = new StringBuilder();
        foreach (DictionaryEntry e in Environment.GetEnvironmentVariables())
            env.AppendLine(e.Key + "=" + e.Value);
        File.WriteAllText(Path.Combine(d, "claude-env"), env.ToString());
        File.WriteAllText(Path.Combine(d, "claude-stdin"), Console.In.ReadToEnd());
        string fail = Path.Combine(d, "claude-fail");
        if (File.Exists(fail)) { Console.Out.Write(File.ReadAllText(fail)); return 1; }
        string sleep = Path.Combine(d, "claude-sleep");
        if (File.Exists(sleep))
            Thread.Sleep((int)(double.Parse(File.ReadAllText(sleep).Trim()) * 1000));
        Console.Out.Write("{\"say\":\"Beep!\"}\n");
        return 0;
    }
}
