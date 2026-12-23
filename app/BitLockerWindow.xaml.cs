using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security;
using System.Security.Cryptography;
using System.Text;
using System.Threading.Tasks;
using System.Windows;

namespace NavWin
{
    public partial class BitLockerWindow : Window
    {
        private bool busy;
        private bool enabled;
        public bool SetupSubmitted { get; private set; }

        public BitLockerWindow()
        {
            InitializeComponent();
            Loaded += async (_, __) => await RefreshAsync();
            Closing += (_, args) => args.Cancel = busy;
        }

        private async void Refresh_Click(object sender, RoutedEventArgs e) => await RefreshAsync();

        private async Task RefreshAsync()
        {
            SetBusy(true);
            try
            {
                var result = await RunAsync();
                DriveStatus.Text = result.Success ? result.Message : "Could not read the Windows drive status.";
            }
            catch (Exception error) when (IsOperationError(error))
            {
                DriveStatus.Text = "Could not read the Windows drive status.";
            }
            finally
            {
                SetBusy(false);
            }
        }

        private async void Enable_Click(object sender, RoutedEventArgs e)
        {
            string folder = SaveRecovery.IsChecked == true ? BackupFolder.Text.Trim() : "";
            if (SaveRecovery.IsChecked == true && folder.Length == 0)
            {
                SetupStatus.Text = "Enter an existing folder on a separate local drive.";
                return;
            }

            SetBusy(true);
            try
            {
                byte[] protectedPassword;
                using (var password = Password.SecurePassword)
                using (var confirmation = Confirmation.SecurePassword)
                {
                    protectedPassword = ProtectMatchingPassword(password, confirmation);
                }
                if (protectedPassword == null)
                {
                    SetupStatus.Text = "Enter matching startup passwords.";
                    return;
                }

                Password.Clear();
                Confirmation.Clear();
                SetupSubmitted = true;
                SetupStatus.Text = "Configuring BitLocker…";
                var result = await RunAsync(folder, protectedPassword);
                enabled = result.Success;
                SetupStatus.Text = string.IsNullOrWhiteSpace(result.Message)
                    ? "Windows could not complete BitLocker setup. Refresh the drive status before retrying."
                    : result.Message;
            }
            catch (Exception error) when (IsOperationError(error))
            {
                SetupStatus.Text = "Windows could not complete BitLocker setup. Refresh the drive status before retrying.";
            }
            finally
            {
                SetBusy(false);
            }
            if (SetupSubmitted) await RefreshAsync();
        }

        private void SetBusy(bool value)
        {
            busy = value;
            SetupFields.IsEnabled = EnableEncryption.IsEnabled = !busy && !enabled;
            RefreshStatus.IsEnabled = CloseButton.IsEnabled = !busy;
        }

        private static bool IsOperationError(Exception error) =>
            error is IOException || error is Win32Exception || error is InvalidOperationException ||
            error is UnauthorizedAccessException || error is CryptographicException;

        private static byte[] ProtectMatchingPassword(SecureString password, SecureString confirmation)
        {
            if (password.Length == 0 || password.Length != confirmation.Length) return null;

            IntPtr first = IntPtr.Zero;
            IntPtr second = IntPtr.Zero;
            var bytes = new byte[password.Length * 2];
            try
            {
                first = Marshal.SecureStringToGlobalAllocUnicode(password);
                second = Marshal.SecureStringToGlobalAllocUnicode(confirmation);
                for (int offset = 0; offset < bytes.Length; offset += 2)
                {
                    if (Marshal.ReadInt16(first, offset) != Marshal.ReadInt16(second, offset)) return null;
                }
                Marshal.Copy(first, bytes, 0, bytes.Length);
                return ProtectedData.Protect(bytes, null, DataProtectionScope.CurrentUser);
            }
            finally
            {
                Array.Clear(bytes, 0, bytes.Length);
                if (first != IntPtr.Zero) Marshal.ZeroFreeGlobalAllocUnicode(first);
                if (second != IntPtr.Zero) Marshal.ZeroFreeGlobalAllocUnicode(second);
            }
        }

        private static async Task<(bool Success, string Message)> RunAsync(string folder = null, byte[] password = null)
        {
            string script = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "pilot", "Initialize-PasswordBitLocker.ps1");
            using (var process = Process.Start(new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                Arguments = "-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File \"" + script + "\"" +
                            (password == null ? " -StatusOnly" : ""),
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8
            }))
            {
                var output = process.StandardOutput.ReadToEndAsync();
                var errors = process.StandardError.ReadToEndAsync();
                if (password != null)
                {
                    await process.StandardInput.WriteLineAsync(Convert.ToBase64String(Encoding.UTF8.GetBytes(folder)));
                    await process.StandardInput.WriteLineAsync(Convert.ToBase64String(password));
                }
                process.StandardInput.Close();
                await Task.WhenAll(output, errors);
                await Task.Run(() => process.WaitForExit());
                return (process.ExitCode == 0, output.Result.Trim());
            }
        }
    }
}
