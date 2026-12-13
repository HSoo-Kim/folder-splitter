using QuadExplorer;
using System.Diagnostics;
using System.Runtime.InteropServices;

internal static partial class Program
{
    // Opt-in stress check on the private desktop. GetGuiResources reports the caller
    // hosting the list. Sample the interactive desktop's Explorer separately.
    private static void RunShellResourceScenario(string[] folders)
    {
        CheckBrowserShutdown();
        const int files = 40;
        foreach (var folder in folders)
            for (int i = 0; i < files; i++) File.WriteAllText(Path.Combine(folder, $"{i}.txt"), "fixture");
        using var form = new Form { Width = 1000, Height = 700 };
        var pane = new ExplorerPane(1, new PaneState { Tabs = [folders[0]] }) { Dock = DockStyle.Fill };
        form.Controls.Add(pane);
        form.Shown += async (_, _) =>
        {
            try
            {
                var host = pane.ActiveView!;
                if (!host.HasNavigated) await NavigationSignal(host).WaitAsync(TimeSpan.FromSeconds(15));
                await ItemCount(host, files);
                ScrollWindowThread(NativeAppearanceList(host), out uint owner);
                Check(owner == Environment.ProcessId, $"native list belongs to the test process ({owner})");
                int next = 0;
                async Task Cycle()
                {
                    next = (next + 1) % folders.Length;
                    await Navigate(host, () => host.Navigate(folders[next]));
                    await ItemCount(host, files);
                    pane.AddTab(folders[(next + 1) % folders.Length]);
                    var tab = pane.ActiveView!;
                    if (!tab.HasNavigated) await NavigationSignal(tab).WaitAsync(TimeSpan.FromSeconds(15));
                    await ItemCount(tab, files);
                    pane.CloseTab(remember: false);
                    for (int i = 0; i < 4; i++) form.Size = new Size(960 + 16 * i, 660 + 8 * i);
                    await NativeAppearanceIdle(host.RefreshFolder);
                    await ItemCount(host, files);
                }

                for (int i = 0; i < 12; i++) await Cycle();
                var warm = SampleShellResources(0);
                var last = warm;
                for (int i = 1; i <= 100; i++)
                {
                    await Cycle();
                    if (i % 25 == 0) last = SampleShellResources(i);
                }
                Check(pane.TabCount == 1 && pane.ActiveView == host, "each tab cycle restores the original view");
                Check(last.Gdi <= warm.Gdi + 16 && last.User <= warm.User + 16,
                    "100 navigation, tab, resize and refresh cycles keep GDI and USER counts within 16 of warm-up");
                var timer = (System.Windows.Forms.Timer)typeof(ExplorerPane)
                    .GetField("filterTimer", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!
                    .GetValue(pane)!;
                timer.Start();
                pane.Dispose();
                Check(!timer.Enabled, "closing a pane stops an outstanding filter timer");
            }
            catch (Exception ex) { failures++; Console.Error.WriteLine("FAIL " + ex); }
            finally { form.Close(); }
        };
        Application.Run(form);
    }

    private static void CheckBrowserShutdown()
    {
        // Simulate a disconnected event source without changing the live Shell.
        var browser = System.Reflection.DispatchProxy.Create<IExplorerBrowser, BrowserCalls>();
        var calls = (BrowserCalls)browser;
        ShellViewHost.DestroyBrowser(browser, null);
        Check(calls.Log.SequenceEqual(["Destroy"]), "an initialized browser is destroyed even when Advise did not finish");
        calls.Log.Clear();
        ShellViewHost.DestroyBrowser(browser, 0);
        Check(calls.Log.SequenceEqual(["Unadvise 0", "Destroy"]), "a zero-valued subscription is still unadvised");
        calls.Log.Clear();
        calls.Disconnected = true;
        ShellViewHost.DestroyBrowser(browser, 17);
        Check(calls.Log.SequenceEqual(["Unadvise 17", "Destroy"]), "a disconnected event sink does not skip browser destruction");
    }

    public class BrowserCalls : System.Reflection.DispatchProxy
    {
        public List<string> Log { get; } = [];
        public bool Disconnected { get; set; }

        protected override object? Invoke(System.Reflection.MethodInfo? method, object?[]? args)
        {
            Log.Add(method!.Name + (args is [uint id] ? " " + id : ""));
            if (Disconnected) throw new COMException("Simulated Shell disconnect.");
            return null;
        }
    }

    private static (uint Gdi, uint User) SampleShellResources(int cycles)
    {
        // Measure retained objects at equivalent points, after the warm-up.
        GC.Collect();
        GC.WaitForPendingFinalizers();
        GC.Collect();
        using var process = Process.GetCurrentProcess();
        uint gdi = GetGuiResources(process.Handle, 0), user = GetGuiResources(process.Handle, 1);
        if (gdi == 0 || user == 0) throw new InvalidOperationException("GetGuiResources failed");
        Console.WriteLine($"SHELL_RESOURCES cycles={cycles} gdi={gdi} user={user} handles={process.HandleCount}");
        return (gdi, user);
    }

    [DllImport("user32.dll")]
    private static extern uint GetGuiResources(nint process, uint kind);
}
