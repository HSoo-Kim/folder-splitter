using System.Diagnostics;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using Renci.SshNet.Common;

namespace QuadExplorer;

// Modal confirmation and progress dialog for SFTP upload, download and server-to-server copy.
// Keeps cancellation open until incomplete temp files have been cleaned up and reports partial
// multi-item transfers honestly.
internal sealed class SftpTransferDialog : Form
{
    private enum DialogPhase { Confirm, Running, Cancelling, Error, Cancelled }

    private readonly UiText text;
    private readonly SftpSite? source;
    private readonly SftpSite? destination;
    private readonly string directory;
    private readonly ToolTip toolTip = new();
    private readonly Font endpointFont;

    private readonly TableLayoutPanel progressPanel;
    private readonly Label statusLabel;
    private readonly TransferProgressBar progressBar;
    private readonly Label detailLabel;
    private long startedCopy;
    private readonly Label rateLabel = new() { Name = "TransferRate", AutoSize = true, Margin = Padding.Empty, UseMnemonic = false };

    private readonly TableLayoutPanel errorPanel;
    private readonly Label errorLabel;
    private readonly Label partialLabel;

    private readonly Button copyButton;
    private readonly Button retryButton;
    private readonly Button keepButton, skipButton, replaceButton;
    private readonly CheckBox applyToRemaining = new() { Name = "TransferApplyRemaining", AutoSize = true, Visible = false };
    private SftpTransfer.FileConflicts remainingConflicts;
    private Dictionary<string, SftpTransfer.NameConflict>? replacements;
    private readonly int originalCount;
    private Dictionary<string, string>? alternateNames;
    private SftpTransfer.NameConflict? conflict;
    private int skipped;
    private readonly Button cancelButton;
    private readonly Button closeButton;

    private IReadOnlyList<string> remainingPaths;
    private CancellationTokenSource? transferCts;
    private DialogPhase phase = DialogPhase.Confirm;
    private bool userCancelRequested;
    private int cumulativeCompletedItems;
    private int? latestKnownTotalItems;
    private bool anyPartialDirectoryCreated;

    internal static bool Run(
        IWin32Window owner,
        UiText text,
        SftpSite? source,
        IReadOnlyList<string> paths,
        SftpSite? destination,
        string directory, int? targetPane = null, long? size = null)
    {
        ArgumentNullException.ThrowIfNull(owner);
        ArgumentNullException.ThrowIfNull(text);
        ArgumentNullException.ThrowIfNull(paths);
        ArgumentException.ThrowIfNullOrWhiteSpace(directory);

        using var dialog = new SftpTransferDialog(text, source, paths, destination, directory, targetPane, size, (owner as Control)?.Font);
        return dialog.ShowDialog(owner) == DialogResult.OK;
    }

    private SftpTransferDialog(
        UiText text,
        SftpSite? source,
        IReadOnlyList<string> paths,
        SftpSite? destination,
        string directory, int? targetPane, long? size, Font? ownerFont)
    {
        if (ownerFont != null) Font = ownerFont;
        this.text = text;
        this.source = source;
        this.destination = destination;
        this.directory = directory;
        remainingPaths = paths.ToArray();
        originalCount = paths.Count;

        SuspendLayout();
        string title = TitleFor(text, source, destination);
        Text = title;
        Name = "SftpTransferDialog";
        AccessibleName = title;
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        StartPosition = FormStartPosition.CenterParent;
        ShowInTaskbar = false;
        MinimizeBox = MaximizeBox = false;
        BackColor = Theme.Canvas;

        var content = new TableLayoutPanel
        {
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Dock = DockStyle.Fill,
            ColumnCount = 1,
            Padding = new Padding(18),
            Margin = Padding.Empty,
            BackColor = Theme.Canvas
        };
        content.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 476));

        var cardBorder = new Panel
        {
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Dock = DockStyle.Fill,
            Padding = new Padding(1),
            Margin = new Padding(0, 0, 0, 10),
            BackColor = Theme.Border
        };
        var summary = new TableLayoutPanel
        {
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Dock = DockStyle.Fill,
            ColumnCount = 2,
            Padding = new Padding(12, 10, 12, 10),
            Margin = Padding.Empty,
            BackColor = Theme.Surface
        };
        summary.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        summary.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));

        endpointFont = new Font(Font, FontStyle.Bold);
        string sourceEndpoint = EndpointLabel(text, source);
        string sourcePathText = SourcePathSummary(source, paths);
        string sourceTooltip = paths.Count <= 1
            ? sourcePathText
            : string.Join(Environment.NewLine, paths.Take(20)) + (paths.Count > 20 ? Environment.NewLine + "..." : "");
        string itemsText = paths.Count == 1 ? text.T("1 item") : text.T("{0} items", paths.Count);
        if (size.HasValue) itemsText += " · " + ExplorerPane.FormatSize(size.Value);
        string destEndpoint = EndpointLabel(text, destination);
        if (targetPane is int pane) destEndpoint += " · " + text.T("Pane {0}", pane);

        AddEndpointRow(summary, 0, text.T("From"), sourceEndpoint, sourcePathText, sourceTooltip, "TransferFrom");
        string targetPath = directory;
        if (paths.Count == 1)
        {
            string name = source == null ? Path.GetFileName(Path.TrimEndingDirectorySeparator(paths[0])) : SftpPath.Leaf(paths[0]);
            if (name.Length != 0)
                targetPath = destination == null ? Path.Join(directory, name) : directory.TrimEnd('/') + "/" + name;
        }
        AddEndpointRow(summary, 1, text.T("To"), destEndpoint, targetPath, targetPath, "TransferTo");
        AddSingleLineRow(summary, 2, text.T("Items"), itemsText, "TransferItems");
        cardBorder.Controls.Add(summary);
        content.Controls.Add(cardBorder);

        var policyLabel = new Label
        {
            Name = "TransferPolicyNote",
            Text = text.T("Originals are kept. You will be asked before any replacement."),
            AutoSize = true,
            MaximumSize = new Size(476, 0),
            Margin = new Padding(0, 0, 0, 14),
            ForeColor = Theme.Muted,
            BackColor = Theme.Canvas,
            UseMnemonic = false
        };
        content.Controls.Add(policyLabel);

        progressPanel = new TableLayoutPanel
        {
            Name = "TransferProgressPanel",
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Dock = DockStyle.Fill,
            ColumnCount = 1,
            Margin = new Padding(0, 0, 0, 14),
            BackColor = Theme.Canvas,
            Visible = false
        };
        progressPanel.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));

        statusLabel = new Label
        {
            Name = "TransferStatus",
            Text = "",
            AutoSize = false,
            Height = 22,
            Dock = DockStyle.Fill,
            AutoEllipsis = true,
            TextAlign = ContentAlignment.MiddleLeft,
            Margin = new Padding(0, 0, 0, 4),
            BackColor = Theme.Canvas,
            UseMnemonic = false
        };
        progressBar = new TransferProgressBar(text.T("Transfer progress"))
        {
            Name = "TransferProgressBar",
            Dock = DockStyle.Fill,
            Margin = new Padding(0, 0, 0, 6),
            BackColor = Theme.Canvas
        };
        detailLabel = new Label
        {
            Name = "TransferDetail",
            Text = "",
            AutoSize = false,
            Height = 20,
            Dock = DockStyle.Fill,
            AutoEllipsis = true,
            TextAlign = ContentAlignment.MiddleLeft,
            Margin = Padding.Empty,
            ForeColor = Theme.Muted,
            BackColor = Theme.Canvas,
            UseMnemonic = false
        };
        progressPanel.Controls.Add(statusLabel, 0, 0);
        progressPanel.Controls.Add(progressBar, 0, 1);
        progressPanel.Controls.Add(detailLabel, 0, 2);
        rateLabel.ForeColor = Theme.Muted;
        progressPanel.Controls.Add(rateLabel, 0, 3);
        content.Controls.Add(progressPanel);

        errorPanel = new TableLayoutPanel
        {
            Name = "TransferErrorPanel",
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Dock = DockStyle.Fill,
            ColumnCount = 1,
            Margin = new Padding(0, 0, 0, 14),
            BackColor = Theme.Canvas,
            Visible = false
        };
        errorPanel.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));

        errorLabel = new Label
        {
            Name = "TransferErrorMessage",
            Text = "",
            AutoSize = true,
            MaximumSize = new Size(476, 0),
            Margin = new Padding(0, 0, 0, 6),
            ForeColor = Theme.ErrorText,
            BackColor = Theme.Canvas,
            UseMnemonic = false
        };
        partialLabel = new Label
        {
            Name = "TransferPartialNote",
            Text = "",
            AutoSize = true,
            MaximumSize = new Size(476, 0),
            Margin = Padding.Empty,
            ForeColor = Theme.Muted,
            BackColor = Theme.Canvas,
            UseMnemonic = false,
            Visible = false
        };
        errorPanel.Controls.Add(errorLabel, 0, 0);
        errorPanel.Controls.Add(partialLabel, 0, 1);
        applyToRemaining.Text = text.T("Apply Keep both or Skip to remaining file conflicts");
        errorPanel.Controls.Add(applyToRemaining, 0, 2);
        content.Controls.Add(errorPanel);

        var buttons = new FlowLayoutPanel
        {
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Dock = DockStyle.Fill,
            FlowDirection = FlowDirection.RightToLeft,
            WrapContents = false,
            Margin = Padding.Empty,
            BackColor = Theme.Canvas
        };

        string cancelText = text.T("Cancel");
        string closeText = text.T("Close");
        string folder = destination == null ? Path.GetFileName(Path.TrimEndingDirectorySeparator(directory)) : SftpPath.Leaf(directory);
        string copyText;
        if (destination == null)
            copyText = folder.Length is > 0 and < 21 ? text.T("Download to local · {0}", folder) : text.T("Download to local");
        else
        {
            string target = destination.Profile.Alias;
            if (folder.Length > 0 && target.Length + folder.Length <= 24) target += " · " + folder;
            copyText = text.T(source == null ? "Upload to {0}" : "Copy to {0}", target);
        }
        string retryText = text.T("Retry");

        cancelButton = Theme.Button(cancelText, cancelText, RequestCancel, 96);
        closeButton = Theme.Button(closeText, closeText, () => { DialogResult = closeButton!.DialogResult; Close(); }, 96);
        closeButton.DialogResult = DialogResult.Cancel;
        copyButton = Theme.Button(copyText, copyText, () => _ = RunTransferAsync(), 96);
        retryButton = Theme.Button(retryText, retryText, RetryOrSaveCopy, 96);

        cancelButton.Name = "TransferCancel";
        closeButton.Name = "TransferClose";
        copyButton.Name = "TransferCopy";
        copyButton.UseMnemonic = false;
        toolTip.SetToolTip(copyButton, targetPath);
        retryButton.Name = "TransferRetry";

        keepButton = Theme.Button(text.T("Keep both"), text.T("Keep both"), () => ResolveConflict(keep: true), 96);
        skipButton = Theme.Button(text.T("Skip this item"), text.T("Skip this item"), () => ResolveConflict(keep: false), 96);
        keepButton.Name = "TransferKeepBoth";
        skipButton.Name = "TransferSkip";
        replaceButton = Theme.Button(text.T("Back up and replace"), text.T("Back up and replace"), () => ResolveConflict(keep: false, replace: true), 96);
        replaceButton.Name = "TransferReplace";
        applyToRemaining.CheckedChanged += (_, _) =>
        {
            replaceButton.Enabled = !applyToRemaining.Checked;
            policyLabel.Text = text.T(applyToRemaining.Checked ? "Only individual files can be replaced."
                : "Originals are kept. You will be asked before any replacement.");
        };
        keepButton.Visible = skipButton.Visible = replaceButton.Visible = false;
        foreach (Button button in new[] { cancelButton, closeButton, copyButton, retryButton, keepButton, skipButton, replaceButton })
        {
            button.Dock = DockStyle.None;
            button.AutoSize = true;
            button.Padding = new Padding(10, 0, 10, 0);
            button.MinimumSize = new Size(96, 30);
            button.MaximumSize = new Size(310, 0);
            button.AutoEllipsis = true;
        }

        closeButton.Visible = false;
        retryButton.Visible = false;

        buttons.Controls.Add(cancelButton);
        buttons.Controls.Add(closeButton);
        buttons.Controls.Add(copyButton);
        buttons.Controls.Add(retryButton);
        buttons.Controls.Add(skipButton);
        buttons.Controls.Add(keepButton);
        buttons.Controls.Add(replaceButton);
        content.Controls.Add(buttons);

        Controls.Add(content);
        if (source == null && !size.HasValue)
        {
            // Network shares can block on attribute reads. A missing estimate must not delay confirmation.
            Shown += async (_, _) =>
            {
                var total = await Task.Run(() => LocalFileBytes(paths));
                if (!IsDisposed && phase == DialogPhase.Confirm && total.HasValue)
                    summary.Controls["TransferItems"]!.Text = itemsText + " · " + ExplorerPane.FormatSize(total.Value);
            };
        }
        AcceptButton = copyButton;
        CancelButton = cancelButton;
        ActiveControl = copyButton;

        Theme.Apply(this);
        ResumeLayout(performLayout: true);
    }

    private static long? LocalFileBytes(IReadOnlyList<string> paths)
    {
        long size = 0;
        try
        {
            foreach (string path in paths)
            {
                var file = new FileInfo(path);
                if (!file.Exists || (file.Attributes & FileAttributes.ReparsePoint) != 0 || long.MaxValue - size < file.Length) return null;
                size += file.Length;
            }
            return size;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
    }

    private void AddEndpointRow(TableLayoutPanel table, int row, string caption, string endpoint, string path, string tipText, string namePrefix)
    {
        var key = new Label
        {
            Text = caption,
            AutoSize = true,
            ForeColor = Theme.Muted,
            BackColor = Theme.Surface,
            Margin = new Padding(0, 2, 14, 6),
            UseMnemonic = false
        };
        var valuePanel = new TableLayoutPanel
        {
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Dock = DockStyle.Fill,
            ColumnCount = 1,
            Margin = new Padding(0, 0, 0, row == 2 ? 0 : 6),
            BackColor = Theme.Surface
        };
        valuePanel.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));

        var endpointLabel = new Label
        {
            Name = namePrefix + "Endpoint",
            Text = endpoint,
            Font = endpointFont,
            MaximumSize = new Size(382, 0),
            AccessibleName = caption + ": " + endpoint,
            AutoSize = true,
            ForeColor = Theme.Text,
            BackColor = Theme.Surface,
            Margin = Padding.Empty,
            UseMnemonic = false
        };
        var pathLabel = new Label
        {
            Name = namePrefix + "Path",
            Text = string.Join(Environment.NewLine, path.Split(Environment.NewLine).Select(CompactPath)),
            AccessibleName = path,
            AutoSize = true,
            MaximumSize = new Size(382, Font.Height * 4),
            AutoEllipsis = true,
            ForeColor = Theme.Text,
            BackColor = Theme.Surface,
            Margin = new Padding(0, 1, 0, 0),
            UseMnemonic = false
        };
        toolTip.SetToolTip(pathLabel, tipText);

        valuePanel.Controls.Add(endpointLabel, 0, 0);
        valuePanel.Controls.Add(pathLabel, 0, 1);
        table.Controls.Add(key, 0, row);
        table.Controls.Add(valuePanel, 1, row);
    }

    private string CompactPath(string path) => ExplorerPane.CompactPath(path, Font, 382 * DeviceDpi / 96);

    private static void AddSingleLineRow(TableLayoutPanel table, int row, string caption, string value, string controlName)
    {
        var key = new Label
        {
            Text = caption,
            AutoSize = true,
            ForeColor = Theme.Muted,
            BackColor = Theme.Surface,
            Margin = new Padding(0, 2, 14, 6),
            UseMnemonic = false
        };
        var label = new Label
        {
            Name = controlName,
            Text = value,
            AccessibleName = caption + ": " + value,
            AutoSize = true,
            ForeColor = Theme.Text,
            BackColor = Theme.Surface,
            Margin = new Padding(0, 2, 0, 6),
            UseMnemonic = false
        };
        table.Controls.Add(key, 0, row);
        table.Controls.Add(label, 1, row);
    }

    private void ResolveConflict(bool keep, bool replace = false)
    {
        if (conflict is not { } item) return;
        if (applyToRemaining.Checked && !replace)
            remainingConflicts = keep ? SftpTransfer.FileConflicts.KeepBoth : SftpTransfer.FileConflicts.Skip;
        applyToRemaining.Checked = applyToRemaining.Visible = false;
        if (replace) (replacements ??= new(StringComparer.Ordinal))[item.Target] = item;
        else if (keep)
        {
            alternateNames ??= new(StringComparer.Ordinal);
            alternateNames[remainingPaths[item.Index]] = item.Alternative;
            if (originalCount == 1)
            {
                string path = destination == null ? Path.Join(directory, item.Alternative) : SftpPath.Join(directory, item.Alternative);
                var label = Controls.Find("TransferToPath", true).Single();
                label.Text = CompactPath(path);
                label.AccessibleName = path;
                toolTip.SetToolTip(label, path);
            }
        }
        else
        {
            remainingPaths = remainingPaths.Where((_, index) => index != item.Index).ToArray();
            skipped++;
            Controls.Find("TransferItems", true).Single().Text = text.T("{0} items", originalCount - skipped);
        }
        conflict = null;
        closeButton.Text = closeButton.AccessibleName = text.T("Close");
        keepButton.Visible = skipButton.Visible = replaceButton.Visible = false;
        _ = RunTransferAsync();
    }

    private void RetryOrSaveCopy()
    {
        if (conflict == null) { _ = RunTransferAsync(); return; }
        // Only a single rejected replacement offers this action. Never retry an overwrite.
        replacements = null;
        retryButton.Text = retryButton.AccessibleName = text.T("Retry");
        ResolveConflict(keep: true);
    }

    private async Task RunTransferAsync()
    {
        if (phase is DialogPhase.Running or DialogPhase.Cancelling) return;

        phase = DialogPhase.Running;
        userCancelRequested = false;
        transferCts?.Dispose();
        transferCts = new CancellationTokenSource();

        var tracker = new SftpTransfer.TransferTracker { AlternateNames = alternateNames, Replacements = replacements, Remaining = remainingConflicts };

        copyButton.Visible = false;
        retryButton.Visible = false;
        closeButton.Visible = false;
        cancelButton.Visible = true;
        cancelButton.Enabled = true;
        errorPanel.Visible = false;
        progressPanel.Visible = true;
        statusLabel.Text = text.T("Preparing transfer...");
        detailLabel.Text = text.T("Checking files and folders...");
        rateLabel.Visible = false;
        startedCopy = 0;
        progressBar.SetProgress(null, indeterminate: true);
        AcceptButton = null;
        CancelButton = cancelButton;
        ActiveControl = cancelButton;
        PerformLayout();

        var progress = new Progress<SftpProgress>(ApplyProgress);
        try
        {
            await SftpTransfer.CopyCoreAsync(
                source, remainingPaths, destination, directory, progress, tracker, transferCts.Token);

            if (IsDisposed || Disposing) return;
            phase = DialogPhase.Confirm;
            skipped += tracker.Skipped?.Count ?? 0;
            if (skipped > 0)
            {
                ShowFinishedMessage(text.T("Transferred {0} · Skipped {1}", originalCount - skipped, skipped), isError: false, canRetry: false);
                closeButton.DialogResult = DialogResult.OK;
                return;
            }
            DialogResult = DialogResult.OK;
            Close();
        }
        catch (SftpTransfer.NameConflict duplicate)
        {
            if (IsDisposed || Disposing) return;
            phase = DialogPhase.Error;
            conflict = duplicate;
            bool canUpdate = duplicate.Backup != null;
            string Describe(SftpTransfer.VersionStamp stamp, SftpTransfer.VersionStamp other)
            {
                // SFTP v3 mtimes are whole seconds; do not imply finer remote precision.
                bool newer = stamp.ModifiedUtc.Ticks / TimeSpan.TicksPerSecond > other.ModifiedUtc.Ticks / TimeSpan.TicksPerSecond;
                return ExplorerPane.FormatSize(stamp.Size) + " · " + stamp.ModifiedUtc.ToLocalTime().ToString("G") +
                    (newer ? " · " + text.T("Newer") : "");
            }
            if (tracker.PlannedBytes is long bytes)
                Controls.Find("TransferItems", true).Single().Text = text.T("{0} items", remainingPaths.Count) + " · " + ExplorerPane.FormatSize(bytes);
            string message = canUpdate ? text.T("Incoming: {0}\nExisting: {1}\n\nBack up and replace: save the old file as {2}.\nKeep both: save the new file as {3}.",
                Describe(duplicate.Incoming!.Value, duplicate.Existing!.Value), Describe(duplicate.Existing.Value, duplicate.Incoming.Value), duplicate.Backup, duplicate.Alternative) :
                text.T("{0} already exists. Keep both to save the incoming item as {1}.", duplicate.Name, duplicate.Alternative);
            if (originalCount > 1)
            {
                int position = originalCount - remainingPaths.Count + duplicate.Index + 1;
                message = $"{position} / {originalCount}   " + (canUpdate ? duplicate.Name + "\n" : "") + message;
                applyToRemaining.Visible = position < originalCount && remainingConflicts == SftpTransfer.FileConflicts.Ask;
            }
            closeButton.Text = closeButton.AccessibleName = text.T("Cancel transfer");
            ShowFinishedMessage(message, isError: false, canRetry: false);
            replaceButton.Visible = canUpdate;
            skipButton.Visible = remainingPaths.Count > 1;
            keepButton.Visible = true;
        }
        catch (OperationCanceledException) when (userCancelRequested)
        {
            RecordAttemptOutcome(tracker);
            if (IsDisposed || Disposing) return;

            phase = DialogPhase.Cancelled;
            if (cumulativeCompletedItems == 0 && !anyPartialDirectoryCreated)
            {
                DialogResult = DialogResult.Cancel;
                Close();
                return;
            }

            ShowFinishedMessage(text.T("Transfer cancelled."), isError: false, canRetry: false);
        }
        catch (OperationCanceledException)
        {
            RecordAttemptOutcome(tracker);
            if (IsDisposed || Disposing) return;

            phase = DialogPhase.Error;
            ShowFinishedMessage(text.T("The server connection was closed."), isError: true, canRetry: false);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or SshException
            or ArgumentException or NotSupportedException or InvalidOperationException or System.Net.Sockets.SocketException or TimeoutException)
        {
            RecordAttemptOutcome(tracker);
            if (tracker.CompletedTopLevel > 0)
            {
                skipped += tracker.Skipped?.Count(i => i < tracker.CompletedTopLevel) ?? 0;
                remainingPaths = remainingPaths.Skip(tracker.CompletedTopLevel).ToArray();
            }

            if (IsDisposed || Disposing) return;

            phase = DialogPhase.Error;
            bool canRetry = replacements == null && SftpTransfer.CanRetry(error, source, destination, tracker, remainingPaths.Count);
            string message = error.Message switch
            {
                "An item with that name already exists." => text.T("An item with that name already exists."),
                "The file changed. Check both files again." => text.T(error.Message),
                "Symbolic links are not supported." or "Symbolic links and reparse points are not supported." => text.T("Remote links are not copied. Select regular files or folders."),
                "Cannot copy into the server trash." => text.T("Cannot copy into the server trash."),
                _ => string.IsNullOrWhiteSpace(error.Message) ? text.T("Transfer failed") : error.Message
            };
            if (tracker.UnsupportedReplacement is { } rejected)
            {
                message = text.T("The server does not support replacement. The target was not changed.") + "\n" + text.T("Backup: {0}", tracker.BackupPath!)
                    + "\n" + text.T("Keep this backup until you have checked the original. It will not be removed automatically.");
                if (originalCount == 1)
                {
                    conflict = rejected;
                    retryButton.Text = retryButton.AccessibleName = text.T("Save as {0}", rejected.Alternative);
                    retryButton.UseMnemonic = false;
                }
            }
            else if (tracker.BackupPath != null)
                message = text.T("The source was not changed. Check the target and backup before retrying the replacement.") + "\n" +
                    text.T("Backup: {0}", tracker.BackupPath) + "\n\n" + text.T("To save a separate copy, transfer again and choose Keep both.");
            ShowFinishedMessage(message, isError: true, canRetry: canRetry);
            if (conflict != null) retryButton.Visible = retryButton.Enabled = true;
        }
        finally
        {
            transferCts?.Dispose();
            transferCts = null;
        }
    }

    private void RecordAttemptOutcome(SftpTransfer.TransferTracker tracker)
    {
        if (tracker.TotalItems > 0)
            latestKnownTotalItems = cumulativeCompletedItems + tracker.TotalItems;
        cumulativeCompletedItems += tracker.CompletedItems;
        anyPartialDirectoryCreated |= tracker.CurrentTopLevelCreatedDirectory;
    }

    private void ApplyProgress(SftpProgress update)
    {
        if (IsDisposed || Disposing || phase != DialogPhase.Running) return;

        if (update.IsScanning)
        {
            statusLabel.Text = string.IsNullOrEmpty(update.CurrentName)
                ? text.T("Preparing transfer...")
                : update.CurrentName;
            detailLabel.Text = text.T("Checking files and folders...");
            progressBar.SetProgress(null, indeterminate: true);
            return;
        }

        statusLabel.Text = update.CurrentName;
        int? percentage = update.Percentage;
        progressBar.SetProgress(percentage, indeterminate: false);

        int shownCompleted = cumulativeCompletedItems + update.CompletedItems;
        int shownTotal = cumulativeCompletedItems + update.TotalItems;
        string itemsPart = shownTotal > 0 ? text.T("{0} of {1} items", shownCompleted, shownTotal) : "";

        if (update.TotalBytes is > 0)
        {
            string bytesPart = text.T("{0} / {1} ({2}%)",
                ExplorerPane.FormatSize(update.BytesTransferred),
                ExplorerPane.FormatSize(update.TotalBytes.Value),
                percentage ?? 0);
            detailLabel.Text = itemsPart.Length > 0 ? bytesPart + "  \u00B7  " + itemsPart : bytesPart;
            if (startedCopy == 0)
            {
                startedCopy = Stopwatch.GetTimestamp();
                string count = remainingPaths.Count == 1 ? text.T("1 item") : text.T("{0} items", remainingPaths.Count);
                var summary = Controls.Find("TransferItems", true).Single();
                summary.Text = count + " · " + ExplorerPane.FormatSize(update.TotalBytes.Value);
                summary.AccessibleName = text.T("Items") + ": " + summary.Text;
            }
            double seconds = Stopwatch.GetElapsedTime(startedCopy).TotalSeconds;
            if (seconds >= 0.5 && update.BytesTransferred > 0 && update.BytesTransferred < update.TotalBytes.Value)
            {
                double rate = update.BytesTransferred / seconds;
                double left = (update.TotalBytes.Value - update.BytesTransferred) / rate;
                if (left < TimeSpan.MaxValue.TotalSeconds)
                {
                    string remaining = left switch
                    {
                        <= 1 => text.T("1 second"),
                        < 60 => text.T("{0} seconds", Math.Ceiling(left)),
                        <= 60 => text.T("1 minute"),
                        _ => text.T("{0} minutes", Math.Ceiling(left / 60))
                    };
                    rateLabel.Text = text.T("{0}/s · about {1} remaining", ExplorerPane.FormatSize((long)Math.Max(1, rate)), remaining);
                    rateLabel.Visible = true;
                }
            }
            else rateLabel.Visible = false;
        }
        else
        {
            detailLabel.Text = itemsPart;
        }
    }

    private void ShowFinishedMessage(string message, bool isError, bool canRetry)
    {
        progressPanel.Visible = false;
        progressBar.SetProgress(null, indeterminate: false);
        errorPanel.Visible = true;
        errorLabel.Text = message;
        errorLabel.AccessibleName = message;
        errorLabel.ForeColor = isError ? Theme.ErrorText : Theme.Text;

        if (!isError && phase == DialogPhase.Confirm) partialLabel.Visible = false;
        else if (cumulativeCompletedItems > 0 && latestKnownTotalItems is > 0)
        {
            partialLabel.Text = text.T("{0} of {1} items were already copied. Original files were not changed.",
                cumulativeCompletedItems, latestKnownTotalItems.Value);
            partialLabel.AccessibleName = partialLabel.Text;
            partialLabel.Visible = true;
        }
        else if (anyPartialDirectoryCreated)
        {
            partialLabel.Text = text.T("A destination folder was created before the transfer stopped. Original files were not changed.");
            partialLabel.AccessibleName = partialLabel.Text;
            partialLabel.Visible = true;
        }
        else
        {
            partialLabel.Text = "";
            partialLabel.Visible = false;
        }

        copyButton.Visible = false;
        cancelButton.Visible = false;
        closeButton.Visible = true;
        closeButton.Enabled = true;
        retryButton.Visible = canRetry;
        retryButton.Enabled = canRetry;

        AcceptButton = canRetry ? retryButton : closeButton;
        CancelButton = closeButton;
        ActiveControl = canRetry ? retryButton : closeButton;
        PerformLayout();
    }

    private void RequestCancel()
    {
        if (phase == DialogPhase.Confirm)
        {
            DialogResult = DialogResult.Cancel;
            Close();
            return;
        }
        if (phase != DialogPhase.Running) return;

        phase = DialogPhase.Cancelling;
        userCancelRequested = true;
        DialogResult = DialogResult.None;
        cancelButton.Enabled = false;
        statusLabel.Text = text.T("Cancelling and cleaning up...");
        detailLabel.Text = "";
        progressBar.SetProgress(null, indeterminate: true);
        try { transferCts?.Cancel(); }
        catch (ObjectDisposedException) { }
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (phase == DialogPhase.Running)
        {
            e.Cancel = true;
            RequestCancel();
            return;
        }
        if (phase == DialogPhase.Cancelling)
        {
            e.Cancel = true;
            return;
        }
        if (DialogResult != DialogResult.OK) DialogResult = DialogResult.Cancel;
        base.OnFormClosing(e);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            toolTip.Dispose();
            endpointFont.Dispose();
            transferCts?.Dispose();
            transferCts = null;
        }
        base.Dispose(disposing);
    }

    private static string TitleFor(UiText text, SftpSite? source, SftpSite? destination) =>
        source is null && destination is not null ? text.T("Upload")
        : source is not null && destination is null ? text.T("Download")
        : source is not null && destination is not null && source != destination ? text.T("Copy between servers")
        : text.T("Copy");

    private static string EndpointLabel(UiText text, SftpSite? site) =>
        site is null ? text.T("Local") : text.T("Server · {0}", site.Profile.Alias);

    private static string SourcePathSummary(SftpSite? source, IReadOnlyList<string> paths)
    {
        if (paths.Count == 1) return paths[0];
        string names = string.Join(" · ", paths.Take(3).Select(path => source == null
            ? Path.GetFileName(Path.TrimEndingDirectorySeparator(path)) : SftpPath.Leaf(path)));
        if (paths.Count > 3) names += " …";
        string? Parent(string path) => source == null ? Path.GetDirectoryName(path) : SftpPath.Parent(path);
        string? parent = Parent(paths[0]);
        if (parent == null || !paths.All(p => string.Equals(Parent(p), parent,
            source == null ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal)))
            return string.Join(Environment.NewLine, paths.Take(3)) + (paths.Count > 3 ? " …" : "");
        return parent + Environment.NewLine + names;
    }

    // Theme-aware, DPI-scaled progress bar matching UpdateProgressBar's visual language.
    private sealed class TransferProgressBar : Control
    {
        private System.Windows.Forms.Timer? timer;
        private readonly Stopwatch clock = new();
        private double phase;
        private int? percentage;
        private bool indeterminate;

        internal TransferProgressBar(string accessibleName)
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer, true);
            AccessibleName = accessibleName;
            AccessibleRole = AccessibleRole.ProgressBar;
            Height = 12;
        }

        internal void SetProgress(int? value, bool indeterminate)
        {
            percentage = value;
            this.indeterminate = indeterminate;
            AccessibleDescription = value is { } pct ? pct + "%" : null;
            RefreshAnimation();
            Invalidate();
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            Height = (12 * DeviceDpi + 48) / 96;
            RefreshAnimation();
        }

        protected override void OnDpiChangedAfterParent(EventArgs e)
        {
            base.OnDpiChangedAfterParent(e);
            Height = (12 * DeviceDpi + 48) / 96;
            Invalidate();
        }

        protected override void OnVisibleChanged(EventArgs e)
        {
            base.OnVisibleChanged(e);
            RefreshAnimation();
        }

        private void RefreshAnimation()
        {
            if (!Visible || !indeterminate || !WindowsAnimationEnabled())
            {
                timer?.Stop();
                timer?.Dispose();
                timer = null;
                clock.Reset();
                phase = 0;
                Invalidate();
                return;
            }
            if (timer is not null) return;
            timer = new System.Windows.Forms.Timer { Interval = 33 };
            timer.Tick += (_, _) =>
            {
                phase = clock.Elapsed.TotalMilliseconds % 1400 / 1400;
                Invalidate();
            };
            clock.Restart();
            timer.Start();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            int barHeight = Math.Max(4, (6 * DeviceDpi + 48) / 96);
            var track = new Rectangle(0, (Height - barHeight) / 2, Width, barHeight);
            if (track.Width <= 0) return;

            using var bg = new SolidBrush(Theme.Border);
            e.Graphics.FillRectangle(bg, track);

            if (indeterminate)
            {
                if (timer is null)
                {
                    using var accent = new SolidBrush(Theme.Accent);
                    e.Graphics.FillRectangle(accent, track.X + track.Width / 3, track.Y, track.Width / 3, track.Height);
                    return;
                }
                double eased = phase * phase * (3 - 2 * phase);
                int bandWidth = Math.Max(24, Width / 3);
                int left = (int)Math.Round((Width + bandWidth) * eased) - bandWidth;
                var band = new Rectangle(left, track.Y, bandWidth, track.Height);
                var state = e.Graphics.Save();
                e.Graphics.SetClip(track);
                using var brush = new LinearGradientBrush(band, Theme.Border, Theme.Border, LinearGradientMode.Horizontal)
                {
                    InterpolationColors = new ColorBlend
                    {
                        Colors = [Theme.Border, Theme.Accent, Theme.Border],
                        Positions = [0f, 0.5f, 1f]
                    }
                };
                e.Graphics.FillRectangle(brush, band);
                e.Graphics.Restore(state);
                return;
            }

            if (percentage is not { } value || value <= 0) return;
            int filled = (int)Math.Round(Width * value / 100d);
            if (filled <= 0) return;
            using var fill = new SolidBrush(Theme.Accent);
            e.Graphics.FillRectangle(fill, new Rectangle(track.X, track.Y, filled, track.Height));
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                timer?.Dispose();
                timer = null;
                clock.Stop();
            }
            base.Dispose(disposing);
        }

        private static bool WindowsAnimationEnabled() =>
            !SystemParametersInfo(0x1042, 0, out bool enabled, 0) || enabled;

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool SystemParametersInfo(
            uint action,
            uint parameter,
            [MarshalAs(UnmanagedType.Bool)] out bool value,
            uint flags);
    }
}
