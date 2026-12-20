namespace QuadExplorer;

// One native prompt layout keeps the server and full parent path in the same
// place for naming and deletion. Only the naming dialog accepts Enter by default.
internal sealed class SftpFileDialog : Form
{
    private const int ContentWidth = 394;
    private readonly ToolTip tips = new();
    private readonly Font headingFont, emphasisFont;
    private readonly TableLayoutPanel root;
    private readonly Button confirmButton, cancelButton;

    private SftpFileDialog(IWin32Window owner, UiText text, SftpPath location, string title, string heading,
        string caption, IReadOnlyList<SftpEntry>? items = null, string? detail = null, bool permanent = false)
    {
        SuspendLayout();
        if (owner is Control control) Font = control.Font;
        Name = items == null ? "ServerNameDialog" : "ServerDeleteDialog";
        AccessibleName = Text = title;
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(ContentWidth + 36, 1);
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        StartPosition = FormStartPosition.CenterParent;
        ShowInTaskbar = MinimizeBox = MaximizeBox = false;
        BackColor = Theme.Canvas;
        headingFont = new Font(Theme.TitleFace, Font.Size + 1.5f);
        emphasisFont = new Font(Theme.TitleFace, Font.Size);
        root = Stack(new Padding(18, 18, 18, 16), Theme.Canvas);
        root.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, ContentWidth));
        root.Controls.Add(Line(heading, headingFont, Theme.Text, ContentWidth));
        if (detail != null) root.Controls.Add(Line(detail, Font, permanent ? Theme.ErrorText : Theme.Muted, ContentWidth));
        var server = Line(text.T("Server · {0}", location.Alias), emphasisFont, Theme.Text, ContentWidth - 24, 2);
        var path = Line(location.Path, Font, Theme.Muted, ContentWidth - 24, 3);
        if (items == null)
        {
            server.Margin = new Padding(0, 10, 0, 2);
            path.Margin = new Padding(0, 0, 0, 16);
            root.Controls.Add(server);
            root.Controls.Add(path);
        }
        else
        {
            var card = Stack(new Padding(12, 9, 12, 6), Theme.Surface);
            card.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            card.Margin = new Padding(0, 9, 0, 14);
            card.Controls.Add(server);
            card.Controls.Add(path);
            card.Controls.Add(new Panel { Height = 1, Dock = DockStyle.Top, Margin = new Padding(0, 5, 0, 9), BackColor = Theme.Border });
            if (items.Count > 1 && items.Any(entry => entry.IsDirectory))
                card.Controls.Add(Line(text.T("{0} items (includes folders)", items.Count), Font, Theme.Muted, ContentWidth - 24));
            foreach (var entry in items.Take(4))
            {
                string name = SftpFileOps.DisplayName(location.Path, entry) + (entry.IsDirectory ? "/" : "");
                card.Controls.Add(Line(name, emphasisFont, Theme.Text, ContentWidth - 24, items.Count == 1 ? 4 : 2));
            }
            if (items.Count > 4) card.Controls.Add(Line(text.T("And {0} more", items.Count - 4), Font, Theme.Muted, ContentWidth - 24));
            if (items.Count == 1) card.Controls.Add(Line(items[0].IsDirectory ? text.T("Folder") : ExplorerPane.FormatSize(items[0].Size),
                Font, Theme.Muted, ContentWidth - 24));
            root.Controls.Add(card);
        }
        confirmButton = ActionButton("ServerConfirm", caption, DialogResult.OK);
        if (permanent) confirmButton.ForeColor = Theme.ErrorText;
        cancelButton = ActionButton("ServerCancel", text.T("Cancel"), DialogResult.Cancel);
        cancelButton.Margin = new Padding(8, 0, 0, 0);
        CancelButton = cancelButton;
    }

    private static TableLayoutPanel Stack(Padding padding, Color color) => new()
    {
        AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Dock = DockStyle.Fill,
        ColumnCount = 1, Margin = Padding.Empty, Padding = padding, BackColor = color
    };

    private WrapLabel Line(string label, Font font, Color color, int width, int lines = 0)
    {
        var result = new WrapLabel(lines)
        {
            Text = label, AccessibleName = label, Font = font, ForeColor = color, BackColor = Color.Transparent,
            MaximumSize = new Size(width, 0), Margin = new Padding(0, 0, 0, 4)
        };
        if (lines > 0) tips.SetToolTip(result, label);
        return result;
    }

    private Button ActionButton(string name, string caption, DialogResult result)
    {
        var button = Theme.Button(caption, caption, () => DialogResult = result, 92);
        button.Name = name;
        button.Dock = DockStyle.None;
        button.AutoSize = true;
        button.AutoSizeMode = AutoSizeMode.GrowAndShrink;
        button.Padding = new Padding(14, 3, 14, 3);
        button.MinimumSize = new Size(88, 30);
        button.Margin = Padding.Empty;
        button.UseMnemonic = false;
        button.DialogResult = result;
        return button;
    }

    private bool ShowPrompt(IWin32Window owner, Control initialFocus)
    {
        var actions = new FlowLayoutPanel
        {
            AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Dock = DockStyle.Fill,
            FlowDirection = FlowDirection.RightToLeft, WrapContents = false, Margin = Padding.Empty, BackColor = Theme.Canvas
        };
        actions.Controls.Add(cancelButton);
        actions.Controls.Add(confirmButton);
        root.Controls.Add(actions);
        Controls.Add(root);
        Theme.Apply(this);
        ResumeLayout(true);
        ActiveControl = initialFocus;
        return ShowDialog(owner) == DialogResult.OK;
    }

    internal static string? AskName(IWin32Window owner, UiText text, SftpPath location, string? original, bool folder)
    {
        bool renaming = original != null;
        string heading = text.T(renaming ? (folder ? "Rename folder" : "Rename file") : "New folder");
        using var dialog = new SftpFileDialog(owner, text, location, text.T(renaming ? "Rename" : "New folder"),
            heading, text.T(renaming ? "Rename" : "Create"));
        string caption = text.T(renaming ? "New name" : "Folder name");
        dialog.root.Controls.Add(dialog.Line(caption, dialog.Font, Theme.Text, ContentWidth));
        var input = new TextBox
        {
            Name = "ServerNameInput", AccessibleName = caption, Dock = DockStyle.Fill, TabIndex = 0,
            BackColor = Theme.Surface, ForeColor = Theme.Text, Margin = Padding.Empty, Text = original ?? ""
        };
        dialog.root.Controls.Add(input);
        var feedback = dialog.Line("", dialog.Font, Theme.Muted, ContentWidth, 2);
        feedback.Margin = new Padding(0, 6, 0, 12);
        feedback.MinimumSize = new Size(0, 18);
        dialog.root.Controls.Add(feedback);
        void ValidateInput(bool edited)
        {
            var (valid, message, error) = ValidateName(input.Text, original, edited, text);
            dialog.confirmButton.Enabled = valid;
            feedback.ForeColor = error ? Theme.ErrorText : Theme.Muted;
            feedback.AccessibleName = feedback.Text = message;
        }
        input.TextChanged += (_, _) => ValidateInput(true);
        dialog.AcceptButton = dialog.confirmButton;
        input.Select(0, InitialSelectionLength(input.Text, folder));
        ValidateInput(false);
        return dialog.ShowPrompt(owner, input) ? input.Text : null;
    }

    internal static bool StopSync(IWin32Window owner, UiText text, SftpPath location, string localPath)
    {
        using var dialog = new SftpFileDialog(owner, text, location, text.T("Server Auto Save"),
            text.T("Stop Auto Save and keep the local file?"), text.T("Keep copy and stop"),
            detail: text.T("Changes will stay on this PC. They won’t be sent to the server.") + "\n" + text.T("Working copy: {0}", localPath))
        {
            Name = "ServerStopSyncDialog"
        };
        return dialog.ShowPrompt(owner, dialog.cancelButton);
    }
    internal static bool DiscardEdits(IWin32Window owner, UiText text, SftpPath location)
    {
        using var dialog = new SftpFileDialog(owner, text, location, text.T("Unsaved changes"),
            text.T("Close without saving to the server?"), text.T("Discard changes"), permanent: true)
        {
            Name = "ServerDiscardDialog"
        };
        return dialog.ShowPrompt(owner, dialog.cancelButton);
    }

    internal static bool Confirm(IWin32Window owner, UiText text, SftpPath location, IReadOnlyList<SftpEntry> items, bool permanent)
    {
        string actionCaption = text.T(permanent ? "Delete permanently" : "Move to trash");
        string heading = permanent
            ? (items.Count == 1 ? text.T("Delete this item permanently?") : text.T("Delete {0} items permanently?", items.Count))
            : (items.Count == 1 ? text.T("Move this item to server trash?") : text.T("Move {0} items to server trash?", items.Count));
        string detail = permanent
            ? text.T(items.Count == 1
                ? "This cannot be undone. This item and all of its contents will be deleted immediately."
                : "This cannot be undone. Selected items and all of their contents will be deleted immediately.")
            : text.T("Moves into a .foldersplitter-trash folder in this directory. Press Ctrl+Z from this folder to restore.");
        using var dialog = new SftpFileDialog(owner, text, location, actionCaption, heading, actionCaption, items, detail, permanent);
        return dialog.ShowPrompt(owner, dialog.cancelButton);
    }

    private static int InitialSelectionLength(string name, bool folder)
    {
        if (folder || name.Length == 0) return name.Length;
        int dot = name.LastIndexOf('.');
        return dot > 0 && dot < name.Length - 1 ? dot : name.Length;
    }

    private static (bool Valid, string Message, bool IsError) ValidateName(string candidate, string? original, bool edited, UiText text)
    {
        if (string.IsNullOrWhiteSpace(candidate))
        {
            bool showError = edited || candidate.Length > 0;
            string key = showError || original is not null ? "Enter a name." : "Enter a folder name.";
            return (false, text.T(key), showError);
        }
        if (!SftpPath.ValidName(candidate) || candidate.Contains('\\'))
            return (false, text.T("Names cannot be '.' or '..', or contain '/' or control characters."), true);
        if (string.Equals(candidate, SftpFileOps.TrashName, StringComparison.OrdinalIgnoreCase))
            return (false, text.T("'{0}' is reserved for Folder Splitter's server trash.", SftpFileOps.TrashName), true);
        if (original is not null && string.Equals(candidate, original, StringComparison.Ordinal))
            return (false, text.T("Enter a different name."), false);
        return (true, "", false);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            tips.Dispose();
            headingFont.Dispose();
            emphasisFont.Dispose();
        }
        base.Dispose(disposing);
    }

    // Breaks long unbroken POSIX paths and filenames across lines without interpreting '&' as a mnemonic.
    private sealed class WrapLabel : Label
    {
        private const TextFormatFlags Flags = TextFormatFlags.Left | TextFormatFlags.Top
            | TextFormatFlags.WordBreak | TextFormatFlags.TextBoxControl
            | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding;

        private readonly int maxLines;

        internal WrapLabel(int maxLines = 0)
        {
            this.maxLines = maxLines;
            AutoSize = true;
            UseMnemonic = false;
        }

        public override Size GetPreferredSize(Size proposedSize)
        {
            if (string.IsNullOrEmpty(Text))
                return new Size(0, MinimumSize.Height);

            int limit = MaximumSize.Width > 0 ? MaximumSize.Width : int.MaxValue;
            if (proposedSize.Width > 0 && proposedSize.Width < limit)
                limit = proposedSize.Width;

            int contentWidth = limit == int.MaxValue ? int.MaxValue : Math.Max(1, limit - Padding.Horizontal);
            Size measured = TextRenderer.MeasureText(Text, Font, new Size(contentWidth, int.MaxValue), Flags);
            int height = measured.Height;
            if (maxLines > 0)
            {
                int sampleLength = Math.Min(Text.Length, 64);
                if (sampleLength < Text.Length && char.IsHighSurrogate(Text[sampleLength - 1]))
                    sampleLength--;
                string sample = sampleLength == Text.Length ? Text : Text[..sampleLength];
                int lineHeight = TextRenderer.MeasureText(sample, Font, Size.Empty,
                    TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding).Height;
                height = Math.Min(height, lineHeight * maxLines);
            }
            int width = limit == int.MaxValue ? measured.Width : Math.Min(measured.Width, contentWidth);
            return new Size(width + Padding.Horizontal, Math.Max(MinimumSize.Height, height + Padding.Vertical));
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            if (string.IsNullOrEmpty(Text)) return;
            var bounds = new Rectangle(Padding.Left, Padding.Top,
                Math.Max(0, ClientSize.Width - Padding.Horizontal),
                Math.Max(0, ClientSize.Height - Padding.Vertical));
            if (bounds.Width <= 0 || bounds.Height <= 0) return;
            TextRenderer.DrawText(e.Graphics, Text, Font, bounds, ForeColor, Flags | TextFormatFlags.PreserveGraphicsClipping);
        }
    }
}
