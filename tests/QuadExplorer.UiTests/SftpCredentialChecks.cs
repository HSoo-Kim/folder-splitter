using System.Runtime.ExceptionServices;
using System.Text;
using QuadExplorer;

internal static partial class Program
{
    private const string CredentialPrompt = "SftpSecretPrompt";
    private const string CredentialTrust = "SftpHostKeyTrustDialog";
    private const string CredentialEditor = "SftpProfileDialog";
    private const string CredentialMessageBox = "#32770";

    private static async Task ServerCredentialChecks(MainForm form, UiText ui, string root, string tree,
        SftpProfile pinnedSource, string password, Action<string, Form?> capture)
    {
        string passphrase = Environment.GetEnvironmentVariable("FS_QA_SFTP_PASSPHRASE")
            ?? throw new InvalidOperationException("The loopback fixture must supply an encrypted key and passphrase.");
        string id = Guid.NewGuid().ToString("N");
        string session = Path.Join(root, $"credentials-{id}.json");
        string separateSession = Path.Join(root, $"credentials-other-{id}.json");
        string wrongPin = "SHA256:" + Convert.ToBase64String(new byte[32]).TrimEnd('=');
        string stale = (password[0] == '0' ? "1" : "0") + password[1..];
        var pinned = pinnedSource with { Alias = "Auth-" + id, KeyFile = "", IndexEnabled = false, SearchPaths = "" };
        var unpinned = pinned with { Fingerprint = "" };
        var mismatch = pinned with { Alias = "Mismatch-" + id, Fingerprint = wrongPin };
        var rotated = mismatch with { Fingerprint = pinned.Fingerprint };
        var encrypted = pinned with { Alias = "Key-" + id, User = "qa-encrypted", KeyFile = Path.Join(tree, "encrypted.key") };
        var scoped = pinned with { StartPath = "/many", SearchPaths = "/projects" };
        var changed = scoped with { User = "qa-changed" };
        SftpProfileStore.Save(session, [unpinned, mismatch, encrypted]);
        SftpProfileStore.Save(separateSession, [pinned]);

        using var first = new SftpWorkspace(session, null);
        using var separate = new SftpWorkspace(separateSession, null);
        var credentials = first.Credentials;
        bool complete = false;
        try
        {
            Check(HasCredential(credentials, unpinned, null) && !credentials.TrySave(unpinned, password),
                "An unverified SFTP profile cannot store a Windows credential");
            Check(HasCredential(credentials, pinned, null), "The isolated pinned SFTP credential starts absent");

            var refused = await RunCredentialDialogs(form, "reject first trust", () => first.ConnectAsync(form, ui, unpinned),
                Secret(password, true, "credential-initial-prompt"), Trust(accept: false));
            Check(refused is null && first.Find(pinned.Alias) == unpinned && HasCredential(credentials, pinned, null),
                "Cancelling first trust does not save the host pin or the opted-in credential");

            var rejected = await RunCredentialDialogs(form, "reject first sign-in", () => first.ConnectAsync(form, ui, unpinned),
                Secret(stale, true), Trust(accept: true), new CredentialDialog(CredentialMessageBox));
            Check(rejected is null && first.Find(pinned.Alias) == unpinned && HasCredential(credentials, pinned, null),
                "Accepting first trust without successful authentication does not save the host pin or credential");

            using (File.Open(SftpProfileStore.SidecarPath(session), FileMode.Open, FileAccess.Read, FileShare.Read))
            {
                var blockedSave = await RunCredentialDialogs(form, "profile commit refused", () => first.ConnectAsync(form, ui, unpinned),
                    Secret(password, true), Trust(accept: true), new CredentialDialog(CredentialMessageBox));
                Check(blockedSave == null && first.Find(pinned.Alias) == unpinned && HasCredential(credentials, pinned, null),
                    "A failed pin-file commit cannot leave an orphaned Windows credential");
            }

            var opened = await RunCredentialDialogs(form, "accept first sign-in", () => first.ConnectAsync(form, ui, unpinned),
                Secret(password, true), Trust(accept: true));
            Check(opened is { IsConnected: true } && opened.Profile == pinned && first.Find(pinned.Alias) == pinned
                && HasCredential(credentials, pinned, password), "A successful opted-in first sign-in saves the verified pin and password");
            first.Disconnect(pinned.Alias);

            using var workspace = new SftpWorkspace(session, null);
            Check(workspace.Find(pinned.Alias) == pinned && HasCredential(workspace.Credentials, pinned, password),
                "A new workspace can reload the verified pin and its saved Windows credential");
            var reconnected = await RunCredentialDialogs(form, "saved password reconnect", () => workspace.ConnectAsync(form, ui, pinned));
            Check(reconnected is { IsConnected: true }, "The saved password reconnects to the pinned host without any prompt");
            workspace.Disconnect(pinned.Alias);

            Check(HasCredential(separate.Credentials, pinned, null)
                && separate.Credentials.TrySave(pinned, stale) && HasCredential(separate.Credentials, pinned, stale)
                && HasCredential(credentials, pinned, password), "The same SFTP identity in two sessions has independent credentials");
            foreach (var (label, profile) in new (string, SftpProfile)[]
            {
                ("alias", pinned with { Alias = "Separate-" + id }),
                ("host", pinned with { Host = "localhost" }),
                ("port", pinned with { Port = pinned.Port == 65535 ? 65534 : pinned.Port + 1 }),
                ("user", pinned with { User = pinned.User.ToUpperInvariant() }),
                ("key file", pinned with { KeyFile = encrypted.KeyFile }),
                ("host pin", pinned with { Fingerprint = wrongPin }),
            })
                Check(HasCredential(credentials, profile, null), $"A different SFTP {label} cannot read the stored password");

            const int maxCodeUnits = 1280;
            string maximum = new string('한', maxCodeUnits - 3) + "\u0301😀";
            Check(credentials.TrySave(pinned, maximum) && HasCredential(credentials, pinned, maximum),
                "Windows credentials round-trip Unicode at the maximum UTF-16 size");
            Check(!credentials.TrySave(pinned, maximum + "é") && HasCredential(credentials, pinned, maximum),
                "One extra UTF-16 code unit is rejected without overwriting the previous credential");
            Check(credentials.TrySave(pinned, "") && HasCredential(credentials, pinned, ""),
                "An empty saved passphrase is distinct from an absent credential");
            Check(credentials.TrySave(pinned, password) && await SaveProfile(scoped)
                && workspace.Find(scoped.Alias) == scoped && HasCredential(credentials, scoped, password),
                "Changing start folder and search scope preserves the saved password");

            var cancelled = await RunCredentialDialogs(form, "cancel forgetting", EditProfile, Forget(save: false));
            Check(cancelled is null && HasCredential(credentials, scoped, password), "Cancelling settings leaves the checked forget action unapplied");
            var edited = await RunCredentialDialogs(form, "save forgetting", EditProfile, Forget(save: true));
            Check(edited == scoped && HasCredential(credentials, scoped, null), "Saving Forget removes the Windows credential without changing the profile");
            await RunCredentialDialogs(form, "settings with no credential", EditProfile, new CredentialDialog(CredentialEditor, dialog =>
            {
                Check(dialog.Controls.Find("SftpForgetSecret", true).Length == 0, "Settings offers no Forget action for an absent credential");
                CredentialControl<Button>(dialog, "SftpCancel").PerformClick();
            }));

            Check(credentials.TrySave(scoped, stale), "An isolated stale password is available for the rejected sign-in check");
            var aborted = await RunCredentialDialogs(form, "cancel stale-password fallback", () => workspace.ConnectAsync(form, ui, scoped),
                Secret(null, false, "credential-stale-prompt", CheckStaleRemoved));
            Check(aborted is null && workspace.Find(scoped.Alias) == scoped && HasCredential(credentials, scoped, null),
                "Cancelling the single fresh prompt leaves the stale credential absent");

            Check(credentials.TrySave(scoped, stale), "An isolated stale password is available for the failed manual retry check");
            var failedManual = await RunCredentialDialogs(form, "reject stale-password fallback", () => workspace.ConnectAsync(form, ui, scoped),
                Secret(stale, true, beforeSubmit: CheckStaleRemoved), new CredentialDialog(CredentialMessageBox));
            Check(failedManual is null && HasCredential(credentials, scoped, null),
                "A rejected fresh password is not saved and does not reopen the prompt");

            Check(credentials.TrySave(scoped, stale), "An isolated stale password is available for the manual retry check");
            var manual = await RunCredentialDialogs(form, "manual stale-password fallback", () => workspace.ConnectAsync(form, ui, scoped),
                Secret(password, false, beforeSubmit: CheckStaleRemoved));
            Check(manual is { IsConnected: true, Root: "/many" } && HasCredential(credentials, scoped, null),
                "A single successful fresh password attempt honors the default opt-out");
            workspace.Disconnect(scoped.Alias);

            Check(credentials.TrySave(mismatch, password), "An isolated password is available for the wrong-pin check");
            string connectionLog = Path.Join(tree, "credential-connections.log");
            long attemptsBefore = new FileInfo(connectionLog).Length;
            var blocked = await RunCredentialDialogs(form, "saved password with a host mismatch", () => workspace.ConnectAsync(form, ui, mismatch),
                new CredentialDialog(CredentialTrust, dialog =>
                {
                    Check(dialog.Controls.Find("SftpHostKeyTrust", true).Length == 0
                        && CredentialControl<TextBox>(dialog, "SftpHostKeySaved").Text == wrongPin
                        && CredentialControl<TextBox>(dialog, "SftpHostKeyFingerprint").Text == pinned.Fingerprint,
                        "A saved password does not expose a trust override after a host key mismatch");
                    capture("credential-mismatched-pin", dialog);
                    CredentialControl<Button>(dialog, "SftpHostKeyCancel").PerformClick();
                }));
            Check(blocked is null && workspace.Find(mismatch.Alias) == mismatch && HasCredential(credentials, mismatch, password)
                && new FileInfo(connectionLog).Length == attemptsBefore + 1,
                "A mismatch neither retries the connection nor treats the stored password as stale");

            var abortedRotation = await RunCredentialDialogs(form, "cancel pin rotation",
                () => workspace.ConnectAsync(form, ui, rotated, mismatch), Secret(null, false));
            Check(abortedRotation == null && workspace.Find(mismatch.Alias) == mismatch && HasCredential(credentials, mismatch, password),
                "Cancelling a key rotation preserves both the original pin and its credential");
            var newSite = await RunCredentialDialogs(form, "rotate without storing",
                () => workspace.ConnectAsync(form, ui, rotated, mismatch), Secret(password, false));
            Check(newSite?.IsConnected == true && workspace.Find(rotated.Alias) == rotated
                && HasCredential(credentials, mismatch, null) && HasCredential(credentials, rotated, null),
                "A successful host key rotation requires manual authentication and never transfers the old credential");
            workspace.Disconnect(rotated.Alias);

            var keySite = await RunCredentialDialogs(form, "encrypted key sign-in", () => workspace.ConnectAsync(form, ui, encrypted),
                Secret(passphrase, true, "credential-encrypted-key", () =>
                    Check(HasCredential(credentials, encrypted, null), "The encrypted key has no saved passphrase before sign-in")));
            Check(keySite is { IsConnected: true } && HasCredential(credentials, encrypted, passphrase),
                "Successful SFTP authentication with an encrypted private key saves its opted-in passphrase");
            workspace.Disconnect(encrypted.Alias);
            var keyReconnect = await RunCredentialDialogs(form, "saved key passphrase reconnect", () => workspace.ConnectAsync(form, ui, encrypted));
            Check(keyReconnect is { IsConnected: true }, "The saved passphrase unlocks the encrypted private key without a prompt");
            workspace.Disconnect(encrypted.Alias);

            Check(credentials.TrySave(encrypted, stale), "The disposable encrypted key can exercise passphrase changes");
            var renewed = await RunCredentialDialogs(form, "expired key passphrase", () => workspace.ConnectAsync(form, ui, encrypted),
                Secret(passphrase, true, beforeSubmit: () => Check(HasCredential(credentials, encrypted, null),
                    "A rejected saved passphrase is removed before asking again")));
            Check(renewed is { IsConnected: true } && HasCredential(credentials, encrypted, passphrase),
                "The corrected passphrase replaces the rejected one only after a successful connection");
            workspace.Disconnect(encrypted.Alias);

            string sidecar = File.ReadAllText(SftpProfileStore.SidecarPath(session));
            Check(!sidecar.Contains(password, StringComparison.Ordinal) && !sidecar.Contains(stale, StringComparison.Ordinal)
                && !sidecar.Contains(passphrase, StringComparison.Ordinal), "The profile sidecar contains no SFTP sign-in secrets");
            Check(credentials.TrySave(scoped, password) && await SaveProfile(changed)
                && workspace.Find(changed.Alias) == changed && HasCredential(credentials, scoped, null) && HasCredential(credentials, changed, null),
                "Changing the sign-in identity removes the old credential without transferring it to the new identity");
            Check(credentials.TrySave(changed, password) && await SaveProfile(changed, remove: true)
                && workspace.Find(changed.Alias) is null && HasCredential(credentials, changed, null),
                "Removing the SFTP profile removes its saved credential");
            complete = true;

            Task<SftpProfile?> EditProfile() => Task.FromResult(SftpProfileDialog.Edit(form, ui, scoped, workspace));
            Task<bool> SaveProfile(SftpProfile profile, bool remove = false) => RunCredentialDialogs(form,
                remove ? "remove test profile" : "save test profile", () => Task.FromResult(workspace.Save(form, ui, profile, remove)));
            void CheckStaleRemoved() => Check(HasCredential(credentials, scoped, null),
                "The rejected Windows credential is removed before the blank manual prompt takes input");
        }
        finally
        {
            bool removed = separate.Credentials.TryDelete(pinned);
            foreach (var profile in new[] { unpinned, pinned, scoped, changed, mismatch, rotated, encrypted })
                removed &= credentials.TryDelete(profile);
            if (!removed)
            {
                const string error = "Could not remove every isolated SFTP test credential from Windows Credential Manager.";
                if (complete) throw new InvalidOperationException(error);
                Console.Error.WriteLine(error);
            }
        }

        CredentialDialog Secret(string? secret, bool remember, string? label = null, Action? beforeSubmit = null) =>
            new(CredentialPrompt, dialog =>
            {
                var input = CredentialControl<TextBox>(dialog, "SftpSecretInput");
                var optIn = CredentialControl<CheckBox>(dialog, "SftpRememberSecret");
                Check(input.UseSystemPasswordChar && input.TextLength == 0 && optIn.Visible && optIn.Enabled && !optIn.Checked,
                    "A fresh SFTP sign-in masks input, starts blank and defaults to not remembering");
                if (label is not null) capture(label, dialog);
                beforeSubmit?.Invoke();
                if (secret is null)
                {
                    CredentialControl<Button>(dialog, "SftpSecretCancel").PerformClick();
                    return;
                }
                optIn.Checked = remember;
                input.Text = secret;
                CredentialControl<Button>(dialog, "SftpSecretConnect").PerformClick();
            });

        CredentialDialog Trust(bool accept) => new(CredentialTrust, dialog =>
        {
            Check(CredentialControl<TextBox>(dialog, "SftpHostKeyFingerprint").Text == pinned.Fingerprint
                && first.Find(pinned.Alias) == unpinned && HasCredential(credentials, pinned, null),
                "The independently verified host pin and remembered password are not saved before SFTP authentication");
            CredentialControl<Button>(dialog, accept ? "SftpHostKeyTrust" : "SftpHostKeyCancel").PerformClick();
        });

        CredentialDialog Forget(bool save) => new(CredentialEditor, dialog =>
        {
            var forget = CredentialControl<CheckBox>(dialog, "SftpForgetSecret");
            Check(forget.Visible && forget.Enabled && !forget.Checked, "Settings offers an initially unchecked Forget action for a saved credential");
            forget.Checked = true;
            if (save) capture("credential-forget-checked", dialog);
            CredentialControl<Button>(dialog, save ? "SftpSave" : "SftpCancel").PerformClick();
        });
    }

    private static bool HasCredential(SftpCredentials credentials, SftpProfile profile, string? expected) =>
        credentials.TryRead(profile, out string? actual) && actual == expected;

    private static T CredentialControl<T>(Form dialog, string name) where T : Control =>
        dialog.Controls.Find(name, true).OfType<T>().Single();

    private readonly record struct CredentialDialog(string Name, Action<Form>? Interact = null);

    private static async Task<T> RunCredentialDialogs<T>(Form owner, string flow, Func<Task<T>> run, params CredentialDialog[] steps)
    {
        nint ownerHandle = owner.Handle;
        uint thread = GetCurrentThreadId();
        var windowClass = new StringBuilder(32);
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        using var timer = new System.Windows.Forms.Timer { Interval = 15 };
        int next = 0;
        ExceptionDispatchInfo? failure = null;

        bool OwnedByFixture(nint window)
        {
            while ((window = GetWindowOwner(window, 4)) != 0) // GW_OWNER
                if (window == ownerHandle) return true;
            return false;
        }

        (Form? Managed, nint Handle) FindModal()
        {
            nint native = 0;
            EnumThreadWindows(thread, (window, _) =>
            {
                if (!DemoIsVisible(window) || !OwnedByFixture(window)) return true;
                windowClass.Clear();
                GetClassName(window, windowClass, windowClass.Capacity);
                if (windowClass.ToString() != CredentialMessageBox) return true;
                native = window;
                return false;
            }, 0);
            if (native != 0) return (null, native);
            var managed = Application.OpenForms.Cast<Form>().LastOrDefault(dialog =>
                dialog.Modal && dialog.Visible && OwnedByFixture(dialog.Handle));
            return (managed, managed?.Handle ?? 0);
        }

        static void Dismiss(Form? dialog, nint handle)
        {
            if (dialog is not null && !dialog.IsDisposed) dialog.Close();
            else if (handle != 0) PostMessage(handle, 0x0010, 0, 0); // WM_CLOSE
        }

        timer.Tick += (_, _) =>
        {
            var (dialog, handle) = FindModal();
            if (handle == 0) return;
            if (deadline.IsCancellationRequested || failure is not null)
            {
                Dismiss(dialog, handle);
                return;
            }

            string name = dialog?.Name ?? CredentialMessageBox;
            try
            {
                if (next >= steps.Length || steps[next].Name != name)
                    throw new InvalidOperationException($"{flow}: unexpected dialog {name}.");
                var step = steps[next++];
                if (dialog is null) Dismiss(null, handle);
                else step.Interact!(dialog);
            }
            catch (Exception ex)
            {
                failure = ExceptionDispatchInfo.Capture(ex);
                Dismiss(dialog, handle);
            }
        };
        timer.Start();
        try
        {
            T result = await run().WaitAsync(deadline.Token);
            failure?.Throw();
            if (deadline.IsCancellationRequested) throw new OperationCanceledException(deadline.Token);
            if (next != steps.Length)
                throw new InvalidOperationException($"{flow}: expected dialog {steps[next].Name} did not appear.");
            return result;
        }
        catch (OperationCanceledException) when (deadline.IsCancellationRequested)
        {
            var (dialog, handle) = FindModal();
            Dismiss(dialog, handle);
            failure?.Throw();
            throw new TimeoutException($"{flow}: the SFTP credential operation did not finish.");
        }
    }
}
