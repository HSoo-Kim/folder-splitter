using System.ComponentModel;
using System.Runtime.ExceptionServices;
using System.Security.Cryptography;
using System.Text;
using Renci.SshNet;
using Renci.SshNet.Common;

namespace QuadExplorer;

internal static class SftpConnector
{
    private static readonly TimeSpan DefaultConnectTimeout = TimeSpan.FromSeconds(30);
    private static readonly TimeSpan InteractiveTrustTimeout = TimeSpan.FromSeconds(120);
    private static readonly TimeSpan OperationTimeout = TimeSpan.FromSeconds(15);

    internal static async Task<SftpSite?> ConnectAsync(IWin32Window owner, UiText text, SftpProfile profile, CancellationToken token,
        Action? requestEdit = null, SftpCredentials? credentials = null, Action<string>? remember = null)
    {
        ArgumentNullException.ThrowIfNull(owner);
        ArgumentNullException.ThrowIfNull(text);
        ArgumentNullException.ThrowIfNull(profile);
        SftpProfileStore.ValidateProfile(profile);
        token.ThrowIfCancellationRequested();

        // Capture the WinForms UI synchronization context up front and fail closed if unavailable.
        var uiContext = SynchronizationContext.Current as WindowsFormsSynchronizationContext
            ?? throw new InvalidOperationException("SFTP connection prompts require an active Windows Forms UI context.");
        if (owner is Control ownerControl)
        {
            if (ownerControl.IsDisposed || ownerControl.Disposing)
                throw new ObjectDisposedException(nameof(owner));
            if (ownerControl.InvokeRequired)
                throw new InvalidOperationException("SFTP connection prompts must run on the UI thread.");
        }

        bool userCancelledTrust = false;

        bool TrustNewFingerprint(string fingerprint, string algorithm)
        {
            if (token.IsCancellationRequested)
            {
                userCancelledTrust = true;
                return false;
            }
            if (owner is Control control && (control.IsDisposed || control.Disposing || !control.IsHandleCreated))
                return false;

            var decision = new TaskCompletionSource<(bool Accepted, bool Cancelled)>(
                TaskCreationOptions.RunContinuationsAsynchronously);
            try
            {
                uiContext.Post(_ =>
                {
                    bool accepted = false;
                    bool cancelled = false;
                    try
                    {
                        if (token.IsCancellationRequested)
                        {
                            cancelled = true;
                            return;
                        }
                        if (owner is Control c && (c.IsDisposed || c.Disposing || !c.IsHandleCreated))
                            return;

                        using var dialog = new HostKeyTrustDialog(owner, text, profile, fingerprint, algorithm);
                        using var cancelRegistration = RegisterDialogCancel(uiContext, dialog, token);
                        if (token.IsCancellationRequested)
                        {
                            cancelled = true;
                            return;
                        }
                        if (dialog.ShowDialog(owner) == DialogResult.OK && !token.IsCancellationRequested)
                            accepted = true;
                        else
                            cancelled = true;
                    }
                    catch
                    {
                        accepted = false;
                    }
                    finally
                    {
                        decision.TrySetResult((accepted, cancelled));
                    }
                }, null);
            }
            catch (InvalidAsynchronousStateException)
            {
                return false;
            }
            catch (ObjectDisposedException)
            {
                return false;
            }

            try
            {
                (bool accepted, bool cancelled) = decision.Task.WaitAsync(token).GetAwaiter().GetResult();
                if (cancelled)
                    userCancelledTrust = true;
                return accepted;
            }
            catch (OperationCanceledException)
            {
                userCancelledTrust = true;
                return false;
            }
        }

        TimeSpan timeout = string.IsNullOrEmpty(profile.Fingerprint) ? InteractiveTrustTimeout : DefaultConnectTimeout;
        try
        {
            string? notice = null;
            if (credentials != null)
            {
                if (!credentials.TryRead(profile, out string? saved))
                {
                    notice = text.T("Windows Credential Manager is unavailable. Enter your sign-in details for this connection.");
                    remember = null;
                }
                else if (saved != null)
                {
                    try
                    {
                        // A stored secret cannot establish trust or accept a different server key.
                        return await OpenCoreAsync(profile, saved, (_, _) => false, timeout, token);
                    }
                    catch (SshAuthenticationException)
                    {
                        token.ThrowIfCancellationRequested();
                        if (owner is Control { IsDisposed: true } or Control { Disposing: true }) return null;
                        notice = credentials.TryDelete(profile)
                            ? text.T("Saved sign-in failed. Enter your details again.")
                            : text.T("Could not remove the saved sign-in from Windows Credential Manager.");
                    }
                }
            }

            // Exactly one manual attempt. Do not silently retry a rejected credential, a
            // changed host key, a cancelled request or a network failure.
            token.ThrowIfCancellationRequested();
            using var dialog = new SecretPromptDialog(owner, text, profile, notice, remember != null);
            using (RegisterDialogCancel(uiContext, dialog, token))
            {
                if (token.IsCancellationRequested || dialog.ShowDialog(owner) != DialogResult.OK) return null;
            }
            token.ThrowIfCancellationRequested();
            string secret = dialog.ReadSecret();
            var site = await OpenCoreAsync(profile, secret, TrustNewFingerprint, timeout, token);
            if (dialog.Remember) remember?.Invoke(secret);
            return site;
        }
        catch (HostKeyRejectedException) when (userCancelledTrust && !token.IsCancellationRequested)
        {
            return null;
        }
        catch (HostKeyMismatchException mismatch)
        {
            token.ThrowIfCancellationRequested();
            if (owner is not Control { IsDisposed: true })
            {
                using var warning = new HostKeyTrustDialog(owner, text, profile, mismatch.ReceivedFingerprint, mismatch.Algorithm,
                    mismatch: true, requestEdit: requestEdit);
                using var registration = RegisterDialogCancel(uiContext, warning, token);
                warning.ShowDialog(owner);
            }
            return null; // A changed key cannot be accepted in this flow.
        }
    }

    internal static Task<SftpSite> OpenAsync(SftpProfile profile, string secret, Func<string, bool> trustNewFingerprint, CancellationToken token) =>
        OpenCoreAsync(profile, secret, (pin, _) => trustNewFingerprint(pin), DefaultConnectTimeout, token);

    private static async Task<SftpSite> OpenCoreAsync(
        SftpProfile profile,
        string secret,
        Func<string, string, bool> trustNewFingerprint,
        TimeSpan connectTimeout,
        CancellationToken token)
    {
        ArgumentNullException.ThrowIfNull(profile);
        ArgumentNullException.ThrowIfNull(secret);
        ArgumentNullException.ThrowIfNull(trustNewFingerprint);
        SftpProfileStore.ValidateProfile(profile);
        token.ThrowIfCancellationRequested();

        var authDisposables = new List<IDisposable>(2);
        SftpClient? client = null;
        bool transferredOwnership = false;

        try
        {
            AuthenticationMethod[] authMethods = await Task.Run(
                () => BuildAuthMethods(profile, secret, authDisposables), token).ConfigureAwait(false);

            var connectionInfo = new ConnectionInfo(profile.Host, profile.Port, profile.User, authMethods)
            {
                Timeout = connectTimeout
            };
            client = new SftpClient(connectionInfo)
            {
                OperationTimeout = OperationTimeout,
                KeepAliveInterval = TimeSpan.FromSeconds(30)
            };

            object stateGate = new();
            string? verifiedFingerprint = null;
            HostKeyMismatchException? mismatchFailure = null;
            bool hostKeyChecked = false;
            bool hostKeyRejected = false;
            bool handshakeComplete = false;
            Exception? trustCallbackError = null;

            // Keep this delegate decoupled from any UI objects once handshakeComplete is set.
            Func<string, string, bool>? pendingTrustCallback = trustNewFingerprint;

            client.HostKeyReceived += (_, e) =>
            {
                // Fail closed unconditionally before verifying.
                e.CanTrust = false;
                if (e.HostKey is null || e.HostKey.Length == 0)
                    return;

                string fingerprint = FormatSha256Fingerprint(e.HostKey);
                string expectedPin;
                bool isPostHandshake;
                Func<string, string, bool>? callback;

                lock (stateGate)
                {
                    hostKeyChecked = true;
                    isPostHandshake = handshakeComplete;
                    expectedPin = !string.IsNullOrEmpty(profile.Fingerprint)
                        ? profile.Fingerprint
                        : (verifiedFingerprint ?? "");
                    callback = pendingTrustCallback;
                }

                if (!string.IsNullOrEmpty(expectedPin))
                {
                    // Compare prior pin (or established session key on re-key) exactly; never invoke trust callback.
                    if (FixedTimeEqualsOrdinal(expectedPin, fingerprint))
                    {
                        lock (stateGate)
                            verifiedFingerprint = fingerprint;
                        e.CanTrust = true;
                    }
                    else
                    {
                        lock (stateGate)
                            mismatchFailure = new HostKeyMismatchException(profile.Host, profile.Port, expectedPin, fingerprint, e.HostKeyName);
                    }
                    return;
                }

                if (isPostHandshake || callback is null)
                    return;

                try
                {
                    if (callback(fingerprint, e.HostKeyName))
                    {
                        lock (stateGate)
                            verifiedFingerprint = fingerprint;
                        e.CanTrust = true;
                    }
                    else
                    {
                        lock (stateGate)
                            hostKeyRejected = true;
                    }
                }
                catch (Exception error)
                {
                    lock (stateGate)
                        trustCallbackError = error;
                }
            };

            using var connectCts = CancellationTokenSource.CreateLinkedTokenSource(token);
            connectCts.CancelAfter(connectTimeout);

            try
            {
                await client.ConnectAsync(connectCts.Token).ConfigureAwait(false);
            }
            catch (Exception error)
            {
                Exception? callbackError;
                HostKeyMismatchException? mismatch;
                bool rejected;
                lock (stateGate)
                {
                    callbackError = trustCallbackError;
                    mismatch = mismatchFailure;
                    rejected = hostKeyRejected;
                }

                if (callbackError is not null)
                    ExceptionDispatchInfo.Capture(SanitizeException(callbackError, secret)).Throw();
                if (mismatch is not null)
                    throw mismatch;
                if (token.IsCancellationRequested)
                    throw new OperationCanceledException(token);
                if (rejected)
                    throw new HostKeyRejectedException($"Host key for {profile.Host}:{profile.Port} was not trusted.");
                if (connectCts.IsCancellationRequested && !token.IsCancellationRequested)
                    throw new TimeoutException($"Timed out connecting to {profile.Host}:{profile.Port}.", SanitizeException(error, secret));
                throw SanitizeException(error, secret);
            }

            string finalFingerprint;
            lock (stateGate)
            {
                handshakeComplete = true;
                pendingTrustCallback = null;
                if (!hostKeyChecked || string.IsNullOrEmpty(verifiedFingerprint))
                    throw new SshException($"Host key for {profile.Host}:{profile.Port} was not verified.");
                finalFingerprint = verifiedFingerprint;
            }

            string absoluteRoot = await ResolveStartPathAsync(client, profile.StartPath, connectCts.Token, token).ConfigureAwait(false);

            var connectedProfile = profile with { Fingerprint = finalFingerprint };
            var commands = await OpenCommandClientAsync(connectedProfile, authMethods, token).ConfigureAwait(false);
            var site = new SftpSite(connectedProfile, client, absoluteRoot, commands);
            transferredOwnership = true;
            return site;
        }
        catch (Exception error) when (error is not OperationCanceledException and not HostKeyMismatchException and not HostKeyRejectedException)
        {
            if (token.IsCancellationRequested)
                throw new OperationCanceledException(token);
            throw SanitizeException(error, secret);
        }
        finally
        {
            if (!transferredOwnership && client is not null)
                SafeDispose(client);
            foreach (IDisposable item in authDisposables)
                SafeDispose(item);
        }
    }

    // SSH.NET exposes exec only on SshClient. Authenticate it while the sign-in
    // material is still available; never retain a secret or a reconnect callback.
    private static async Task<SshClient?> OpenCommandClientAsync(SftpProfile profile, AuthenticationMethod[] auth, CancellationToken token)
    {
        var timeout = TimeSpan.FromSeconds(5);
        var client = new SshClient(new ConnectionInfo(profile.Host, profile.Port, profile.User, auth) { Timeout = timeout })
        {
            KeepAliveInterval = TimeSpan.FromSeconds(30)
        };
        client.HostKeyReceived += (_, e) =>
        {
            e.CanTrust = false;
            if (e.HostKey is { Length: > 0 })
                e.CanTrust = FixedTimeEqualsOrdinal(profile.Fingerprint, FormatSha256Fingerprint(e.HostKey));
        };

        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token);
        deadline.CancelAfter(timeout);
        bool connected = false;
        try
        {
            await client.ConnectAsync(deadline.Token).ConfigureAwait(false);
            deadline.Token.ThrowIfCancellationRequested();
            connected = true;
            return client;
        }
        catch (Exception ex) when (ex is SshException or IOException or System.Net.Sockets.SocketException
                                   or TimeoutException or OperationCanceledException)
        {
            token.ThrowIfCancellationRequested();
            return null; // The authenticated SFTP session still supports full verification.
        }
        finally
        {
            if (!connected) SafeDispose(client);
        }
    }

    private static AuthenticationMethod[] BuildAuthMethods(SftpProfile profile, string secret, List<IDisposable> disposables)
    {
        if (!string.IsNullOrEmpty(profile.KeyFile))
        {
            if (!File.Exists(profile.KeyFile))
                throw new FileNotFoundException("Private key file could not be found.", profile.KeyFile);

            PrivateKeyFile keyFile;
            try
            {
                keyFile = string.IsNullOrEmpty(secret)
                    ? new PrivateKeyFile(profile.KeyFile)
                    : new PrivateKeyFile(profile.KeyFile, secret);
            }
            catch (Exception error) when (error is SshException or CryptographicException
                or Org.BouncyCastle.Crypto.InvalidCipherTextException)
            {
                throw new SshAuthenticationException("Could not unlock the private key. Check the key file and passphrase.");
            }
            disposables.Add(keyFile);

            var keyAuth = new PrivateKeyAuthenticationMethod(profile.User, keyFile);
            disposables.Add(keyAuth);
            return [keyAuth];
        }

        var passwordAuth = new PasswordAuthenticationMethod(profile.User, secret);
        disposables.Add(passwordAuth);

        return [passwordAuth];
    }

    private static async Task<string> ResolveStartPathAsync(
        SftpClient client,
        string startPath,
        CancellationToken connectToken,
        CancellationToken callerToken)
    {
        using var abort = connectToken.Register(() =>
        {
            try { client.Disconnect(); }
            catch { }
        });

        try
        {
            return await Task.Run(() =>
            {
                connectToken.ThrowIfCancellationRequested();
                string workingDirectory;
                if (startPath == ".")
                {
                    workingDirectory = client.WorkingDirectory;
                    if (string.IsNullOrEmpty(workingDirectory) || !workingDirectory.StartsWith('/'))
                    {
                        client.ChangeDirectory(".");
                        workingDirectory = client.WorkingDirectory;
                    }
                }
                else
                {
                    client.ChangeDirectory(startPath);
                    workingDirectory = client.WorkingDirectory;
                }

                if (string.IsNullOrEmpty(workingDirectory)
                    || !workingDirectory.StartsWith('/')
                    || workingDirectory.Any(char.IsControl))
                {
                    throw new InvalidDataException("Server returned an invalid start directory.");
                }

                return SftpPath.Normalize(workingDirectory);
            }, connectToken).ConfigureAwait(false);
        }
        catch (Exception) when (callerToken.IsCancellationRequested)
        {
            throw new OperationCanceledException(callerToken);
        }
        catch (Exception error) when (connectToken.IsCancellationRequested && !callerToken.IsCancellationRequested)
        {
            throw new TimeoutException("Timed out resolving the SFTP start folder.", error);
        }
    }

    internal static string FormatSha256Fingerprint(byte[] hostKey)
    {
        byte[] hash = SHA256.HashData(hostKey);
        return "SHA256:" + Convert.ToBase64String(hash).TrimEnd('=');
    }

    private static bool FixedTimeEqualsOrdinal(string expected, string actual)
    {
        byte[] expectedBytes = Encoding.UTF8.GetBytes(expected);
        byte[] actualBytes = Encoding.UTF8.GetBytes(actual);
        return CryptographicOperations.FixedTimeEquals(expectedBytes, actualBytes);
    }

    private static Exception SanitizeException(Exception error, string secret)
    {
        if (secret.Length == 0 || string.IsNullOrEmpty(error.Message)
            || !error.Message.Contains(secret, StringComparison.Ordinal))
            return error;

        string scrubbed = error.Message.Replace(secret, "[redacted]", StringComparison.Ordinal);
        return error switch
        {
            SshAuthenticationException => new SshAuthenticationException(scrubbed),
            SshException => new SshException(scrubbed),
            _ => new IOException(scrubbed)
        };
    }

    private static void SafeDispose(IDisposable disposable)
    {
        try { disposable.Dispose(); }
        catch { }
    }

    private static CancellationTokenRegistration RegisterDialogCancel(
        WindowsFormsSynchronizationContext uiContext,
        Form dialog,
        CancellationToken token) =>
        token.Register(() =>
        {
            try
            {
                uiContext.Post(_ =>
                {
                    if (!dialog.IsDisposed && dialog.IsHandleCreated)
                    {
                        dialog.DialogResult = DialogResult.Cancel;
                        dialog.Close();
                    }
                }, null);
            }
            catch (InvalidAsynchronousStateException) { }
            catch (ObjectDisposedException) { }
        });

    private sealed class HostKeyRejectedException(string message) : SshException(message);

    private sealed class HostKeyMismatchException(string host, int port, string expectedFingerprint, string receivedFingerprint, string algorithm)
        : SshException($"Host key mismatch for {host}:{port}. Expected {expectedFingerprint}, received {receivedFingerprint}.")
    {
        internal string ReceivedFingerprint { get; } = receivedFingerprint;
        internal string Algorithm { get; } = algorithm;
    }

    private sealed class SecretPromptDialog : Form
    {
        private readonly TextBox secretBox;
        private readonly Label promptLabel;
        private readonly Label endpointLabel;
        private readonly CheckBox rememberBox;
        private string capturedSecret = "";
        internal bool Remember => rememberBox.Checked;

        internal SecretPromptDialog(IWin32Window owner, UiText text, SftpProfile profile, string? notice, bool canRemember)
        {
            SuspendLayout();
            if (owner is Control ownerControl)
                Font = ownerControl.Font;

            bool usesKey = !string.IsNullOrEmpty(profile.KeyFile);
            Text = text.T("Connect to {0}", profile.Alias);
            Name = "SftpSecretPrompt";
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
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 380));

            endpointLabel = new Label
            {
                Name = "SftpSecretEndpoint",
                Text = $"{profile.User}@{profile.Host}:{profile.Port}",
                AutoSize = true,
                ForeColor = Theme.Muted,
                Margin = new Padding(0, 0, 0, 8),
                UseMnemonic = false
            };

            string fieldPrompt = text.T(usesKey ? "Passphrase (leave empty if the key has none)" : "Password");
            promptLabel = new Label
            {
                Name = "SftpSecretLabel",
                Text = notice == null ? fieldPrompt : notice + "\n\n" + fieldPrompt,
                AutoSize = true,
                Margin = new Padding(0, 0, 0, 6),
                UseMnemonic = false
            };

            secretBox = new TextBox
            {
                Name = "SftpSecretInput",
                AccessibleName = fieldPrompt,
                Dock = DockStyle.Fill,
                UseSystemPasswordChar = true,
                Margin = new Padding(0, 0, 0, 8)
            };
            rememberBox = new CheckBox
            {
                Name = "SftpRememberSecret",
                Text = text.T("Remember on this PC (Windows Credential Manager)"),
                AutoSize = true,
                UseMnemonic = false,
                Enabled = canRemember,
                Margin = new Padding(0, 0, 0, 14)
            };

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
                secretBox.Text = "";
                DialogResult = DialogResult.Cancel;
                Close();
            }, 92);
            var connect = Theme.Button(text.T("Connect"), text.T("Connect"), () =>
            {
                capturedSecret = secretBox.Text;
                secretBox.Text = "";
                DialogResult = DialogResult.OK;
                Close();
            }, 92);
            cancel.Name = "SftpSecretCancel";
            connect.Name = "SftpSecretConnect";
            cancel.Dock = connect.Dock = DockStyle.None;
            cancel.AutoSize = connect.AutoSize = true;
            cancel.AutoSizeMode = connect.AutoSizeMode = AutoSizeMode.GrowAndShrink;
            cancel.Padding = connect.Padding = new Padding(12, 2, 12, 2);
            cancel.DialogResult = DialogResult.Cancel;
            buttons.Controls.Add(cancel);
            buttons.Controls.Add(connect);

            layout.Controls.Add(endpointLabel, 0, 0);
            layout.Controls.Add(promptLabel, 0, 1);
            layout.Controls.Add(secretBox, 0, 2);
            layout.Controls.Add(rememberBox, 0, 3);
            layout.Controls.Add(buttons, 0, 4);
            Controls.Add(layout);
            AcceptButton = connect;
            CancelButton = cancel;

            DpiChanged += (_, _) => ApplyWrapLimits();
            FormClosing += (_, _) =>
            {
                if (DialogResult != DialogResult.OK)
                {
                    capturedSecret = "";
                    secretBox.Text = "";
                    DialogResult = DialogResult.Cancel;
                }
            };

            Theme.Apply(this);
            ApplyWrapLimits();
            ResumeLayout(performLayout: true);
            ActiveControl = secretBox;
        }

        internal string ReadSecret() => capturedSecret;

        private void ApplyWrapLimits()
        {
            int wrap = Math.Max(320, (int)Math.Round(380 * DeviceDpi / 96d));
            endpointLabel.MaximumSize = new Size(wrap, 0);
            promptLabel.MaximumSize = new Size(wrap, 0);
            rememberBox.MaximumSize = new Size(wrap, 0);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                capturedSecret = "";
                if (!secretBox.IsDisposed)
                    secretBox.Text = "";
            }
            base.Dispose(disposing);
        }
    }

    private sealed class HostKeyTrustDialog : Form
    {
        internal HostKeyTrustDialog(IWin32Window owner, UiText text, SftpProfile profile, string fingerprint, string algorithm,
            bool mismatch = false, Action? requestEdit = null)
        {
            SuspendLayout();
            if (owner is Control ownerControl)
                Font = ownerControl.Font;

            Text = text.T(mismatch ? "Connection blocked: host key changed" : "Verify host key");
            Name = "SftpHostKeyTrustDialog";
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
                ColumnCount = 2,
                Padding = new Padding(16),
                Margin = Padding.Empty
            };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));

            var messageLabel = new Label
            {
                Name = "SftpHostKeyMessage",
                Text = text.T(mismatch ? "The server key changed. Connection blocked. Verify the fingerprints with your administrator."
                    : "This server's host key is not saved yet. Verify the SHA-256 fingerprint before trusting it."),
                ForeColor = mismatch ? Theme.ErrorText : Theme.Text,
                AutoSize = true,
                Margin = new Padding(0, 0, 0, 12),
                UseMnemonic = false
            };

            var endpointCaption = new Label
            {
                Text = text.T("Endpoint"),
                AutoSize = true,
                ForeColor = Theme.Muted,
                Anchor = AnchorStyles.Left,
                Margin = new Padding(0, 4, 12, 4),
                UseMnemonic = false
            };
            var endpointValue = new Label
            {
                Name = "SftpHostKeyEndpoint",
                Text = $"{profile.Host}:{profile.Port} ({profile.Alias}) · {algorithm}",
                MaximumSize = new Size(410, 0),
                AutoSize = true,
                Anchor = AnchorStyles.Left,
                Margin = new Padding(0, 4, 0, 4),
                UseMnemonic = false
            };

            var fingerprintCaption = new Label
            {
                Text = text.T(mismatch ? "Received SHA-256" : "SHA-256 fingerprint"),
                AutoSize = true,
                ForeColor = Theme.Muted,
                Anchor = AnchorStyles.Left,
                Margin = new Padding(0, 6, 12, 6),
                UseMnemonic = false
            };
            var fingerprintBox = new TextBox
            {
                Name = "SftpHostKeyFingerprint",
                Font = new Font("Consolas", Font.Size),
                AccessibleName = fingerprintCaption.Text,
                Text = fingerprint,
                MinimumSize = new Size(404, 0),
                ReadOnly = true,
                Dock = DockStyle.Fill,
                Margin = new Padding(0, 4, 0, 14)
            };
            var fixedFont = fingerprintBox.Font;
            fingerprintBox.Disposed += (_, _) => fixedFont.Dispose();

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
            }, 96);
            cancel.Name = "SftpHostKeyCancel";
            cancel.Dock = DockStyle.None;
            cancel.AutoSize = true;
            cancel.AutoSizeMode = AutoSizeMode.GrowAndShrink;
            cancel.Padding = new Padding(14, 2, 14, 2);
            cancel.DialogResult = DialogResult.Cancel;
            buttons.Controls.Add(cancel);
            if (mismatch)
            {
                cancel.Text = cancel.AccessibleName = text.T("Close");
                if (requestEdit != null)
                {
                    string caption = text.T("Edit server...");
                    var settings = Theme.Button(caption, caption, () =>
                    {
                        requestEdit();
                        DialogResult = DialogResult.Cancel;
                        Close();
                    }, 130);
                    settings.Name = "SftpHostKeySettings";
                    settings.AutoSize = true;
                    settings.AutoSizeMode = AutoSizeMode.GrowAndShrink;
                    settings.Padding = cancel.Padding;
                    buttons.Controls.Add(settings);
                }
                var guidance = new Label
                {
                    Text = text.T("If your administrator confirms the change, open Edit server and verify the new fingerprint they provide."),
                    MaximumSize = new Size(540, 0), AutoSize = true, ForeColor = Theme.Muted,
                    UseMnemonic = false, Margin = new Padding(0, 0, 0, 12)
                };
                layout.Controls.Add(guidance, 0, 4);
                layout.SetColumnSpan(guidance, 2);
                string saved = text.T("Saved SHA-256");
                layout.Controls.Add(new Label { Text = saved, ForeColor = Theme.Muted, AutoSize = true,
                    Anchor = AnchorStyles.Left, Margin = fingerprintCaption.Margin }, 0, 3);
                layout.Controls.Add(new TextBox { Name = "SftpHostKeySaved", AccessibleName = saved, ReadOnly = true,
                    Text = profile.Fingerprint, Font = fixedFont, Dock = DockStyle.Fill, Margin = fingerprintBox.Margin }, 1, 3);
            }
            else
            {
                var trust = Theme.Button(text.T("Trust and connect"), text.T("Trust and connect"), () =>
                {
                    DialogResult = DialogResult.OK;
                    Close();
                }, 140);
                trust.Name = "SftpHostKeyTrust";
                trust.Dock = DockStyle.None;
                trust.AutoSize = true;
                trust.AutoSizeMode = AutoSizeMode.GrowAndShrink;
                trust.Padding = cancel.Padding;
                buttons.Controls.Add(trust);
            }

            layout.Controls.Add(messageLabel, 0, 0);
            layout.SetColumnSpan(messageLabel, 2);
            layout.Controls.Add(endpointCaption, 0, 1);
            layout.Controls.Add(endpointValue, 1, 1);
            layout.Controls.Add(fingerprintCaption, 0, 2);
            layout.Controls.Add(fingerprintBox, 1, 2);
            layout.Controls.Add(buttons, 0, mismatch ? 5 : 3);
            layout.SetColumnSpan(buttons, 2);

            Controls.Add(layout);
            // Default to Cancel so pressing Enter or Esc never trusts an unverified host key by accident.
            AcceptButton = cancel;
            CancelButton = cancel;

            FormClosing += (_, _) =>
            {
                if (DialogResult != DialogResult.OK)
                    DialogResult = DialogResult.Cancel;
            };

            Theme.Apply(this);
            messageLabel.MaximumSize = new Size(490, 0);
            ResumeLayout(performLayout: true);
            ActiveControl = cancel;
        }
    }
}
