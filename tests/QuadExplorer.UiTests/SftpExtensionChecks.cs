using QuadExplorer;

internal static partial class Program
{
    private static async Task ServerExtensionChecks(MainForm form, ExplorerPane pane, SftpSite site,
        string tree, Action<string, Form?> capture)
    {
        const string directory = "/extension-filters";
        const string alpha = "Alpha report.PDF", beta = "BETA REPORT.PpT", gamma = "Gamma RePoRt.pPtX";
        const string archive = "Archive report.pdf.zip", data = "Data report.CsV", other = "Other.PDF";
        const string readme = "README", profile = ".profile", secret = ".secret.Env", folder = "Folder report.pdf";
        var disk = Directory.CreateDirectory(Path.Join(tree, "source", directory[1..])).FullName;
        Directory.CreateDirectory(Path.Combine(disk, folder));
        Directory.CreateDirectory(Path.Combine(disk, ".shadow.csv"));
        foreach (var (name, size) in new[] { (alpha, 9), (beta, 2), (gamma, 7), (archive, 1), (data, 3), (other, 5),
                     (readme, 4), (profile, 6), (secret, 8) })
            File.WriteAllBytes(Path.Combine(disk, name), new byte[size]);

        var ui = new UiText();
        string path = new SftpPath(site.Profile.Alias, directory).ToString();
        string ledger = Path.Combine(tree, "extension-requests.log");
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(8));
        pane.AddTab(path, countVisit: false);
        var browser = pane.ActiveRemote!;
        int primaryIndex = pane.SelectedIndex;
        await Ready(browser);
        var list = (ListView)browser.DropSurface;
        var field = Descendants(pane).OfType<ToolStrip>().SelectMany(bar => bar.Items.OfType<ToolStripTextBox>())
            .Single(box => box.AccessibleName == $"Pane {pane.PaneNumber} filter");

        async Task Ready(SftpBrowser view)
        {
            while (!view.CanTransfer) await Task.Delay(10, deadline.Token);
        }
        // Virtual ListView rows are retrieved by index, not by enumerating Items.
        string[] Rows() => Enumerable.Range(0, list.VirtualListSize).Select(i => ((SftpEntry)list.Items[i].Tag!).Name).ToArray();
        bool HasRows(params string[] names) => Rows().ToHashSet(StringComparer.Ordinal).SetEquals(names);
        bool HasSelection(params string[] names) => browser.SelectedEntries().Select(item => item.Name)
            .ToHashSet(StringComparer.Ordinal).SetEquals(names);
        void Select(params string[] names)
        {
            list.SelectedIndices.Clear();
            for (int i = 0; i < list.Items.Count; i++)
                if (list.Items[i].Tag is SftpEntry entry && names.Contains(entry.Name)) list.SelectedIndices.Add(i);
            if (list.SelectedIndices.Count != names.Length) throw new InvalidOperationException("Missing rows: " + string.Join(", ", names));
            list.Items[list.SelectedIndices[0]].Focused = true;
            browser.FocusFiles();
        }
        void Query(string value)
        {
            var remote = pane.ActiveRemote!;
            remote.FocusFiles();
            if (field.Visible)
            {
                TgKey(remote.DropSurface, Keys.Control | Keys.F);
                if (!field.TextBox.Focused) throw new InvalidOperationException("Ctrl+F did not focus the folder filter");
                field.Text = value;
                TgKey(field.TextBox, Keys.Enter);
            }
            else
            {
                bool entered = false;
                form.BeginInvoke(() =>
                {
                    var dialog = Application.OpenForms.Cast<Form>().SingleOrDefault(window => window.AccessibleName == "Folder filter");
                    if (dialog == null) return;
                    Descendants(dialog).OfType<TextBox>().Single(box => box.AccessibleName == "Folder filter input").Text = value;
                    ((Button)dialog.AcceptButton!).PerformClick();
                    entered = true;
                });
                TgKey(remote.DropSurface, Keys.Control | Keys.F);
                if (!entered) throw new InvalidOperationException("Ctrl+F did not open the folder filter");
            }
        }
        void Menu(string key)
        {
            string label = ui.T(key);
            list.ContextMenuStrip!.Show(list, new Point(16, 20));
            var menu = TgVisibleMenu(label);
            var action = menu.Items.OfType<ToolStripMenuItem>().Single(item => item.Text == label);
            if (!action.Enabled) throw new InvalidOperationException("Unavailable: " + label);
            action.PerformClick();
            menu.Close();
        }
        async Task<string[]> Requests()
        {
            // Wait behind any application requests already queued on this site. This STAT
            // is not in the scoped ledger, and the fixture folder is outside the index root.
            await site.UseAsync(client => client.GetAttributes("/"), deadline.Token);
            return File.ReadAllLines(ledger);
        }

        string[] before = await Requests();
        Check(before.Contains("list"), "Loopback ledger observes the initial extension directory listing");
        nint header = SendMessage(list.Handle, 0x101F, 0, 0); // LVM_GETHEADER
        var sizeColumn = new HeaderRect();
        HeaderItemRect(header, 0x1207, 1, ref sizeColumn); // HDM_GETITEMRECT
        nint sizePoint = ((sizeColumn.Bottom / 2) << 16) | ((sizeColumn.Left + sizeColumn.Right) / 2);
        SendMessage(header, 0x201, 1, sizePoint);
        SendMessage(header, 0x202, 0, sizePoint);
        Select(alpha, gamma, readme);
        Query("rePOrt EXt:.pdf,PPT,pPtX");
        Check(Rows().SequenceEqual([alpha, gamma, beta]) && HasSelection(alpha, gamma),
            "Ctrl+F uses case-insensitive exact suffixes, skips dotted folders and retains size sort and visible selections");
        capture("extension-filter", null);
        var inventory = browser.GetExtensionInventory();
        Check(inventory.Total == 7 && inventory.Counts.Count == 6 && inventory.Counts.GetValueOrDefault("pdf") == 2 &&
            inventory.Counts.GetValueOrDefault("") == 1 && !inventory.Counts.ContainsKey("env"),
            "Server extension counts cover the loaded folder, not the filter, hidden names or dotted directories");
        browser.FocusFiles();
        TgKey(list, Keys.Control | Keys.Shift | Keys.F);
        var picker = Application.OpenForms["ExtensionPicker"] ?? throw new InvalidOperationException("Extension picker did not open");
        var choices = Descendants(picker).OfType<CheckedListBox>().Single(box => box.Name == "ExtensionChoices");
        int Choice(string label) => Enumerable.Range(0, choices.Items.Count)
            .Single(i => choices.Items[i]!.ToString()!.StartsWith(label + " ", StringComparison.Ordinal));
        int pdf = Choice("PDF"), zip = Choice("ZIP");
        Check(choices.GetItemChecked(pdf) && !choices.GetItemChecked(zip) &&
            choices.Items[pdf]!.ToString()!.EndsWith("(2)", StringComparison.Ordinal),
            "Server picker shows loaded counts and the checked value from Ctrl+F");
        capture("server-extension-picker", picker);
        choices.SetItemChecked(pdf, false);
        choices.SetItemChecked(zip, true);
        Check(Rows().SequenceEqual([gamma, beta, archive]) && HasSelection(gamma),
            "Checking and unchecking suffixes in the server picker updates real rows without replacing name fragments");
        picker.Close();
        Query("REPORT alpha ext:pdf,ppt,pptx");
        Check(HasRows(alpha), "Server filter combines two ordinary name fragments with extension alternatives");
        Query("report ext:pdf,ppt,pptx -ext:.PpTx");
        Check(HasRows(alpha, beta), "Server extension exclusion wins over an inclusion of the same type");
        Query("report -ext:CSV");
        Check(HasRows(alpha, beta, gamma, archive, folder), "Exclude-only keeps folders and tests the final suffix rather than a substring");
        Select(alpha);
        Menu("Show only this extension");
        Check(HasRows(alpha) && HasSelection(alpha), "Server single-file menu replaces exclusions without discarding the name filter");
        Menu("Exclude this extension");
        Check(HasRows(beta, gamma, archive, data, folder) && !browser.HasSelection,
            "Server single-file exclude clears the hidden selection and keeps matching folders");
        Query("report");
        Select(alpha, beta, folder);
        Menu("Show only selected extensions");
        Check(HasRows(alpha, beta) && HasSelection(alpha, beta), "Server multi-row menu ignores folders and retains surviving file selections");
        Menu("Exclude selected extensions");
        Check(HasRows(gamma, archive, data, folder), "Server multi-row exclude replaces the previous extension inclusions");
        Query("");
        Select(readme);
        Menu("Show only this extension");
        Check(HasRows(readme) && HasSelection(readme), "The file menu can filter for files with no extension");
        TgKey(list, Keys.Control | Keys.Shift | Keys.OemPeriod);
        inventory = browser.GetExtensionInventory();
        Check(HasRows(readme, profile) && HasSelection(readme) && inventory.Total == 9 &&
            inventory.Counts.GetValueOrDefault("") == 2 && inventory.Counts.GetValueOrDefault("env") == 1 &&
            inventory.Counts.GetValueOrDefault("csv") == 1,
            "Showing hidden server items updates extensionless rows and counts without counting hidden directories as files");
        Select(profile);
        TgKey(list, Keys.Control | Keys.Shift | Keys.OemPeriod);
        Check(HasRows(readme) && !browser.HasSelection && browser.GetExtensionInventory().Total == 7,
            "Hiding dotfiles restores counts and does not retarget the selection");
        Check((await Requests()).SequenceEqual(before), "Typing, inventory, sort, selection menus and dotfile changes send no SFTP browse requests");

        Query("ext:pdf");
        pane.AddTab(path, countVisit: false);
        var sibling = pane.ActiveRemote!;
        int siblingIndex = pane.SelectedIndex;
        await Ready(sibling);
        before = await Requests();
        Check(pane.FilterBoxText.Length == 0 && sibling.ItemCount == 8, "A new tab for the same SFTP folder starts unfiltered");
        Query("ext:csv");
        pane.SelectTab(primaryIndex);
        Check(pane.FilterBoxText == "ext:pdf" && HasRows(alpha, other), "Returning to a server tab restores its own query and rows");
        pane.SelectTab(siblingIndex);
        Check(pane.FilterBoxText == "ext:csv" && sibling.ItemCount == 1 && (await Requests()).SequenceEqual(before),
            "Each loaded server tab keeps its independent filter without fetching its folder on switch");
        pane.CloseTab(siblingIndex, remember: false);

        Query("ext:pdf,ppt,pptx");
        Select(alpha, gamma);
        const string added = "New document.PDF";
        File.WriteAllBytes(Path.Combine(disk, added), new byte[10]);
        TgKey(list, Keys.F5);
        await Ready(browser);
        Check(browser.FilterText == "ext:pdf,ppt,pptx" && Rows().SequenceEqual([added, alpha, gamma, other, beta]) &&
            HasSelection(alpha, gamma) && browser.GetExtensionInventory().Counts.GetValueOrDefault("pdf") == 3,
            "F5 fetches new metadata but preserves the extension query, multi-selection and sort, and updates the inventory");
        await browser.LoadAsync(site, directory, alpha);
        Check(browser.FilterText == "ext:pdf,ppt,pptx" && HasSelection(alpha), "Revealing a matching file does not clear the filter");
        await browser.LoadAsync(site, directory, data);
        Check(pane.FilterBoxText.Length == 0 && HasSelection(data), "Revealing an exact file hidden by its extension clears the filter");
        Query("ext:pdf");
        using var resumeRequests = new ManualResetEventSlim();
        var hold = site.UseAsync(_ =>
        {
            resumeRequests.Wait(deadline.Token);
            return true;
        }, deadline.Token);
        var revealing = browser.LoadAsync(site, directory, data);
        try
        {
            pane.FilterBoxText = "ext:ppt";
            pane.ApplyFilter();
        }
        finally { resumeRequests.Set(); }
        await hold;
        await revealing;
        Check(pane.FilterBoxText == "ext:ppt" && HasRows(beta) && !browser.HasSelection,
            "An in-flight server reveal does not overwrite a newer query");
        await browser.LoadAsync(site, directory + "/" + folder);
        Check(pane.FilterBoxText.Length == 0 && list.Items.Count == 0 && browser.GetExtensionInventory().Total == 0,
            "Server folder navigation resets the query and never leaks the previous inventory");
        pane.CloseTab(primaryIndex, remember: false);
    }
}
