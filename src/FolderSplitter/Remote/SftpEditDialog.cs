using System.Net.Sockets;
using Renci.SshNet.Common;

namespace QuadExplorer;

// The editor holds the exact opened bytes and the authenticated connection, never
// just an alias. A reconnect cannot silently redirect an outstanding save.
internal sealed class SftpEditDialog : Form
{
    private readonly UiText text;
    private readonly SftpSite site;
    private readonly string path, name;
    private readonly CancellationTokenSource cancel = new();
    private readonly ToolTip tips = new();
    private readonly Font titleFont, editorFont;
    private readonly Button save, local;
    private readonly Label state, notice, format;
    private readonly TextBox editor;
    private SftpEditText? document;
    private byte[]? original;
    private bool dirty, conflict, busy;
    internal bool Published { get; private set; }

    internal SftpEditDialog(MainForm owner, UiText text, SftpSite site, string path)
    {
        this.text = text;
        this.site = site;
        this.path = path;
        name = SftpPath.Leaf(path);
        SuspendLayout();
        Name = "ServerEditor";
        Font = owner.Font;
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        StartPosition = FormStartPosition.CenterParent;
        ShowInTaskbar = false;
        MinimizeBox = false;
        ClientSize = new Size(760, 476);
        MinimumSize = new Size(516, 318);
        BackColor = Theme.Canvas;
        titleFont = new Font(Theme.TitleFace, Font.Size + 1.5f);
        editorFont = new Font("Consolas", Math.Max(Font.Size, 10.5f));
        Text = name + " — " + text.T("Server · {0}", site.Profile.Alias);
        var layout = new TableLayoutPanel { Dock = DockStyle.Fill, RowCount = 4, ColumnCount = 1, BackColor = Theme.Canvas };
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        var header = new TableLayoutPanel
        {
            Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 2, AutoSize = true,
            Padding = new Padding(15, 10, 15, 10), Margin = Padding.Empty, BackColor = Theme.Canvas
        };
        header.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        header.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        var title = Caption(name, "ServerEditName", Theme.Text);
        title.Font = titleFont;
        title.AutoSize = false;
        title.AutoEllipsis = true;
        title.Dock = DockStyle.Fill;
        title.Height = 24;
        var address = Caption(text.T("Server · {0}", site.Profile.Alias) + "    " + SftpPath.Parent(path), "ServerEditLocation", Theme.Accent);
        address.AutoSize = false;
        address.AutoEllipsis = true;
        address.Height = 21;
        address.Dock = DockStyle.Fill;
        tips.SetToolTip(address, new SftpPath(site.Profile.Alias, path).ToString());
        tips.SetToolTip(title, name);
        save = Command("Save to server", "ServerEditSave", () => _ = SaveAsync());
        save.ForeColor = Theme.Accent;
        save.BackColor = Theme.Selected;
        save.Margin = new Padding(14, 0, 0, 0);
        save.Visible = false;
        tips.SetToolTip(save, text.T("Save to server") + " (Ctrl+S)");
        save.AccessibleDescription = "Ctrl+S";
        header.Controls.Add(title, 0, 0);
        header.Controls.Add(address, 0, 1);
        header.Controls.Add(save, 1, 0);
        header.SetRowSpan(save, 2);
        layout.Controls.Add(header, 0, 0);

        var paper = new Panel { Dock = DockStyle.Fill, BackColor = Theme.Surface, Padding = new Padding(16, 13, 8, 12), Margin = Padding.Empty };
        editor = new TextBox
        {
            Name = "ServerEditBody", AccessibleName = text.T("Server file"), Font = editorFont,
            BorderStyle = BorderStyle.None, Multiline = true, AcceptsReturn = true, AcceptsTab = true,
            ScrollBars = ScrollBars.Both, WordWrap = false, MaxLength = int.MaxValue,
            BackColor = Theme.Surface, ForeColor = Theme.Text, Dock = DockStyle.Fill, Visible = false
        };
        notice = Caption(text.T("Loading..."), "ServerEditNotice", Theme.Text);
        notice.AutoSize = false;
        notice.Dock = DockStyle.Fill;
        notice.TextAlign = ContentAlignment.MiddleCenter;
        notice.BackColor = Theme.Surface;
        paper.Controls.Add(editor);
        paper.Controls.Add(notice);
        layout.Controls.Add(paper, 0, 1);
        state = Caption("", "ServerEditState", Theme.Muted);
        state.Margin = new Padding(16, 7, 16, 0);
        state.MinimumSize = new Size(0, 18);
        state.Anchor = AnchorStyles.Left | AnchorStyles.Right;
        layout.Controls.Add(state, 0, 2);
        var footer = new TableLayoutPanel
        {
            AutoSize = true, Dock = DockStyle.Fill, ColumnCount = 2, Margin = Padding.Empty,
            BackColor = Theme.Canvas, Padding = new Padding(15, 6, 15, 9)
        };
        footer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        footer.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        format = Caption("", "ServerEditFormat", Theme.Muted);
        format.AutoSize = false;
        format.AutoEllipsis = true;
        format.Dock = DockStyle.Fill;
        format.Height = 24;
        local = Command("Save a local copy…", "ServerEditLocal", () => _ = LocalCopyAsync());
        local.Enabled = false;
        tips.SetToolTip(local, text.T("Save a local copy…") + " (Ctrl+Shift+S)");
        footer.Controls.Add(format, 0, 0);
        footer.Controls.Add(local, 1, 0);
        layout.Controls.Add(footer, 0, 3);
        Controls.Add(layout);
        Theme.Apply(this);
        ResumeLayout(true);
        Shown += async (_, _) => await LoadFileAsync();
    }

    private static Label Caption(string value, string id, Color color) => new()
    {
        Name = id, Text = value, UseMnemonic = false, AutoSize = true, Anchor = AnchorStyles.Left,
        Margin = Padding.Empty, TextAlign = ContentAlignment.MiddleLeft, BackColor = Theme.Canvas, ForeColor = color
    };

    private Button Command(string key, string id, Action action)
    {
        string caption = text.T(key);
        var button = Theme.Button(caption, caption, action);
        button.Name = id;
        button.Dock = DockStyle.None;
        button.Anchor = AnchorStyles.Right;
        button.AutoSize = true;
        button.AutoSizeMode = AutoSizeMode.GrowAndShrink;
        button.Padding = new Padding(12, 3, 12, 3);
        button.MinimumSize = new Size(96, 30);
        button.Margin = new Padding(8, 0, 0, 0);
        return button;
    }

    private void Status(string message, bool error = false)
    {
        state.ForeColor = error ? Theme.ErrorText : Theme.Muted;
        state.Text = message;
    }

    private void UpdateActions(bool workingNow)
    {
        busy = workingNow;
        editor.ReadOnly = busy;
        save.Enabled = !busy && !conflict && dirty;
        local.Enabled = !busy && original != null;
    }

    private static bool FileError(Exception ex) => ex is IOException or InvalidDataException or UnauthorizedAccessException or SshException
        or SocketException or OperationCanceledException or InvalidOperationException or TimeoutException or ArgumentException;

    private async Task LoadFileAsync()
    {
        UpdateActions(true);
        Status("");
        try
        {
            var data = await SftpEditStore.ReadAsync(site, path, cancel.Token);
            if (IsDisposed) return;
            original = data;
            document = SftpEditText.Decode(data);
            if (document != null)
            {
                editor.Text = document.Text;
                if (editor.Text != document.Text) throw new IOException();
                editor.Select(0, 0);
                editor.ClearUndo();
                editor.TextChanged += (_, _) =>
                {
                    if (dirty) return;
                    dirty = true;
                    Status(text.T("Unsaved changes"));
                    UpdateActions(false);
                };
                notice.Visible = false;
                save.Visible = true;
                editor.Visible = true;
                editor.Focus();
            }
            else
            {
                if (WindowState == FormWindowState.Normal)
                {
                    var size = new Size(Math.Max(MinimumSize.Width, LogicalToDeviceUnits(570)),
                                        Math.Max(MinimumSize.Height, LogicalToDeviceUnits(318)));
                    Bounds = new Rectangle(Left + (Width - size.Width) / 2, Top + (Height - size.Height) / 2, size.Width, size.Height);
                }
                notice.Text = text.T("This format cannot be edited here. Save a local copy to open it safely.");
            }
            UpdateFormat();
        }
        catch (Exception ex) when (FileError(ex))
        {
            if (!IsDisposed) notice.Text = text.T("Could not open the file. Check the server connection and read permissions.");
        }
        finally { if (!IsDisposed) UpdateActions(false); }
    }

    private void UpdateFormat() => format.Text = (document == null ? "" : document.Format + "   ·   ") + ExplorerPane.FormatSize(original!.Length);

    private byte[] Snapshot() => document == null || !dirty ? original! : document.Encode(editor.Text);

    private async Task SaveAsync()
    {
        if (!save.Enabled) return;
        UpdateActions(true);
        Status(text.T("Saving to server…"));
        try
        {
            var snapshot = Snapshot();
            if (snapshot.Length > SftpEditText.MaxBytes)
            {
                Status(text.T("Saved changes are too large for direct editing. Save a local copy."), true);
                return;
            }
            if (snapshot.AsSpan().SequenceEqual(original)) Status(text.T("No changes to save."));
            else
            {
                await SftpEditStore.SaveAsync(site, path, original!, snapshot, cancel.Token);
                original = snapshot;
                Published = true;
                if (document != null) document = SftpEditText.Decode(snapshot) ?? document;
                UpdateFormat();
                Status(text.T("Saved to {0} at {1}", site.Profile.Alias, DateTime.Now.ToString("T")));
            }
            dirty = false;
        }
        catch (SftpEditConflictException)
        {
            conflict = true;
            Status(text.T("The server file changed or was removed. Your edits are here. Save a local copy before reopening."), true);
        }
        catch (Exception ex) when (FileError(ex))
        {
            Status(text.T(site.IsConnected ? "Could not save to the server. Retry or save a local copy."
                : "Disconnected. Save a local copy before closing."), true);
        }
        finally
        {
            UpdateActions(false);
            if (editor.Visible) editor.Focus();
        }
    }

    private async Task LocalCopyAsync()
    {
        if (!local.Enabled) return;
        using var picker = new SaveFileDialog { FileName = SftpWorkingCopy.LocalName(name), Title = text.T("Save a local copy…"), RestoreDirectory = true };
        if (picker.ShowDialog(this) != DialogResult.OK) return;
        UpdateActions(true);
        try
        {
            var snapshot = Snapshot();
            await File.WriteAllBytesAsync(picker.FileName, snapshot);
            Status(text.T("Local copy saved. The server file is unchanged."));
        }
        catch (Exception ex) when (FileError(ex)) { Status(text.T("Local copy could not be saved. Choose another location."), true); }
        finally { UpdateActions(false); }
    }

    protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
    {
        if (keyData == (Keys.Control | Keys.S)) { save.PerformClick(); return true; }
        if (keyData == (Keys.Control | Keys.Shift | Keys.S)) { local.PerformClick(); return true; }
        if (keyData == (Keys.Control | Keys.A) && editor.Focused) { editor.SelectAll(); return true; }
        if (keyData == Keys.Escape || keyData == (Keys.Control | Keys.W)) { Close(); return true; }
        return base.ProcessCmdKey(ref msg, keyData);
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (busy && original != null) { e.Cancel = true; return; }
        if (dirty &&
            !SftpFileDialog.DiscardEdits(this, text, new SftpPath(site.Profile.Alias, path)))
        { e.Cancel = true; return; }
        cancel.Cancel();
        base.OnFormClosing(e);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            cancel.Dispose();
            tips.Dispose();
            titleFont.Dispose();
            editorFont.Dispose();
        }
        base.Dispose(disposing);
    }
}
