namespace QuadExplorer;

// An owned, non-modal popup: each check is applied to the list behind it.
internal sealed class ExtensionPicker : Form
{
    private static readonly ExtensionPreset[] BuiltIns =
    [
        new("Papers and documents", ["pdf", "doc", "docx", "hwp", "hwpx"]),
        new("Presentations", ["ppt", "pptx", "pdf"]),
        new("Data files", ["csv", "xlsx", "xls", "parquet", "json"]),
        new("Source code", ["py", "r", "ipynb", "m", "cpp"]),
        new("Images", ["png", "jpg", "jpeg", "svg", "tiff"]),
        new("Archives", ["zip", "7z", "rar", "tar", "gz"])
    ];

    private sealed record Choice(string Suffix, string Label, int Count)
    {
        public override string ToString() => $"{Label}   ({Count:N0})";
    }

    private readonly UiText text;
    private readonly FolderSplitterApplicationContext app;
    private readonly Action<string> apply;
    private readonly CheckedListBox choices = new() { Name = "ExtensionChoices", CheckOnClick = true,
        IntegralHeight = false, Dock = DockStyle.Fill, BorderStyle = BorderStyle.None, HorizontalScrollbar = true };
    private readonly ComboBox presets = new() { Name = "ExtensionPresets", DropDownStyle = ComboBoxStyle.DropDownList, Dock = DockStyle.Fill };
    private readonly TextBox custom = new() { Name = "ExtensionPresetName", Dock = DockStyle.Fill, MaxLength = SessionStore.ExtensionPresetNameLimit };
    private readonly TextBox search = new() { Name = "ExtensionSearch", Dock = DockStyle.Fill };
    private readonly RadioButton include = new() { Name = "ExtensionInclude", AutoSize = true };
    private readonly RadioButton exclude = new() { Name = "ExtensionExclude", AutoSize = true };
    private readonly Label summary = new() { AutoEllipsis = true, Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft, UseMnemonic = false };
    private readonly Button reset, save, delete, namePreset, done;
    private readonly Panel naming;
    private readonly Font heading;
    private readonly HashSet<string> only, except;
    private readonly string nameText;
    private readonly CancellationTokenSource lifetime = new();
    private ExtensionInventory? inventory;
    private Choice[] rows = [];
    private bool filling, confirming;
    private HashSet<string> Current => exclude.Checked ? except : only;
    private HashSet<string> Other => exclude.Checked ? only : except;

    internal ExtensionPicker(MainForm owner, UiText text, FolderFilter query, Action<string> apply)
    {
        app = owner.ApplicationContext;
        this.text = text;
        this.apply = apply;
        nameText = query.NameText;
        only = new(query.Includes, StringComparer.OrdinalIgnoreCase);
        except = new(query.Excludes, StringComparer.OrdinalIgnoreCase);
        Name = "ExtensionPicker";
        Text = AccessibleName = text.T("Filter by extension");
        ShowInTaskbar = false;
        FormBorderStyle = FormBorderStyle.None;
        StartPosition = FormStartPosition.Manual;
        AutoScaleMode = AutoScaleMode.None;
        Font = owner.Font;
        int Px(int value) => (int)Math.Round(value * owner.DeviceDpi / 96d);
        int line = Math.Max(Px(32), Font.Height + Px(13));
        Padding = new Padding(1);
        var layout = new TableLayoutPanel
        {
            ColumnCount = 2, RowCount = 7, Padding = new Padding(Px(12)), Dock = DockStyle.Fill, BackColor = Theme.Surface
        };
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        for (int i = 0; i < layout.RowCount; i++)
            layout.RowStyles.Add(i == 3 ? new RowStyle(SizeType.Percent, 100) : new RowStyle(SizeType.Absolute, line));
        void Span(Control control, int row)
        {
            layout.Controls.Add(control, 0, row);
            layout.SetColumnSpan(control, 2);
        }
        Button Button(string id, string key, Action click, bool quiet = false)
        {
            string label = text.T(key);
            var result = Theme.Button(label, label, click, Math.Max(Px(66), TextRenderer.MeasureText(label, Font).Width + Px(16)), quiet);
            result.Name = id;
            return result;
        }
        Panel Field(TextBox box, string key)
        {
            var panel = new TableLayoutPanel { ColumnCount = 2, Dock = DockStyle.Fill, Margin = Padding.Empty };
            panel.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            panel.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            box.AccessibleName = text.T(key);
            box.BorderStyle = BorderStyle.None;
            box.Dock = DockStyle.None;
            box.Anchor = AnchorStyles.Left | AnchorStyles.Right;
            box.Margin = new Padding(Px(10), 0, Px(9), 0);
            panel.Controls.Add(new Label { Text = box.AccessibleName, Anchor = AnchorStyles.Left, AutoSize = true }, 0, 0);
            panel.Controls.Add(box, 1, 0);
            panel.Paint += (_, e) => Theme.PaintField(e.Graphics, Rectangle.Inflate(box.Bounds, Px(6), Px(4)), box.Focused, DeviceDpi);
            box.GotFocus += (_, _) => panel.Invalidate();
            box.LostFocus += (_, _) => panel.Invalidate();
            return panel;
        }
        reset = Button("ExtensionReset", "Clear extensions", ResetExtensions, quiet: true);
        reset.ForeColor = Theme.Accent;
        heading = new Font(Theme.TitleFace, Font.SizeInPoints + 1);
        layout.Controls.Add(new Label { AutoEllipsis = true, UseMnemonic = false, Dock = DockStyle.Fill,
            Text = Text, Font = heading, TextAlign = ContentAlignment.MiddleLeft }, 0, 0);
        layout.Controls.Add(reset, 1, 0);
        var modes = new TableLayoutPanel { ColumnCount = 2, Dock = DockStyle.Fill, Margin = new Padding(2, 1, 2, 2) };
        modes.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
        modes.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
        exclude.Checked = only.Count == 0 && except.Count > 0;
        include.Checked = !exclude.Checked;
        foreach (var mode in new[] { include, exclude })
        {
            mode.Appearance = Appearance.Button;
            mode.FlatStyle = FlatStyle.Flat;
            mode.AutoSize = false;
            mode.Dock = DockStyle.Fill;
            mode.TextAlign = ContentAlignment.MiddleCenter;
            mode.Margin = Padding.Empty;
            mode.FlatAppearance.BorderSize = 0;
            mode.FlatAppearance.CheckedBackColor = Theme.Selected;
            mode.FlatAppearance.MouseOverBackColor = Theme.Hover;
            mode.FlatAppearance.MouseDownBackColor = Theme.Selected;
            mode.BackColor = Theme.Canvas;
            modes.Controls.Add(mode);
        }
        Span(modes, 1);
        Span(Field(search, "Find an extension"), 2);
        choices.AccessibleName = Text;
        choices.Margin = new Padding(Px(4), Px(6), 3, 3);
        Span(choices, 3);
        summary.ForeColor = Theme.Muted;
        summary.Text = text.T("Loading...");
        Span(summary, 4);
        presets.AccessibleName = text.T("Choose a preset");
        Theme.ThemeComboBox(presets);
        presets.ItemHeight = Font.Height + Px(4);
        layout.Controls.Add(presets, 0, 5);
        delete = Button("DeleteExtensionPreset", "Delete", RemovePreset, quiet: true);
        layout.Controls.Add(delete, 1, 5);
        save = Button("SaveExtensionPreset", "Save", SavePreset);
        naming = Field(custom, "Preset name");
        var footer = new Panel { Dock = DockStyle.Fill, Margin = Padding.Empty };
        namePreset = Button("NameExtensionPreset", "Save as preset...", () => EditName(true), quiet: true);
        done = Button("ExtensionDone", "Close", Close);
        namePreset.Dock = DockStyle.Left;
        save.Dock = done.Dock = DockStyle.Right;
        footer.Controls.AddRange([naming, namePreset, save, done]);
        Span(footer, 6);
        EditName(false);
        Controls.Add(layout);
        Theme.Apply(this);
        BackColor = Theme.Border;
        choices.BackColor = Theme.ListBack;
        choices.ForeColor = Theme.Text;
        ClientSize = new Size(Math.Max(Px(340), Font.Height * 19), line * 6 + Math.Max(Px(180), Font.Height * 9) + Px(26));
        Shown += (_, _) => Theme.RoundPopup(this);
        presets.DropDownWidth = Math.Min(Px(520), Screen.FromControl(owner).WorkingArea.Width);
        PopulatePresets();
        presets.SelectedIndexChanged += (_, _) => ChoosePreset();
        search.TextChanged += (_, _) => FillChoices();
        search.KeyDown += (_, e) =>
        {
            if (e.KeyCode is not (Keys.Down or Keys.Enter) || choices.Items.Count == 0) return;
            e.SuppressKeyPress = true;
            if (e.KeyCode == Keys.Enter && choices.Items.Count == 1) choices.SetItemChecked(0, !choices.GetItemChecked(0));
            else { choices.Focus(); choices.SelectedIndex = 0; }
        };
        custom.TextChanged += (_, _) => UpdateActions();
        exclude.CheckedChanged += (_, _) => { presets.SelectedIndex = 0; FillChoices(); UpdateActions(); };
        choices.ItemCheck += CheckChoice;
        UpdateActions();
    }

    internal async void Open(MainForm owner, Rectangle anchor, Func<CancellationToken, Task<ExtensionInventory>> readInventory)
    {
        var area = Screen.FromRectangle(anchor).WorkingArea;
        Width = Math.Min(Width, area.Width);
        Height = Math.Min(Height, area.Height);
        Height -= choices.Height % choices.ItemHeight;
        int y = anchor.Bottom + Height <= area.Bottom ? anchor.Bottom : anchor.Top - Height;
        // Prefer opening outward, leaving the filtered file names in view.
        int x = anchor.Left + Width <= area.Right ? anchor.Left : anchor.Right - Width;
        Location = new Point(Math.Clamp(x, area.Left, area.Right - Width), Math.Clamp(y, area.Top, area.Bottom - Height));
        Show(owner);
        search.Focus();
        var token = lifetime.Token;
        try
        {
            var result = await readInventory(token);
            if (token.IsCancellationRequested) return;
            SetInventory(result);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
        {
            if (token.IsCancellationRequested) return;
            summary.Text = text.T("Cannot list the extensions in this folder.");
            summary.ForeColor = Theme.ErrorText;
            RebuildRows();
        }
    }

    internal void SetInventory(ExtensionInventory value)
    {
        if (ReferenceEquals(inventory, value)) return;
        inventory = value;
        RebuildRows();
    }

    private void RebuildRows()
    {
        // Also show active choices that are absent here, so a zero-result preset
        // can always be edited or cleared. Counts never reflect the query itself.
        IEnumerable<string> suffixes = inventory?.Counts.Keys ?? [];
        rows = suffixes.Concat(only).Concat(except).Distinct(StringComparer.OrdinalIgnoreCase)
            .Select(s => new Choice(s, s.Length == 0 ? text.T("No extension") : s.ToUpperInvariant(), inventory?.Counts.GetValueOrDefault(s) ?? 0))
            .OrderByDescending(row => row.Count).ThenBy(row => row.Label, StringComparer.CurrentCultureIgnoreCase).ToArray();
        FillChoices();
    }

    private void FillChoices()
    {
        string term = search.Text.Trim().TrimStart('.');
        filling = true;
        choices.BeginUpdate();
        try
        {
            choices.Items.Clear();
            foreach (Choice row in rows)
                if (term.Length == 0 || row.Label.Contains(term, StringComparison.OrdinalIgnoreCase))
                    choices.Items.Add(row, Current.Contains(row.Suffix));
        }
        finally { choices.EndUpdate(); filling = false; }
        if (inventory != null)
        {
            summary.ForeColor = Theme.Muted;
            summary.Text = choices.Items.Count == 0 && term.Length > 0 ? text.T("No matching extensions.")
                : text.T("{0} files · {1} extensions", inventory.Total.ToString("N0"), inventory.Counts.Count.ToString("N0"));
        }
    }

    private void CheckChoice(object? sender, ItemCheckEventArgs e)
    {
        if (filling) return;
        var row = (Choice)choices.Items[e.Index];
        if (e.NewValue == CheckState.Checked)
        {
            Other.Remove(row.Suffix);
            Current.Add(row.Suffix);
        }
        else Current.Remove(row.Suffix);
        presets.SelectedIndex = 0;
        Publish();
    }

    private void Publish()
    {
        UpdateActions();
        apply(FolderFilter.Format(nameText, only, except));
    }

    private void ResetExtensions()
    {
        only.Clear();
        except.Clear();
        presets.SelectedIndex = 0;
        search.Clear();
        include.Checked = true;
        RebuildRows();
        Publish();
    }

    private void EditName(bool editing)
    {
        naming.Visible = save.Visible = editing;
        namePreset.Visible = done.Visible = !editing;
        AcceptButton = editing ? save : null;
        if (editing) { custom.Focus(); custom.SelectAll(); }
        else if (Visible) search.Focus();
    }

    private void UpdateActions()
    {
        include.Text = text.T("Include ({0})", only.Count);
        exclude.Text = text.T("Exclude ({0})", except.Count);
        include.ForeColor = include.Checked ? Theme.Accent : Theme.Text;
        exclude.ForeColor = exclude.Checked ? Theme.Accent : Theme.Text;
        reset.Enabled = only.Count + except.Count > 0;
        namePreset.Enabled = Current.Count is > 0 and <= SessionStore.ExtensionPresetExtensionLimit;
        save.Enabled = namePreset.Enabled && custom.Text.Trim().Length > 0;
        if (!namePreset.Enabled && naming.Visible) EditName(false);
        bool saved = presets.SelectedIndex > BuiltIns.Length;
        delete.Visible = saved;
        ((TableLayoutPanel)presets.Parent!).SetColumnSpan(presets, saved ? 1 : 2);
    }

    private void PopulatePresets()
    {
        presets.Items.Clear();
        presets.Items.Add(text.T("Choose a preset"));
        foreach (var preset in BuiltIns) presets.Items.Add(text.T(preset.Name) + "   ·   " + string.Join(", ", preset.Extensions));
        foreach (var preset in app.State.ExtensionPresets) presets.Items.Add(preset.Name);
        presets.SelectedIndex = 0;
    }

    private void ChoosePreset()
    {
        int index = presets.SelectedIndex - 1;
        if (index < 0) return;
        var preset = index < BuiltIns.Length ? BuiltIns[index] : app.State.ExtensionPresets[index - BuiltIns.Length];
        Current.Clear();
        Current.UnionWith(preset.Extensions);
        Other.ExceptWith(Current);
        custom.Text = index < BuiltIns.Length ? "" : preset.Name;
        search.Clear();
        RebuildRows();
        Publish();
    }

    private bool Confirm(string message)
    {
        confirming = true;
        try { return MessageBox.Show(this, message, Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question,
            MessageBoxDefaultButton.Button2) == DialogResult.Yes; }
        finally { confirming = false; }
    }

    private void SavePreset()
    {
        string name = custom.Text.Trim();
        if (app.State.ExtensionPresets.Any(p => p.Name.Equals(name, StringComparison.OrdinalIgnoreCase)) &&
            !Confirm(text.T("Replace the preset '{0}'?", name))) return;
        if (!app.SaveExtensionPreset(new(name, Current.ToArray())))
        {
            summary.Text = text.T("Could not save this preset. Check the name or preset limit ({0}).", SessionStore.ExtensionPresetLimit);
            summary.ForeColor = Theme.ErrorText;
            return;
        }
        PopulatePresets();
        presets.SelectedIndex = BuiltIns.Length + 1 + app.State.ExtensionPresets.FindIndex(p => p.Name.Equals(name, StringComparison.OrdinalIgnoreCase));
        summary.ForeColor = Theme.Muted;
        summary.Text = text.T("Preset saved.");
        EditName(false);
    }

    private void RemovePreset()
    {
        string name = (string)presets.SelectedItem!;
        if (!Confirm(text.T("Delete the preset '{0}'?", name))) return;
        app.DeleteExtensionPreset(name);
        PopulatePresets();
        custom.Clear();
        UpdateActions();
        summary.Text = text.T("Preset deleted.");
    }

    protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
    {
        if (keyData == Keys.Escape && !presets.DroppedDown)
        {
            if (naming.Visible) EditName(false);
            else Close();
            return true;
        }
        return base.ProcessCmdKey(ref msg, keyData);
    }

    protected override void OnDeactivate(EventArgs e)
    {
        base.OnDeactivate(e);
        if (!confirming && !Disposing && !IsDisposed && Visible) Close();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing && !lifetime.IsCancellationRequested) { lifetime.Cancel(); lifetime.Dispose(); heading.Dispose(); }
        base.Dispose(disposing);
    }
}
