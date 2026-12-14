namespace QuadExplorer;

internal sealed class ExtractDialog : Form
{
    private readonly TextBox folder = new() { AccessibleName = "Extraction folder", Anchor = AnchorStyles.Left | AnchorStyles.Right };
    private readonly CheckBox showFiles = new() { AccessibleName = "Show extracted files", AutoSize = true, Checked = true };

    internal string Destination { get; private set; } = "";
    internal bool ShowFiles => showFiles.Checked;

    private static string ValidDestination(string input, string archive)
    {
        string path = input.Trim().Trim('"');
        if (!Path.IsPathFullyQualified(path) || path.IndexOfAny(Path.GetInvalidPathChars()) >= 0
            || path.AsSpan(Path.GetPathRoot(path)!.Length).ContainsAny("*?:")) return "";
        try
        {
            path = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
            return path.Equals(archive, StringComparison.OrdinalIgnoreCase) ? "" : path;
        }
        catch (Exception error) when (error is ArgumentException or IOException or NotSupportedException) { return ""; }
    }

    internal ExtractDialog(string archive, UiText text)
    {
        Text = text.T("Extract all");
        AccessibleName = "Extract all";
        ShowInTaskbar = MinimizeBox = MaximizeBox = false;
        StartPosition = FormStartPosition.CenterParent;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        AutoScaleMode = AutoScaleMode.Dpi;
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        Padding = new Padding(14);

        var layout = new TableLayoutPanel { AutoSize = true, Dock = DockStyle.Fill, ColumnCount = 2 };
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 406));
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        var label = new Label
        {
            Text = text.T("Extract {0} to", Path.GetFileName(archive)), UseMnemonic = false, AutoEllipsis = true,
            Dock = DockStyle.Fill, Height = 24, TextAlign = ContentAlignment.MiddleLeft
        };
        var browse = Theme.Button(text.T("Browse..."), "Browse", () =>
        {
            using var picker = new FolderBrowserDialog { Description = text.T("Choose folder"), UseDescriptionForTitle = true };
            picker.InitialDirectory = Directory.Exists(Destination) ? Destination : Path.GetDirectoryName(archive)!;
            if (picker.ShowDialog(this) == DialogResult.OK) folder.Text = picker.SelectedPath;
        }, 102);
        showFiles.Text = text.T("Show extracted files when complete");
        showFiles.Margin = new Padding(3, 10, 3, 18);
        var buttons = new FlowLayoutPanel { FlowDirection = FlowDirection.RightToLeft, AutoSize = true, Dock = DockStyle.Fill, Margin = Padding.Empty };
        var extract = Theme.Button(text.T("Extract"), "Extract", () => DialogResult = DialogResult.OK, 102);
        var cancel = Theme.Button(text.T("Cancel"), "Cancel", () => DialogResult = DialogResult.Cancel, 102);
        extract.Dock = cancel.Dock = DockStyle.None;
        buttons.Controls.Add(cancel);
        buttons.Controls.Add(extract);
        layout.Controls.Add(label, 0, 0);
        layout.SetColumnSpan(label, 2);
        layout.Controls.Add(folder, 0, 1);
        layout.Controls.Add(browse, 1, 1);
        layout.Controls.Add(showFiles, 0, 2);
        layout.SetColumnSpan(showFiles, 2);
        layout.Controls.Add(buttons, 0, 3);
        layout.SetColumnSpan(buttons, 2);
        Controls.Add(layout);
        AcceptButton = extract;
        CancelButton = cancel;
        folder.TextChanged += (_, _) =>
        {
            Destination = ValidDestination(folder.Text, archive);
            extract.Enabled = Destination.Length > 0;
        };
        folder.Text = ArchiveFile.DefaultDestination(archive);
        Theme.Apply(this);
        ActiveControl = folder;
        int nameLength = Path.GetFileName(folder.Text).Length;
        folder.Select(folder.Text.Length - nameLength, nameLength);
    }
}
