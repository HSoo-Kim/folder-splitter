using System.Globalization;
using System.Net;
using System.Text;

namespace QuadExplorer;

internal sealed class SftpProfileDialog : Form
{
    private const long MaxConfigBytes = 1L * 1024 * 1024;
    private const int BaseInputWidth = 340;
    private const int BasePortWidth = 88;
    private const int BaseSearchPathsHeight = 76;

    private readonly Control? ownerControl;
    private readonly UiText text;
    private readonly SftpProfile? current;
    private readonly HashSet<string> existingAliases;
    private readonly Panel scrollHost;
    private readonly TableLayoutPanel fieldsLayout;
    private readonly Panel footerDivider;
    private readonly TableLayoutPanel footer;
    private readonly TextBox aliasBox;
    private readonly TextBox hostBox;
    private readonly TextBox portBox;
    private readonly TextBox userBox;
    private readonly TextBox startPathBox;
    private readonly TextBox keyFileBox;
    private readonly CheckBox indexCheckBox;
    private readonly Label indexHintLabel;
    private readonly Label searchPathsLabel;
    private readonly TextBox searchPathsBox;
    private readonly Label searchPathsHintLabel;
    private readonly Label? pinNoteLabel;
    private readonly CheckBox? rotatePin;
    private readonly TextBox? newPin;
    private readonly Label passwordNoteLabel;
    private readonly CheckBox? forgetSecret;
    private readonly Label errorLabel;
    private readonly Button saveButton;
    private SftpProfile? result;
    private string? importStatusError;
    private bool layoutReady;
    private bool fitting;

    internal sealed record OpenSshHostEntry(string Alias, string Host, int Port, string User, string IdentityFile);

    internal static SftpProfile? Edit(IWin32Window owner, UiText text, SftpProfile? current, SftpWorkspace workspace)
    {
        ArgumentNullException.ThrowIfNull(owner);
        ArgumentNullException.ThrowIfNull(text);
        ArgumentNullException.ThrowIfNull(workspace);

        bool? saved = false;
        if (current != null) saved = workspace.Credentials.TryHasSaved(current, out bool present) ? present : null;
        using var dialog = new SftpProfileDialog(owner, text, current, workspace.Profiles, saved);
        if (dialog.ShowDialog(owner) != DialogResult.OK || dialog.result is not { } result) return null;
        // Changed identities are cleared by the workspace, after a key rotation has succeeded.
        if (dialog.forgetSecret?.Checked == true && current != null && workspace.Credentials.SameLogin(current, result)
            && !workspace.Credentials.TryDelete(current))
        {
            MessageBox.Show(owner, text.T("Could not remove the saved sign-in from Windows Credential Manager."),
                text.T("SFTP servers"), MessageBoxButtons.OK, MessageBoxIcon.Error);
            return null;
        }
        return result;
    }

    private SftpProfileDialog(IWin32Window owner, UiText text, SftpProfile? current, IReadOnlyList<SftpProfile> profiles, bool? saved)
    {
        ownerControl = owner as Control;
        this.text = text;
        this.current = current;
        existingAliases = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (SftpProfile profile in profiles)
        {
            if (current is not null && string.Equals(profile.Alias, current.Alias, StringComparison.OrdinalIgnoreCase))
                continue;
            existingAliases.Add(profile.Alias);
        }

        SuspendLayout();
        if (ownerControl is not null)
            Font = ownerControl.Font;

        bool editing = current is not null;
        Text = text.T(editing ? "Edit SFTP site" : "Add SFTP site");
        Name = "SftpProfileDialog";
        AccessibleName = Text;
        ShowInTaskbar = false;
        MinimizeBox = MaximizeBox = false;
        StartPosition = FormStartPosition.CenterParent;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;

        var rootLayout = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 1,
            RowCount = 4,
            Margin = Padding.Empty,
            Padding = Padding.Empty
        };
        rootLayout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        rootLayout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        rootLayout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        rootLayout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        rootLayout.RowStyles.Add(new RowStyle(SizeType.AutoSize));

        scrollHost = new Panel
        {
            Dock = DockStyle.Fill,
            AutoScroll = true,
            Margin = Padding.Empty,
            Padding = Padding.Empty
        };

        fieldsLayout = new TableLayoutPanel
        {
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Location = Point.Empty,
            ColumnCount = 3,
            Padding = new Padding(16, 16, 16, 6),
            Margin = Padding.Empty
        };
        fieldsLayout.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        fieldsLayout.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, BaseInputWidth));
        fieldsLayout.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        var layout = fieldsLayout;

        Label FieldLabel(string key) => new()
        {
            Text = text.T(key),
            AutoSize = true,
            Anchor = AnchorStyles.Left,
            Margin = new Padding(0, 6, 12, 6),
            UseMnemonic = false
        };

        int row = 0;

        // Alias (immutable after creation)
        aliasBox = new TextBox
        {
            Name = "SftpAlias",
            AccessibleName = text.T("Alias"),
            Anchor = AnchorStyles.Left | AnchorStyles.Right,
            Margin = new Padding(0, 3, 0, 3),
            MaxLength = 48,
            Text = current?.Alias ?? "",
            ReadOnly = editing,
            TabStop = !editing
        };
        layout.Controls.Add(FieldLabel("Alias"), 0, row);
        layout.Controls.Add(aliasBox, 1, row);
        layout.SetColumnSpan(aliasBox, 2);
        row++;

        // Host + Port on one compact row
        hostBox = new TextBox
        {
            Name = "SftpHost",
            AccessibleName = text.T("Host"),
            Anchor = AnchorStyles.Left | AnchorStyles.Right,
            Margin = new Padding(0, 3, 8, 3),
            MaxLength = 255,
            Text = current?.Host ?? ""
        };
        var portLabel = new Label
        {
            Text = text.T("Port"),
            AutoSize = true,
            Anchor = AnchorStyles.Left,
            Margin = new Padding(4, 6, 6, 6),
            UseMnemonic = false
        };
        portBox = new TextBox
        {
            Name = "SftpPort",
            AccessibleName = text.T("Port"),
            Width = BasePortWidth,
            Anchor = AnchorStyles.Left,
            Margin = new Padding(0, 3, 0, 3),
            MaxLength = 5,
            Text = (current?.Port ?? 22).ToString(CultureInfo.InvariantCulture)
        };
        var endpointRow = new TableLayoutPanel
        {
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Dock = DockStyle.Fill,
            ColumnCount = 3,
            Margin = Padding.Empty
        };
        endpointRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        endpointRow.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        endpointRow.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        endpointRow.Controls.Add(hostBox, 0, 0);
        endpointRow.Controls.Add(portLabel, 1, 0);
        endpointRow.Controls.Add(portBox, 2, 0);
        layout.Controls.Add(FieldLabel("Host"), 0, row);
        layout.Controls.Add(endpointRow, 1, row);
        layout.SetColumnSpan(endpointRow, 2);
        row++;

        // Username
        userBox = new TextBox
        {
            Name = "SftpUser",
            AccessibleName = text.T("Username"),
            Anchor = AnchorStyles.Left | AnchorStyles.Right,
            Margin = new Padding(0, 3, 0, 3),
            MaxLength = 128,
            Text = current?.User ?? ""
        };
        layout.Controls.Add(FieldLabel("Username"), 0, row);
        layout.Controls.Add(userBox, 1, row);
        layout.SetColumnSpan(userBox, 2);
        row++;

        // Start path
        startPathBox = new TextBox
        {
            Name = "SftpStartPath",
            AccessibleName = text.T("Start folder"),
            Anchor = AnchorStyles.Left | AnchorStyles.Right,
            Margin = new Padding(0, 3, 0, 3),
            MaxLength = 4096,
            Text = current is { StartPath: not "." } ? current.StartPath : ""
        };
        layout.Controls.Add(FieldLabel("Start folder"), 0, row);
        layout.Controls.Add(startPathBox, 1, row);
        layout.SetColumnSpan(startPathBox, 2);
        row++;

        // Optional private key file + Browse
        keyFileBox = new TextBox
        {
            Name = "SftpKeyFile",
            AccessibleName = text.T("Private key (optional)"),
            Anchor = AnchorStyles.Left | AnchorStyles.Right,
            Margin = new Padding(0, 3, 8, 3),
            MaxLength = 1024,
            Text = current?.KeyFile ?? ""
        };
        var browseButton = Theme.Button(text.T("Browse..."), text.T("Choose private key"), BrowseKeyFile, 96);
        browseButton.Name = "SftpKeyBrowse";
        browseButton.Dock = DockStyle.None;
        browseButton.AutoSize = true;
        browseButton.AutoSizeMode = AutoSizeMode.GrowAndShrink;
        browseButton.Padding = new Padding(10, 2, 10, 2);
        browseButton.Margin = new Padding(0, 2, 0, 2);
        layout.Controls.Add(FieldLabel("Private key (optional)"), 0, row);
        layout.Controls.Add(keyFileBox, 1, row);
        layout.Controls.Add(browseButton, 2, row);
        row++;

        aliasBox.PlaceholderText = text.T("Example: {0}", "Lab-01");
        hostBox.PlaceholderText = text.T("Example: {0}", "192.0.2.10");
        userBox.PlaceholderText = text.T("Example: {0}", "user");
        startPathBox.PlaceholderText = text.T("Home folder (default)");

        passwordNoteLabel = new Label
        {
            Name = "SftpPasswordNote",
            Text = text.T(saved switch
            {
                true => "Sign-in saved in Windows Credential Manager.",
                false => "You can choose to remember your sign-in when connecting.",
                null => "Windows Credential Manager is unavailable. Enter your sign-in details for this connection."
            }),
            AutoSize = true,
            ForeColor = Theme.Muted,
            Margin = new Padding(0, 2, 0, 6),
            UseMnemonic = false
        };
        layout.Controls.Add(passwordNoteLabel, 1, row);
        layout.SetColumnSpan(passwordNoteLabel, 2);
        row++;
        if (saved == true)
        {
            forgetSecret = new CheckBox
            {
                Name = "SftpForgetSecret",
                Text = text.T("Forget saved sign-in"),
                AutoSize = true,
                Margin = new Padding(0, 0, 0, 6),
                UseMnemonic = false
            };
            layout.Controls.Add(forgetSecret, 1, row);
            layout.SetColumnSpan(forgetSecret, 2);
            row++;
        }

        // File-name search toggle and optional multi-folder scope (default off, local name/path cache after connecting)
        string indexHintText = text.T("Caches file names and paths on this PC after connecting, not file contents.");
        indexCheckBox = new CheckBox
        {
            Name = "SftpIndexEnabled",
            Text = text.T("Enable file-name search"),
            AccessibleName = text.T("Enable file-name search"),
            AccessibleDescription = indexHintText,
            AutoSize = true,
            Checked = current?.IndexEnabled ?? false,
            Margin = new Padding(0, 10, 0, 2),
            UseMnemonic = false
        };
        layout.Controls.Add(indexCheckBox, 1, row);
        layout.SetColumnSpan(indexCheckBox, 2);
        row++;

        indexHintLabel = new Label
        {
            Name = "SftpIndexHint",
            Text = indexHintText,
            AutoSize = true,
            ForeColor = Theme.Muted,
            Margin = new Padding(20, 0, 0, 6),
            UseMnemonic = false
        };
        layout.Controls.Add(indexHintLabel, 1, row);
        layout.SetColumnSpan(indexHintLabel, 2);
        row++;

        string searchPathsHintText = text.T("One absolute path per line. Leave blank for the start folder, or enter / for the whole server.");
        searchPathsLabel = new Label
        {
            Name = "SftpSearchPathsLabel",
            Text = text.T("Search folders"),
            AutoSize = true,
            Anchor = AnchorStyles.Left | AnchorStyles.Top,
            Margin = new Padding(0, 6, 12, 2),
            UseMnemonic = false
        };
        searchPathsBox = new TextBox
        {
            Name = "SftpSearchPaths",
            AccessibleName = text.T("Search folders"),
            AccessibleDescription = searchPathsHintText,
            Anchor = AnchorStyles.Left | AnchorStyles.Right,
            Multiline = true,
            AcceptsReturn = true,
            AcceptsTab = false,
            WordWrap = false,
            ScrollBars = ScrollBars.Vertical,
            Height = BaseSearchPathsHeight,
            Margin = new Padding(0, 2, 0, 2),
            Text = current?.SearchPaths.ReplaceLineEndings(Environment.NewLine) ?? ""
        };
        searchPathsBox.KeyDown += (_, e) =>
        {
            if (e.Control && !e.Alt && !e.Shift && e.KeyCode == Keys.A)
            {
                searchPathsBox.SelectAll();
                e.SuppressKeyPress = true;
            }
        };
        layout.Controls.Add(searchPathsLabel, 0, row);
        layout.Controls.Add(searchPathsBox, 1, row);
        layout.SetColumnSpan(searchPathsBox, 2);
        row++;

        searchPathsHintLabel = new Label
        {
            Name = "SftpSearchPathsHint",
            Text = searchPathsHintText,
            AutoSize = true,
            ForeColor = Theme.Muted,
            Margin = new Padding(0, 2, 0, 6),
            UseMnemonic = false
        };
        layout.Controls.Add(searchPathsHintLabel, 1, row);
        layout.SetColumnSpan(searchPathsHintLabel, 2);
        row++;

        indexCheckBox.CheckedChanged += (_, _) =>
        {
            UpdateSearchPathsState();
            ValidateInputs();
            FitToWorkingArea();
            if (indexCheckBox.Checked)
            {
                scrollHost.ScrollControlIntoView(searchPathsHintLabel);
                scrollHost.ScrollControlIntoView(searchPathsBox);
            }
        };

        // Saved host-key pin note when editing a pinned site
        if (current is not null && !string.IsNullOrEmpty(current.Fingerprint))
        {
            pinNoteLabel = new Label
            {
                Name = "SftpPinNote",
                AutoSize = true,
                ForeColor = Theme.Muted,
                Margin = new Padding(0, 2, 0, 4),
                UseMnemonic = false
            };
            layout.Controls.Add(pinNoteLabel, 1, row);
            layout.SetColumnSpan(pinNoteLabel, 2);
            row++;
            rotatePin = new CheckBox
            {
                Name = "SftpRotatePin", AutoSize = true, Text = text.T("Verify a new fingerprint from the administrator"),
                Margin = new Padding(0, 4, 0, 4), UseMnemonic = false
            };
            layout.Controls.Add(rotatePin, 1, row);
            layout.SetColumnSpan(rotatePin, 2);
            row++;
            newPin = new TextBox
            {
                Name = "SftpNewPin", AccessibleName = text.T("SHA-256 fingerprint"), PlaceholderText = "SHA256:",
                Font = new Font("Consolas", Font.Size), Dock = DockStyle.Fill,
                Margin = new Padding(0, 2, 0, 4), Visible = false
            };
            var mono = newPin.Font;
            newPin.Disposed += (_, _) => mono.Dispose();
            layout.Controls.Add(newPin, 1, row);
            layout.SetColumnSpan(newPin, 2);
            row++;
            rotatePin.CheckedChanged += (_, _) =>
            {
                newPin.Visible = rotatePin.Checked;
                if (rotatePin.Checked) newPin.Focus();
                else newPin.Clear();
                ValidateInputs();
                FitToWorkingArea();
                if (rotatePin.Checked)
                    scrollHost.ScrollControlIntoView(newPin);
            };
            newPin.TextChanged += (_, _) => ValidateInputs();
        }

        scrollHost.Controls.Add(fieldsLayout);

        footerDivider = new Panel
        {
            Height = 1,
            Dock = DockStyle.Fill,
            BackColor = Theme.Border,
            Margin = Padding.Empty,
            Visible = false
        };

        // Inline validation / import feedback (pinned above footer actions)
        errorLabel = new Label
        {
            Name = "SftpValidationError",
            AutoSize = true,
            Anchor = AnchorStyles.Left,
            ForeColor = Theme.ErrorText,
            Margin = new Padding(16, 4, 16, 4),
            UseMnemonic = false,
            Visible = false
        };

        // Bottom actions: Import SSH config on the left, Save / Cancel on the right (always visible)
        footer = new TableLayoutPanel
        {
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Dock = DockStyle.Fill,
            ColumnCount = 2,
            Padding = new Padding(16, 8, 16, 16),
            Margin = Padding.Empty
        };
        footer.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        footer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));

        var importButton = Theme.Button(text.T("Import SSH config..."), text.T("Import SSH config..."), ImportOpenSshConfig, 140);
        importButton.Name = "SftpImportConfig";
        importButton.Dock = DockStyle.None;
        importButton.AutoSize = true;
        importButton.AutoSizeMode = AutoSizeMode.GrowAndShrink;
        importButton.Padding = new Padding(10, 2, 10, 2);
        importButton.Margin = new Padding(0, 0, 12, 0);

        var actions = new FlowLayoutPanel
        {
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Dock = DockStyle.Right,
            FlowDirection = FlowDirection.RightToLeft,
            WrapContents = false,
            Margin = Padding.Empty
        };
        var cancelButton = Theme.Button(text.T("Cancel"), text.T("Cancel"), () =>
        {
            DialogResult = DialogResult.Cancel;
            Close();
        }, 92);
        string action = text.T(editing ? "Save" : "Save and connect");
        saveButton = Theme.Button(action, action, CommitAndClose, 92);
        cancelButton.Name = "SftpCancel";
        saveButton.Name = "SftpSave";
        cancelButton.Dock = saveButton.Dock = DockStyle.None;
        cancelButton.AutoSize = saveButton.AutoSize = true;
        cancelButton.AutoSizeMode = saveButton.AutoSizeMode = AutoSizeMode.GrowAndShrink;
        cancelButton.Padding = saveButton.Padding = new Padding(12, 2, 12, 2);
        cancelButton.DialogResult = DialogResult.Cancel;
        actions.Controls.Add(cancelButton);
        actions.Controls.Add(saveButton);

        footer.Controls.Add(importButton, 0, 0);
        footer.Controls.Add(actions, 1, 0);

        rootLayout.Controls.Add(scrollHost, 0, 0);
        rootLayout.Controls.Add(footerDivider, 0, 1);
        rootLayout.Controls.Add(errorLabel, 0, 2);
        rootLayout.Controls.Add(footer, 0, 3);

        Controls.Add(rootLayout);
        AcceptButton = saveButton;
        CancelButton = cancelButton;

        foreach (TextBox input in new[] { aliasBox, hostBox, portBox, userBox, startPathBox, keyFileBox, searchPathsBox })
        {
            input.TextChanged += (_, _) =>
            {
                importStatusError = null;
                ValidateInputs();
            };
        }

        DpiChanged += (_, _) => FitToWorkingArea();
        FormClosing += (_, _) =>
        {
            if (DialogResult != DialogResult.OK)
                DialogResult = DialogResult.Cancel;
        };

        UpdateSearchPathsState();
        Theme.Apply(this);
        // AutoScaleMode.Dpi scales the initial logical sizes once at ResumeLayout.
        ApplyWrapLimits(96, int.MaxValue);
        ValidateInputs();
        ResumeLayout(performLayout: true);
        layoutReady = true;
        FitToWorkingArea();
        ActiveControl = editing ? hostBox : aliasBox;
    }

    protected override void OnLoad(EventArgs e)
    {
        base.OnLoad(e);
        FitToWorkingArea(centerOnOwner: true);
    }

    private void UpdateSearchPathsState()
    {
        bool enabled = indexCheckBox.Checked;
        searchPathsLabel.Visible = enabled;
        searchPathsBox.Visible = enabled;
        searchPathsBox.Enabled = enabled;
        searchPathsHintLabel.Visible = enabled;
    }

    private static int Scale(int px, int dpi) => Math.Max(1, (int)Math.Round(px * dpi / 96d));

    private void ApplyWrapLimits(int dpi, int maxClientWidth)
    {
        int indent = Scale(20, dpi);
        int wrap = Math.Min(Scale(420, dpi), Math.Max(Scale(220, dpi), maxClientWidth - Scale(180, dpi)));
        int errorWrap = Math.Min(Scale(500, dpi), Math.Max(Scale(260, dpi), maxClientWidth - Scale(32, dpi)));
        indexCheckBox.MaximumSize = new Size(wrap, 0);
        indexHintLabel.MaximumSize = new Size(Math.Max(Scale(180, dpi), wrap - indent), 0);
        searchPathsHintLabel.MaximumSize = new Size(wrap, 0);
        if (pinNoteLabel is not null)
            pinNoteLabel.MaximumSize = new Size(wrap, 0);
        if (rotatePin is not null)
            rotatePin.MaximumSize = new Size(wrap, 0);
        passwordNoteLabel.MaximumSize = new Size(wrap, 0);
        if (forgetSecret != null) forgetSecret.MaximumSize = new Size(wrap, 0);
        errorLabel.MaximumSize = new Size(errorWrap, 0);
    }

    private void FitToWorkingArea(bool centerOnOwner = false)
    {
        if (!layoutReady || fitting || IsDisposed) return;
        fitting = true;
        try
        {
            int dpi = DeviceDpi;
            var target = Owner ?? ownerControl?.FindForm();
            var work = Screen.FromControl(target ?? this).WorkingArea;
            Size chrome = Size - ClientSize;
            int maxWidth = Math.Max(1, work.Width - chrome.Width - Scale(24, dpi));
            int maxHeight = Math.Max(1, work.Height - chrome.Height - Scale(24, dpi));
            int scrollbar = SystemInformation.VerticalScrollBarWidth + Scale(3, dpi);
            int width = Scale(BaseInputWidth, dpi);
            searchPathsBox.Height = Math.Max(Scale(BaseSearchPathsHeight, dpi), searchPathsBox.Font.Height * 3 + Scale(16, dpi));
            ApplyWrapLimits(dpi, maxWidth - scrollbar);
            fieldsLayout.ColumnStyles[1].Width = width;
            Size fields = fieldsLayout.GetPreferredSize(Size.Empty);
            if (fields.Width + scrollbar > maxWidth)
            {
                fieldsLayout.ColumnStyles[1].Width = Math.Max(Scale(180, dpi), width + maxWidth - fields.Width - scrollbar);
                fields = fieldsLayout.GetPreferredSize(Size.Empty);
            }

            Size actions = footer.GetPreferredSize(Size.Empty);
            int errorHeight = errorLabel.Visible ? errorLabel.GetPreferredSize(Size.Empty).Height + errorLabel.Margin.Vertical : 0;
            int height = fields.Height + actions.Height + errorHeight;
            bool scroll = height > maxHeight;
            footerDivider.Visible = scroll;
            if (!scroll) scrollHost.AutoScrollPosition = Point.Empty;
            int clientWidth = Math.Max(fields.Width + (scroll ? scrollbar : 0), actions.Width);
            ClientSize = new Size(Math.Min(clientWidth, maxWidth), Math.Min(height, maxHeight));

            if (!IsHandleCreated) return;
            int x = centerOnOwner && target != null ? target.Left + (target.Width - Width) / 2 : Left;
            int y = centerOnOwner && target != null ? target.Top + (target.Height - Height) / 2 : Top;
            Location = new Point(Math.Clamp(x, work.Left, Math.Max(work.Left, work.Right - Width)),
                Math.Clamp(y, work.Top, Math.Max(work.Top, work.Bottom - Height)));
        }
        finally { fitting = false; }
    }

    private void BrowseKeyFile()
    {
        using var picker = new OpenFileDialog
        {
            Title = text.T("Choose private key"),
            CheckFileExists = true,
            Multiselect = false,
            RestoreDirectory = true,
            Filter = $"{text.T("All files")} (*.*)|*.*"
        };

        string currentPath = NormalizeKeyInput(keyFileBox.Text);
        if (currentPath.Length > 0 && SftpProfileStore.IsValidKeyFile(currentPath))
        {
            string? directory = Path.GetDirectoryName(currentPath);
            if (!string.IsNullOrEmpty(directory) && Directory.Exists(directory))
                picker.InitialDirectory = directory;
        }

        if (picker.ShowDialog(this) == DialogResult.OK)
            keyFileBox.Text = picker.FileName;
    }

    private void ImportOpenSshConfig()
    {
        using var picker = new OpenFileDialog
        {
            Title = text.T("Choose OpenSSH config file"),
            CheckFileExists = true,
            Multiselect = false,
            RestoreDirectory = true,
            Filter = $"{text.T("All files")} (*.*)|*.*"
        };

        if (picker.ShowDialog(this) != DialogResult.OK)
            return;

        string content;
        try
        {
            var info = new FileInfo(picker.FileName);
            if (info.Length > MaxConfigBytes)
                throw new IOException("Config file is too large.");
            content = File.ReadAllText(picker.FileName, Encoding.UTF8);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            importStatusError = text.T("Could not read the SSH config file: {0}", error.Message);
            ValidateInputs();
            return;
        }

        IReadOnlyList<OpenSshHostEntry> entries = ParseOpenSshConfig(content);
        if (entries.Count == 0)
        {
            importStatusError = text.T("No simple Host entries found in the selected SSH config.");
            ValidateInputs();
            return;
        }

        OpenSshHostEntry? chosen = entries.Count == 1
            ? entries[0]
            : OpenSshHostChooserDialog.Choose(this, text, entries);
        if (chosen is null)
            return;

        importStatusError = null;
        if (current is null)
            aliasBox.Text = chosen.Alias;
        hostBox.Text = chosen.Host;
        portBox.Text = chosen.Port.ToString(CultureInfo.InvariantCulture);
        if (!string.IsNullOrEmpty(chosen.User))
            userBox.Text = chosen.User;
        keyFileBox.Text = chosen.IdentityFile;
        ValidateInputs();
    }

    private void CommitAndClose()
    {
        if (TryBuildProfile(out SftpProfile? profile, out _))
        {
            result = profile;
            DialogResult = DialogResult.OK;
            Close();
        }
    }

    private void ValidateInputs()
    {
        bool valid = TryBuildProfile(out _, out string? validationError);
        saveButton.Enabled = valid;

        string prevError = errorLabel.Text;
        bool prevErrorVisible = errorLabel.Visible;
        string? prevPinNote = pinNoteLabel?.Text;
        string prevSaveText = saveButton.Text;

        bool missing = importStatusError == null && (aliasBox.TextLength == 0 || hostBox.TextLength == 0 || userBox.TextLength == 0);
        string? message = missing ? text.T("Enter an alias, host and username to connect.") + "\n"
            + text.T("Example: {0}", "Lab-01   ·   192.0.2.10   ·   user") : importStatusError ?? validationError;
        errorLabel.ForeColor = missing ? Theme.Muted : Theme.ErrorText;
        errorLabel.Text = message ?? "";
        errorLabel.Visible = !string.IsNullOrEmpty(message);

        if (pinNoteLabel is not null && current is not null)
        {
            bool endpointChanged = EndpointChanged(NormalizeHostInput(hostBox.Text), portBox.Text.Trim());
            rotatePin!.Enabled = !endpointChanged;
            if (endpointChanged) rotatePin.Checked = false;
            saveButton.Text = saveButton.AccessibleName = text.T(rotatePin.Checked ? "Verify and save" : "Save");
            pinNoteLabel.Text = endpointChanged
                ? text.T("Changing host or port clears the saved host key pin.")
                : text.T("Host key pin saved: {0}", current.Fingerprint);
        }

        if (layoutReady && (prevError != errorLabel.Text || prevErrorVisible != errorLabel.Visible
            || prevPinNote != pinNoteLabel?.Text || prevSaveText != saveButton.Text))
        {
            FitToWorkingArea();
        }
    }

    private bool EndpointChanged(string host, string portText)
    {
        if (current is null)
            return false;
        if (!int.TryParse(portText, NumberStyles.None, CultureInfo.InvariantCulture, out int port))
            return true;
        return !string.Equals(current.Host, host, StringComparison.OrdinalIgnoreCase) || current.Port != port;
    }

    private bool TryBuildProfile(out SftpProfile? profile, out string? error)
    {
        profile = null;
        string alias = current is not null ? current.Alias : aliasBox.Text.Trim();
        if (!SftpPath.ValidAlias(alias))
        {
            error = text.T("Alias must be 2–48 characters using letters, digits, '.', '-' or '_'.");
            return false;
        }
        if (current is null && existingAliases.Contains(alias))
        {
            error = text.T("An SFTP site with this alias already exists.");
            return false;
        }

        string host = NormalizeHostInput(hostBox.Text);
        if (!SftpProfileStore.IsValidHost(host))
        {
            error = text.T("Enter a valid host name or IP address.");
            return false;
        }

        if (!int.TryParse(portBox.Text.Trim(), NumberStyles.None, CultureInfo.InvariantCulture, out int port)
            || port is < 1 or > 65535)
        {
            error = text.T("Port must be a number between 1 and 65535.");
            return false;
        }

        string user = userBox.Text.Trim();
        if (!SftpProfileStore.IsValidUser(user))
        {
            error = text.T("Enter a username.");
            return false;
        }

        string rawStart = startPathBox.Text;
        string trimmedStart = rawStart.Trim();
        string startPath;
        if (trimmedStart.Length == 0 || trimmedStart == ".")
        {
            startPath = ".";
        }
        else if (rawStart.StartsWith('/') && SftpProfileStore.IsValidStartPath(rawStart))
        {
            startPath = SftpPath.Normalize(rawStart);
        }
        else
        {
            error = text.T("Start folder must be '.' for home or an absolute path starting with '/'.");
            return false;
        }

        string keyFile = NormalizeKeyInput(keyFileBox.Text);
        if (keyFile.Length > 0)
        {
            if (!SftpProfileStore.IsValidKeyFile(keyFile))
            {
                error = text.T("Private key path must be a valid local file path.");
                return false;
            }
            try
            {
                keyFile = Path.GetFullPath(keyFile);
            }
            catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException)
            {
                error = text.T("Private key path must be a valid local file path.");
                return false;
            }
            if (!SftpProfileStore.IsValidKeyFile(keyFile))
            {
                error = text.T("Private key path must be a valid local file path.");
                return false;
            }
        }

        if (!SftpProfileStore.TryNormalizeSearchPaths(searchPathsBox.Text, out string searchPaths))
        {
            if (indexCheckBox.Checked)
            {
                error = text.T("Each search folder must be on its own line, start with '/', and not contain '..'.");
                return false;
            }
            searchPaths = current?.SearchPaths ?? "";
        }

        bool clearPin = current is null
            || !string.Equals(current.Host, host, StringComparison.OrdinalIgnoreCase)
            || current.Port != port;
        string fingerprint = clearPin ? "" : current!.Fingerprint;
        if (!clearPin && rotatePin?.Checked == true)
        {
            fingerprint = newPin!.Text.Trim();
            if (fingerprint.Length == 0 || !SftpProfileStore.IsValidFingerprint(fingerprint) || fingerprint == current!.Fingerprint)
            {
                error = text.T("Paste the new SHA256: fingerprint supplied by your administrator.");
                return false;
            }
        }

        var candidate = new SftpProfile(alias, host, port, user, startPath, keyFile, fingerprint, indexCheckBox.Checked, searchPaths);
        if (SftpProfileStore.ValidateProfileError(candidate) is not null)
        {
            error = text.T("Enter a valid host name or IP address.");
            return false;
        }

        profile = candidate;
        error = null;
        return true;
    }

    private static string NormalizeHostInput(string input)
    {
        string trimmed = input.Trim();
        if (trimmed.Length >= 3 && trimmed[0] == '[' && trimmed[^1] == ']')
        {
            string inner = trimmed[1..^1];
            if (IPAddress.TryParse(inner, out _))
                return inner;
        }
        return trimmed;
    }

    private static string NormalizeKeyInput(string input)
    {
        string trimmed = input.Trim();
        if (trimmed.Length >= 2 && trimmed[0] == '"' && trimmed[^1] == '"')
            trimmed = trimmed[1..^1].Trim();
        return trimmed;
    }

    // Pure parser for simple literal OpenSSH config Host blocks (HostName, User, Port, IdentityFile).
    // Never executes processes, expands Include files, imports wildcards/Match/proxy blocks, or reads key files.
    internal static IReadOnlyList<OpenSshHostEntry> ParseOpenSshConfig(string content, string? userHome = null)
    {
        if (string.IsNullOrEmpty(content))
            return Array.Empty<OpenSshHostEntry>();

        string home = userHome ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var order = new List<string>();
        var blocks = new Dictionary<string, MutableHostBlock>(StringComparer.OrdinalIgnoreCase);
        MutableHostBlock? active = null;

        using var reader = new StringReader(content);
        while (reader.ReadLine() is { } rawLine)
        {
            string line = rawLine.Trim();
            if (line.Length == 0 || line.StartsWith('#'))
                continue;

            if (!TrySplitDirective(line, out string keyword, out string argument))
                continue;

            if (keyword.Equals("Host", StringComparison.OrdinalIgnoreCase))
            {
                List<string> patterns = TokenizeArguments(argument);
                if (patterns.Count != 1 || !IsSimpleLiteralHostPattern(patterns[0]))
                {
                    active = null;
                    continue;
                }

                string alias = patterns[0];
                if (!blocks.TryGetValue(alias, out active))
                {
                    active = new MutableHostBlock(alias);
                    blocks[alias] = active;
                    order.Add(alias);
                }
                continue;
            }

            if (keyword.Equals("Match", StringComparison.OrdinalIgnoreCase))
            {
                active = null;
                continue;
            }

            if (keyword.Equals("Include", StringComparison.OrdinalIgnoreCase))
            {
                if (active is not null)
                    active.Excluded = true;
                continue;
            }

            if (active is null || active.Excluded)
                continue;

            string value = UnquoteSingleArgument(argument);
            if (keyword.Equals("ProxyJump", StringComparison.OrdinalIgnoreCase)
                || keyword.Equals("ProxyCommand", StringComparison.OrdinalIgnoreCase)
                || keyword.Equals("ProxyUseFdpass", StringComparison.OrdinalIgnoreCase))
            {
                if (!value.Equals("none", StringComparison.OrdinalIgnoreCase)
                    && !value.Equals("no", StringComparison.OrdinalIgnoreCase))
                    active.Excluded = true;
                continue;
            }

            if (keyword.Equals("HostName", StringComparison.OrdinalIgnoreCase))
            {
                active.HostName ??= value;
            }
            else if (keyword.Equals("User", StringComparison.OrdinalIgnoreCase))
            {
                active.User ??= value;
            }
            else if (keyword.Equals("Port", StringComparison.OrdinalIgnoreCase))
            {
                if (!active.PortSet)
                {
                    active.PortSet = true;
                    if (int.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out int port)
                        && port is >= 1 and <= 65535)
                        active.Port = port;
                    else
                        active.Excluded = true;
                }
            }
            else if (keyword.Equals("IdentityFile", StringComparison.OrdinalIgnoreCase))
            {
                active.IdentityFile ??= ExpandTilde(value, home);
            }
        }

        var entries = new List<OpenSshHostEntry>();
        foreach (string alias in order)
        {
            MutableHostBlock block = blocks[alias];
            if (block.Excluded)
                continue;

            string host = NormalizeHostInput(block.HostName ?? block.Alias);
            if (!SftpProfileStore.IsValidHost(host))
                continue;

            string user = block.User is not null && SftpProfileStore.IsValidUser(block.User) ? block.User : "";
            string identityFile = block.IdentityFile ?? "";
            if (identityFile.Length > 0 && !SftpProfileStore.IsValidKeyFile(identityFile))
                identityFile = "";

            entries.Add(new OpenSshHostEntry(block.Alias, host, block.Port, user, identityFile));
        }

        return entries;
    }

    private sealed class MutableHostBlock(string alias)
    {
        public string Alias { get; } = alias;
        public string? HostName { get; set; }
        public string? User { get; set; }
        public int Port { get; set; } = 22;
        public bool PortSet { get; set; }
        public string? IdentityFile { get; set; }
        public bool Excluded { get; set; }
    }

    private static bool TrySplitDirective(string line, out string keyword, out string argument)
    {
        keyword = "";
        argument = "";
        int i = 0;
        while (i < line.Length && !char.IsWhiteSpace(line[i]) && line[i] != '=')
            i++;
        if (i == 0)
            return false;

        keyword = line[..i];
        while (i < line.Length && char.IsWhiteSpace(line[i]))
            i++;
        if (i < line.Length && line[i] == '=')
        {
            i++;
            while (i < line.Length && char.IsWhiteSpace(line[i]))
                i++;
        }
        if (i >= line.Length)
            return false;

        argument = line[i..].Trim();
        return argument.Length > 0;
    }

    private static List<string> TokenizeArguments(string argument)
    {
        var tokens = new List<string>();
        var current = new StringBuilder();
        bool inQuotes = false;
        foreach (char c in argument)
        {
            if (c == '"')
            {
                inQuotes = !inQuotes;
                continue;
            }
            if (!inQuotes && char.IsWhiteSpace(c))
            {
                if (current.Length > 0)
                {
                    tokens.Add(current.ToString());
                    current.Clear();
                }
                continue;
            }
            current.Append(c);
        }
        if (current.Length > 0)
            tokens.Add(current.ToString());
        return tokens;
    }

    private static string UnquoteSingleArgument(string argument)
    {
        string trimmed = argument.Trim();
        if (trimmed.Length >= 2 && trimmed[0] == '"' && trimmed[^1] == '"')
            return trimmed[1..^1];
        return trimmed;
    }

    private static bool IsSimpleLiteralHostPattern(string pattern)
    {
        if (pattern.Length == 0)
            return false;
        foreach (char c in pattern)
        {
            if (char.IsControl(c) || char.IsWhiteSpace(c) || c is '*' or '?' or '!' or ',')
                return false;
        }
        return true;
    }

    private static string ExpandTilde(string path, string userHome)
    {
        if (string.IsNullOrEmpty(path) || string.IsNullOrEmpty(userHome))
            return path;
        if (path == "~")
            return userHome;
        if (path.StartsWith("~/", StringComparison.Ordinal) || path.StartsWith("~\\", StringComparison.Ordinal))
        {
            string relative = path[2..].Replace('/', Path.DirectorySeparatorChar);
            return Path.Combine(userHome, relative);
        }
        return path.Replace('/', Path.DirectorySeparatorChar);
    }

    private sealed class OpenSshHostChooserDialog : Form
    {
        private readonly ListBox list;
        private readonly IReadOnlyList<OpenSshHostEntry> entries;
        private OpenSshHostEntry? selected;

        internal static OpenSshHostEntry? Choose(IWin32Window owner, UiText text, IReadOnlyList<OpenSshHostEntry> entries)
        {
            using var dialog = new OpenSshHostChooserDialog(owner, text, entries);
            return dialog.ShowDialog(owner) == DialogResult.OK ? dialog.selected : null;
        }

        private OpenSshHostChooserDialog(IWin32Window owner, UiText text, IReadOnlyList<OpenSshHostEntry> entries)
        {
            this.entries = entries;
            SuspendLayout();
            if (owner is Control ownerControl)
                Font = ownerControl.Font;

            Text = text.T("Import SSH host");
            Name = "SftpImportHostChooser";
            AccessibleName = Text;
            ShowInTaskbar = false;
            MinimizeBox = MaximizeBox = false;
            StartPosition = FormStartPosition.CenterParent;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            AutoScaleDimensions = new SizeF(96, 96);
            AutoScaleMode = AutoScaleMode.Dpi;
            AutoSize = true;
            AutoSizeMode = AutoSizeMode.GrowAndShrink;

            var layout = new TableLayoutPanel
            {
                AutoSize = true,
                AutoSizeMode = AutoSizeMode.GrowAndShrink,
                Dock = DockStyle.Fill,
                ColumnCount = 1,
                Padding = new Padding(16),
                Margin = Padding.Empty
            };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 420));

            var prompt = new Label
            {
                Text = text.T("Select a host entry to fill this form:"),
                AutoSize = true,
                Margin = new Padding(0, 0, 0, 8),
                UseMnemonic = false
            };

            list = new ListBox
            {
                Name = "SftpImportHostList",
                AccessibleName = text.T("Import SSH host"),
                Dock = DockStyle.Fill,
                Height = 180,
                IntegralHeight = false,
                Margin = new Padding(0, 0, 0, 12)
            };
            foreach (OpenSshHostEntry entry in entries)
            {
                string target = string.IsNullOrEmpty(entry.User)
                    ? $"{entry.Host}:{entry.Port}"
                    : $"{entry.User}@{entry.Host}:{entry.Port}";
                list.Items.Add($"{entry.Alias}  —  {target}");
            }
            if (list.Items.Count > 0)
                list.SelectedIndex = 0;

            var buttons = new FlowLayoutPanel
            {
                AutoSize = true,
                AutoSizeMode = AutoSizeMode.GrowAndShrink,
                Dock = DockStyle.Fill,
                FlowDirection = FlowDirection.RightToLeft,
                WrapContents = false,
                Margin = Padding.Empty
            };
            var cancel = Theme.Button(text.T("Cancel"), text.T("Cancel"), () =>
            {
                DialogResult = DialogResult.Cancel;
                Close();
            }, 92);
            var import = Theme.Button(text.T("Import"), text.T("Import"), AcceptSelection, 92);
            cancel.Name = "SftpImportCancel";
            import.Name = "SftpImportAccept";
            cancel.Dock = import.Dock = DockStyle.None;
            cancel.AutoSize = import.AutoSize = true;
            cancel.Padding = import.Padding = new Padding(14, 4, 14, 4);
            cancel.DialogResult = DialogResult.Cancel;
            buttons.Controls.Add(cancel);
            buttons.Controls.Add(import);

            list.SelectedIndexChanged += (_, _) => import.Enabled = list.SelectedIndex >= 0;
            list.DoubleClick += (_, _) => AcceptSelection();

            layout.Controls.Add(prompt, 0, 0);
            layout.Controls.Add(list, 0, 1);
            layout.Controls.Add(buttons, 0, 2);
            Controls.Add(layout);
            AcceptButton = import;
            CancelButton = cancel;

            FormClosing += (_, _) =>
            {
                if (DialogResult != DialogResult.OK)
                    DialogResult = DialogResult.Cancel;
            };
            Theme.Apply(this);
            ResumeLayout(performLayout: true);
            ActiveControl = list;
        }

        private void AcceptSelection()
        {
            if (list.SelectedIndex < 0 || list.SelectedIndex >= entries.Count)
                return;
            selected = entries[list.SelectedIndex];
            DialogResult = DialogResult.OK;
            Close();
        }
    }
}
