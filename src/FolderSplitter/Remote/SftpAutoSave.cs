using System.Net.Sockets;
using Renci.SshNet.Common;

namespace QuadExplorer;

internal enum SftpSaveState { Watching, Reading, Waiting, Uploading, Verifying, Saved, Empty, Offline, Failed, Cancelled, Conflict }

// Created on the UI thread. At most one snapshot or publication per editor. A
// change during a save schedules another pass against the newly committed bytes.
internal sealed class SftpAutoSave : IDisposable
{
    private readonly SftpEditWatch watch;
    private readonly System.Windows.Forms.Timer retry = new() { Interval = 1200 };
    private readonly SftpWorkspace workspace;
    private readonly string remote;
    private SftpSite site;
    private bool queued, disposed, paused;
    private int waitingAttempts;
    private SftpEditVersion baseline;
    private SftpEditVersion? unconfirmed;
    private CancellationTokenSource? active;

    internal SftpWorkingCopy Copy { get; }
    internal SftpSaveState State { get; private set; }
    internal bool Busy { get; private set; }
    internal int Percent { get; private set; }
    internal DateTime LastSaved { get; private set; }
    internal event Action? Changed;
    internal event Action<SftpSite>? Published;

    internal SftpAutoSave(SftpWorkspace workspace, SftpSite site, string remote, SftpWorkingCopy copy)
    {
        this.workspace = workspace;
        this.site = site;
        this.remote = remote;
        baseline = copy.Initial;
        Copy = copy;
        watch = new SftpEditWatch(copy.Path, OnChange);
        retry.Tick += (_, _) => { retry.Stop(); OnChange(); };
        workspace.SiteChanged += ConnectionChanged;
        if (!site.IsConnected) State = SftpSaveState.Offline;
    }

    private void Set(SftpSaveState next)
    {
        State = next;
        Changed?.Invoke();
    }

    private void ConnectionChanged(string alias)
    {
        if (!Busy && State != SftpSaveState.Conflict && alias == site.Profile.Alias && !site.IsConnected)
        {
            retry.Stop();
            Set(SftpSaveState.Offline);
        }
    }

    internal void Pause() { paused = true; retry.Stop(); }
    internal void Resume() { paused = false; OnChange(); }

    private void OnChange()
    {
        if (disposed || paused || State is SftpSaveState.Offline or SftpSaveState.Failed or SftpSaveState.Cancelled or SftpSaveState.Conflict) return;
        if (Busy) { queued = true; return; }
        _ = SyncAsync();
    }

    // Never silently follow an alias to another endpoint after a profile change.
    internal async Task RetryAsync(Control owner, UiText text)
    {
        if (Busy || disposed || State == SftpSaveState.Conflict) return;
        if (!site.IsConnected)
        {
            var profile = site.Profile;
            if (workspace.Find(profile.Alias) != profile || profile.Fingerprint.Length == 0)
            { Set(SftpSaveState.Conflict); return; }
            Busy = true;
            Changed?.Invoke();
            SftpSite? connected;
            try { connected = await workspace.ConnectAsync(owner, text, profile); }
            finally { Busy = false; Changed?.Invoke(); }
            if (connected == null) { Set(SftpSaveState.Offline); return; }
            if (connected.Profile != profile || connected.Root != site.Root) { Set(SftpSaveState.Conflict); return; }
            site = connected;
        }
        waitingAttempts = 0;
        await SyncAsync(allowEmpty: State == SftpSaveState.Empty);
    }

    private void WaitForFile()
    {
        if (!site.IsConnected) { Set(SftpSaveState.Offline); return; }
        // A sharing violation can last for the entire time a document is open.
        // Only retry local reads; a failed network write needs an explicit retry.
        retry.Interval = ++waitingAttempts > 5 ? 4000 : 1000;
        retry.Start();
        Set(SftpSaveState.Waiting);
    }

    internal void CancelSave() => active?.Cancel();

    private async Task SyncAsync(bool allowEmpty = false)
    {
        retry.Stop();
        if (!site.IsConnected) { Set(SftpSaveState.Offline); return; }
        Busy = true;
        long revision = watch.Revision;
        using var cancel = new CancellationTokenSource();
        active = cancel;
        var token = cancel.Token;
        try
        {
            Set(SftpSaveState.Reading);
            if (site.PendingChange != null) { WaitForFile(); return; }
            if (unconfirmed is { } attempted)
            {
                // Resolve before checking the local copy: the user may have reverted to
                // the pre-save bytes while offline, which is itself a new edit after commit.
                baseline = await SftpEditStore.ResolvePublishAsync(site, remote, baseline, attempted, token);
                unconfirmed = null;
                if (baseline == attempted)
                {
                    LastSaved = DateTime.Now;
                    Published?.Invoke(site);
                }
            }
            SftpEditVersion version;
            FileStream? snapshot;
            try { (version, snapshot) = await Copy.PrepareAsync(baseline, token); }
            catch (IOException ex) when (ex is EndOfStreamException or FileNotFoundException or DirectoryNotFoundException ||
                (ex.HResult & 0xffff) is 32 or 33) { WaitForFile(); return; }
            using var source = snapshot;
            token.ThrowIfCancellationRequested();
            if (!site.IsConnected) { Set(SftpSaveState.Offline); return; }
            if (revision != watch.Revision || site.PendingChange != null) { WaitForFile(); return; }
            waitingAttempts = 0;
            if (source == null)
            { Set(LastSaved == default ? SftpSaveState.Watching : SftpSaveState.Saved); return; }
            // A writer may truncate the file before rewriting its contents.
            if (version.Length == 0 && !allowEmpty) { Set(SftpSaveState.Empty); return; }
            Percent = 0;
            var progress = new Progress<(bool Verifying, int Percent)>(value =>
            {
                if (active != cancel || token.IsCancellationRequested || State is not (SftpSaveState.Uploading or SftpSaveState.Verifying)) return;
                Percent = value.Percent;
                Set(value.Verifying ? SftpSaveState.Verifying : SftpSaveState.Uploading);
            });
            site.PendingChange = cancel;
            try
            {
                Set(SftpSaveState.Uploading);
                await FileOperations.RunServerChangeAsync(() => SftpEditStore.SaveAsync(site, remote, baseline, source, version, token, progress));
            }
            catch (SftpPublishUnconfirmedException)
            {
                unconfirmed = version;
                Set(site.IsConnected ? SftpSaveState.Failed : SftpSaveState.Offline);
                return;
            }
            finally { site.PendingChange = null; }
            baseline = version;
            LastSaved = DateTime.Now;
            Set(SftpSaveState.Saved);
            Published?.Invoke(site);
        }
        catch (SftpEditConflictException) { Set(SftpSaveState.Conflict); }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { Set(SftpSaveState.Cancelled); }
        catch (Exception ex) when (ex is IOException or InvalidDataException or UnauthorizedAccessException or SshException or SocketException
            or OperationCanceledException or InvalidOperationException or TimeoutException or ArgumentException or NotSupportedException)
        { Set(site.IsConnected ? SftpSaveState.Failed : SftpSaveState.Offline); }
        finally
        {
            active = null;
            Busy = false;
            Changed?.Invoke();
            // Retry may already have saved the revision whose debounced event
            // arrived during verification. Only read again for a newer edit.
            if (queued)
            {
                queued = false;
                if (watch.Revision != revision) OnChange();
            }
        }
    }

    internal async Task<bool> CanRemoveAsync(CancellationToken token = default)
    {
        if (Busy || State is not (SftpSaveState.Watching or SftpSaveState.Saved)) return false;
        long revision = watch.Revision;
        try
        {
            var local = await Copy.VersionAsync(token, exclusive: true);
            return revision == watch.Revision && local == baseline && site.IsConnected;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; }
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        active?.Cancel();
        workspace.SiteChanged -= ConnectionChanged;
        watch.Dispose();
        retry.Dispose();
        Changed = null;
        Published = null;
    }
}
