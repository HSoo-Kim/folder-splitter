using System.ComponentModel;
using System.Diagnostics;
using System.Net.Sockets;
using Renci.SshNet.Common;

namespace QuadExplorer;

// Independent top-level window: the user can keep browsing or edit another file.
// Office and code editors often reuse a process; its exit is not an edit boundary.
internal sealed class SftpSyncWindow : Form
{
    private readonly UiText text;
    private readonly SftpWorkspace workspace;
    private readonly SftpPath location;
    private readonly CancellationTokenSource cancel = new();
    private readonly Label status, hint, detail;
    private readonly Button showFolder, retry, finish;
    private readonly Font heading;
    private readonly ToolTip tips = new();
    private bool opening, openFailed, stopping, finishing, finished;
    internal SftpAutoSave? Sync { get; private set; }
    internal event Action<SftpSite>? Published;

    private sealed class SyncLabel : Label
    {
        public override Size GetPreferredSize(Size proposedSize)
        {
            // At fractional DPI the measured text can round down below one full font line.
            Size size = base.GetPreferredSize(proposedSize);
            size.Height = Math.Max(size.Height, Font.Height);
            return size;
        }
    }

    internal SftpSyncWindow(MainForm parent, UiText text, SftpWorkspace workspace, SftpSite site, SftpPath location, SftpAppKind kind)
    {
        this.text = text;
        this.workspace = workspace;
        this.location = location;
        string file = SftpPath.Leaf(location.Path);
        SuspendLayout();
        Name = "ServerSync";
        Text = text.T("Server Auto Save") + " — " + file;
        Font = parent.Font;
        Icon = parent.Icon;
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        StartPosition = FormStartPosition.Manual;
        BackColor = Theme.Canvas;
        heading = new Font(Theme.TitleFace, Font.Size + 1.5f);
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        ClientSize = new Size(520, 1);
        var stack = new TableLayoutPanel
        {
            ColumnCount = 1, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Dock = DockStyle.Fill, BackColor = Theme.Canvas, Margin = Padding.Empty, Padding = new Padding(18, 15, 18, 14)
        };
        stack.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 484));
        Label Line(string id, string value, Color color, int top, bool bold = false, bool single = false)
        {
            var label = new SyncLabel
            {
                Name = id, Text = value, AutoSize = !single, UseMnemonic = false, AutoEllipsis = single,
                ForeColor = color, BackColor = Theme.Canvas, Margin = new Padding(0, top, 0, 0),
                Font = bold ? heading : Font, Anchor = AnchorStyles.Left | AnchorStyles.Right,
                MaximumSize = new Size(484, 0), TextAlign = ContentAlignment.MiddleLeft
            };
            if (single)
            {
                // The initial height of the auto-sized form is a single pixel.
                // A fixed label without a row minimum can collapse at high DPI.
                label.MinimumSize = new Size(0, bold ? 26 : 23);
                label.Height = label.MinimumSize.Height;
                tips.SetToolTip(label, value);
            }
            stack.Controls.Add(label);
            return label;
        }
        Line("ServerSyncName", file, Theme.Text, 0, bold: true, single: true);
        Line("ServerSyncLocation", text.T("Server · {0}", location.Alias) + "    " + SftpPath.Parent(location.Path), Theme.Accent, 1, single: true);
        stack.Controls.Add(new Panel { Height = 1, Dock = DockStyle.Top, BackColor = Theme.Border, Margin = new Padding(0, 11, 0, 0) });
        status = Line("ServerSyncStatus", text.T("Loading..."), Theme.Text, 13, bold: true);
        hint = Line("ServerSyncHint", "", Theme.Muted, 5);
        detail = Line("ServerSyncLocal", "", Theme.Muted, 8, single: true);
        var actions = new FlowLayoutPanel
        {
            FlowDirection = FlowDirection.RightToLeft, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
            BackColor = Theme.Canvas, Dock = DockStyle.Fill, Margin = new Padding(0, 14, 0, 0)
        };
        Button Command(string id, string key, Action action)
        {
            string label = text.T(key);
            var button = Theme.Button(label, label, action);
            button.Name = id;
            button.Dock = DockStyle.None;
            button.AutoSizeMode = AutoSizeMode.GrowAndShrink;
            button.AutoSize = true;
            button.Padding = new Padding(9, 3, 9, 3);
            button.MinimumSize = new Size(86, 30);
            button.Margin = new Padding(6, 2, 0, 2);
            actions.Controls.Add(button);
            return button;
        }
        retry = Command("ServerSyncRetry", "Retry", () =>
        {
            if (Sync!.Busy) Sync.CancelSave();
            else _ = Sync.RetryAsync(this, text);
        });
        retry.BackColor = Theme.Selected;
        retry.ForeColor = Theme.Accent;
        retry.Visible = false;
        finish = Command("ServerSyncFinish", "Finish editing", () => _ = FinishAsync());
        finish.AccessibleName = finish.Text = text.T("Cancel");
        showFolder = Command("ServerSyncFolder", "Open working folder", OpenFolder);
        showFolder.Enabled = false;
        stack.Controls.Add(actions);
        Controls.Add(stack);
        Theme.Apply(this);
        ResumeLayout(true);
        Load += (_, _) =>
        {
            var area = Screen.FromControl(parent).WorkingArea;
            Location = new Point(Math.Clamp(parent.Left + (parent.Width - Width) / 2, area.Left, Math.Max(area.Left, area.Right - Width)),
                Math.Clamp(parent.Top + (parent.Height - Height) / 2, area.Top, Math.Max(area.Top, area.Bottom - Height)));
        };
        Shown += async (_, _) => await StartAsync(site, kind);
    }

    internal void Reveal(bool finishRequested = false)
    {
        if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal;
        Activate();
        if (finishRequested) hint.Text = text.T("Finish editing before closing Folder Splitter.");
    }

    private async Task StartAsync(SftpSite site, SftpAppKind kind)
    {
        bool downloading = true;
        SftpWorkingCopy? copy = null;
        var token = cancel.Token;
        try
        {
            var progress = new Progress<int>(percent =>
            {
                if (downloading && !token.IsCancellationRequested)
                    status.Text = text.T("Downloading from server · {0}%", percent);
            });
            copy = await SftpWorkingCopy.DownloadAsync(site, location.Path, token, progress);
            downloading = false;
            token.ThrowIfCancellationRequested();
            Sync = new SftpAutoSave(workspace, site, location.Path, copy);
            Sync.Changed += Render;
            Sync.Published += target => Published?.Invoke(target);
            detail.Text = text.T("Working copy: {0}", copy.Path);
            tips.SetToolTip(detail, copy.Path);
            showFolder.Enabled = true;
            opening = true;
            status.Text = text.T("Opening local app…");
            finish.Enabled = false;
            try { workspace.OpenLocalEditor(copy.Path, kind); }
            catch (Exception ex) when (ex is IOException or Win32Exception or UnauthorizedAccessException or InvalidOperationException or NotSupportedException)
            { openFailed = true; }
            finally { opening = false; }
            Render();
        }
        catch (Exception ex) when (ex is IOException or SshException or SocketException or OperationCanceledException or
            UnauthorizedAccessException or TimeoutException or ArgumentException or InvalidOperationException or Win32Exception or NotSupportedException)
        {
            downloading = false;
            if (Sync == null) copy?.Remove();
            if (IsDisposed) return;
            status.ForeColor = Theme.ErrorText;
            status.Text = text.T("Could not download the file. Check the connection, permissions and free disk space.");
            finish.AccessibleName = finish.Text = text.T("Close");
        }
    }

    private void Render()
    {
        var sync = Sync!;
        var phase = sync.State;
        bool problem = phase is SftpSaveState.Conflict or SftpSaveState.Offline or SftpSaveState.Failed
            or SftpSaveState.Cancelled or SftpSaveState.Empty;
        status.ForeColor = problem ? Theme.ErrorText : Theme.Text;
        status.Text = phase switch
        {
            SftpSaveState.Reading => text.T("Checking local changes…"),
            SftpSaveState.Waiting => text.T("The file is busy. Auto Save will resume when it is available."),
            SftpSaveState.Uploading => text.T("Uploading to server · {0}%", sync.Percent),
            SftpSaveState.Verifying => text.T("Verifying upload and original · {0}%", sync.Percent),
            SftpSaveState.Saved => text.T("Saved to {0} at {1}", location.Alias, sync.LastSaved.ToString("T")),
            SftpSaveState.Empty => text.T("The local file is empty. Auto Save paused."),
            SftpSaveState.Offline => text.T(sync.Busy ? "Reconnecting…" : "Disconnected. Your changes are in the working folder."),
            SftpSaveState.Conflict => text.T("The server original changed. Auto Save stopped."),
            SftpSaveState.Failed => text.T("Upload failed. The working copy is safe."),
            SftpSaveState.Cancelled => text.T("Save cancelled. Your changes are in the working folder."),
            _ => text.T("Auto Save is on")
        };
        hint.Text = text.T(phase switch
        {
            SftpSaveState.Offline => "Reconnect to send your edits after checking the server original.",
            SftpSaveState.Empty => "Only save an empty file if you meant to erase all content.",
            SftpSaveState.Failed => "Check the connection, free disk space and write permissions, then try again.",
            SftpSaveState.Cancelled => "Choose Retry to resume Auto Save.",
            SftpSaveState.Conflict => "Compare the local copy with the server file before uploading it manually.",
            _ when openFailed => "No app opened. Edit the file in the working folder to sync changes.",
            _ => "Save with Ctrl+S in the local app. Close the file there before finishing."
        });
        bool cancellable = sync.Busy && phase is (SftpSaveState.Reading or SftpSaveState.Uploading or SftpSaveState.Verifying);
        retry.Visible = cancellable || phase is SftpSaveState.Offline or SftpSaveState.Failed or SftpSaveState.Cancelled or SftpSaveState.Empty;
        retry.AccessibleName = retry.Text = text.T(cancellable ? "Cancel transfer" : phase == SftpSaveState.Offline ? "Reconnect"
            : phase == SftpSaveState.Empty ? "Save empty file" : "Retry");
        retry.Enabled = cancellable || !sync.Busy && !finishing;
        finish.Enabled = !sync.Busy && !opening && !finishing;
        finish.AccessibleName = finish.Text = text.T(problem ? "Keep copy and stop" : "Finish editing");
    }

    private async Task FinishAsync()
    {
        if (Sync is not { State: SftpSaveState.Watching or SftpSaveState.Saved } sync) { Close(); return; }
        // Pause notifications while checking the disk copy. A user can save and
        // finish before debounce fires. Never remove an unconfirmed version.
        finishing = true;
        finish.Enabled = false;
        status.Text = text.T("Checking local changes…");
        sync.Pause();
        try
        {
            if (!await sync.CanRemoveAsync(cancel.Token))
            {
                await sync.RetryAsync(this, text);
                if (IsDisposed || !await sync.CanRemoveAsync(cancel.Token)) return;
            }
            finished = true;
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested) { return; }
        finally
        {
            finishing = false;
            if (!finished && !IsDisposed) { sync.Resume(); Render(); }
        }
        Close();
    }

    private void OpenFolder()
    {
        var copy = Sync!.Copy;
        try { using var folder = Process.Start(new ProcessStartInfo(copy.Folder) { UseShellExecute = true }); }
        catch (Exception ex) when (ex is IOException or Win32Exception or UnauthorizedAccessException or InvalidOperationException)
        { MessageBox.Show(this, copy.Folder, text.T("Open working folder")); }
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (e.CloseReason is CloseReason.WindowsShutDown or CloseReason.TaskManagerClosing)
        { base.OnFormClosing(e); return; }
        if (opening || stopping || finishing || Sync is { Busy: true }) { e.Cancel = true; return; }
        if (Sync is { } sync)
        {
            stopping = true;
            try
            {
                var copy = sync.Copy;
                // X must not silently discard an editor's backing file: VS Code can
                // keep a live document without holding any OS file handle.
                if (!finished)
                {
                    sync.Pause();
                    if (!SftpFileDialog.StopSync(this, text, location, copy.Path))
                    { e.Cancel = true; sync.Resume(); return; }
                }
                else
                {
                    sync.Dispose();
                    if (!copy.Remove()) MessageBox.Show(this, text.T("Working copy: {0}", copy.Path), Text);
                }
            }
            finally { stopping = false; }
        }
        base.OnFormClosing(e);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            Sync?.Dispose();
            if (!cancel.IsCancellationRequested) cancel.Cancel();
            cancel.Dispose();
            heading.Dispose();
            tips.Dispose();
        }
        base.Dispose(disposing);
    }
}
