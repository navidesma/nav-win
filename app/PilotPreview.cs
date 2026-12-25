using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Threading.Tasks;

namespace NavWin
{
    [DataContract]
    internal sealed class PilotPreview
    {
        [DataMember(IsRequired = true)]
        public PreviewStep[] Steps { get; set; }

        [DataMember]
        public bool RestartRequired { get; set; }

        [DataMember]
        public bool Paused { get; set; }

        public string RestartSteps => string.Join(", ", Steps.Where(step => step.Status == "Restart").Select(step => step.Name));

        public string Summary
        {
            get
            {
                if (Steps.Length == 0) return "No changes selected.";
                if (Paused) return "Installation paused. Review the plan before applying again.";
                if (RestartRequired)
                    return "Restart needed for " + RestartSteps +
                        ". After signing in, reopen nav-win and click Apply and verify.";
                if (Steps.Any(step => step.Status == "Failed" || step.Status == "Action" || step.Status == "BitLockerSetup"))
                    return "Review the items that need attention, then click Apply and verify to retry.";
                if (Steps.Any(step => step.Status == "Skipped"))
                    return "Installation finished with skipped steps. Click Apply and verify to retry them.";
                if (Steps.All(step => step.Status == "Ready" || step.Status == "Completed" || step.Status == "Review") &&
                    Steps.Any(step => step.Status == "Review"))
                    return "Review device encryption in Windows Settings.";
                if (Steps.All(step => step.Status == "Ready" || step.Status == "Completed"))
                    return Steps.Any(step => step.Name.EndsWith(" verification", StringComparison.Ordinal))
                        ? "All selected components passed verification."
                        : "All selected components are ready.";
                return "Preview complete. No changes were made.";
            }
        }

        public static async Task<PilotPreview> RunAsync(string appDirectory, string selection, bool apply,
            IProgress<string> progress, RecipePreferences preferences, bool resuming = false,
            InstallControls controls = null)
        {
            PilotPreview result;
            using (controls)
            {
                result = await ReadResultAsync<PilotPreview>(appDirectory, "-Selected " + selection +
                    (apply ? " -Apply -Verify -ResultJson" : " -PreviewJson") + " -ReadPreferences" +
                    (resuming ? " -ResumingPreferences" : "") + (controls == null ? "" : " -ControlPipe " + controls.Name),
                    progress, preferences).ConfigureAwait(false);
            }
            if (result?.Steps == null || result.Steps.Any(step => step == null))
                throw new InvalidOperationException("The runner returned an incomplete result.");
            return result;
        }

        public static async Task<AppInventory> ReadInventoryAsync(string appDirectory)
        {
            var result = await ReadResultAsync<AppInventory>(appDirectory, "-InventoryJson", null, null).ConfigureAwait(false);
            if (result?.Apps == null || result.Apps.Length == 0 ||
                result.Apps.Any(app => app == null || string.IsNullOrWhiteSpace(app.Id)))
                throw new InvalidOperationException("The runner did not return an app inventory.");
            return result;
        }

        private static async Task<T> ReadResultAsync<T>(string appDirectory, string arguments,
            IProgress<string> progress, RecipePreferences preferences)
        {
            string script = Path.Combine(appDirectory, "pilot", "Invoke-OfflinePilot.ps1");
            if (!File.Exists(script))
                throw new FileNotFoundException("Keep the pilot folder next to nav-win.exe.");

            var startInfo = new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                Arguments = "-NoProfile -STA -NonInteractive -ExecutionPolicy RemoteSigned -File \"" + script + "\" " + arguments,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                RedirectStandardInput = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8,
                WorkingDirectory = appDirectory
            };

            using (var process = Process.Start(startInfo))
            {
                var output = process.StandardOutput.ReadToEndAsync();
                var error = ReadErrorsAsync(process.StandardError, progress);
                IOException inputError = null;
                try
                {
                    if (preferences != null)
                        await process.StandardInput.WriteLineAsync(preferences.Encode()).ConfigureAwait(false);
                }
                catch (IOException errorWritingPreferences) { inputError = errorWritingPreferences; }
                finally
                {
                    try { process.StandardInput.Close(); }
                    catch (IOException errorClosingInput) { if (inputError == null) inputError = errorClosingInput; }
                }
                await Task.WhenAll(output, error).ConfigureAwait(false);
                process.WaitForExit();

                if ((process.ExitCode != 0 && process.ExitCode != 1 && process.ExitCode != 2 && process.ExitCode != 3010) ||
                    string.IsNullOrWhiteSpace(output.Result))
                {
                    var reason = error.Result.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries)
                        .FirstOrDefault();
                    throw new InvalidOperationException(reason ?? inputError?.Message ?? "The runner did not return a result.");
                }

                var serializer = new DataContractJsonSerializer(typeof(T));
                using (var json = new MemoryStream(Encoding.UTF8.GetBytes(output.Result)))
                    return (T)serializer.ReadObject(json);
            }
        }

        private static async Task<string> ReadErrorsAsync(StreamReader reader, IProgress<string> progress)
        {
            const string prefix = "NAVWIN_PROGRESS ";
            var errors = new StringBuilder();
            string line;
            while ((line = await reader.ReadLineAsync().ConfigureAwait(false)) != null)
            {
                if (line.StartsWith(prefix, StringComparison.Ordinal))
                    progress?.Report(line.Substring(prefix.Length));
                else
                    errors.AppendLine(line);
            }
            return errors.ToString();
        }

        [DataContract]
        internal sealed class AppInventory
        {
            [DataMember] public InstalledApp[] Apps { get; set; }
            [DataMember] public SettingsInventory Settings { get; set; }
        }

        [DataContract]
        internal sealed class SettingsInventory
        {
            [DataMember] public GitIdentity Git { get; set; }
            [DataMember] public string Uac { get; set; }
            [DataMember] public string PowerShell { get; set; }
        }

        [DataContract]
        internal sealed class GitIdentity
        {
            [DataMember] public string Name { get; set; }
            [DataMember] public string Email { get; set; }
        }
    }

    internal sealed class InstallControls : IDisposable
    {
        private readonly object gate = new object();
        private readonly NamedPipeServerStream pipe;
        private readonly Task connection;
        private bool disposed;

        public string Name { get; } = "nav-win-" + Guid.NewGuid().ToString("N");

        public InstallControls()
        {
            var security = new PipeSecurity();
            using (var identity = WindowsIdentity.GetCurrent())
                security.AddAccessRule(new PipeAccessRule(identity.User, PipeAccessRights.FullControl, AccessControlType.Allow));
            pipe = new NamedPipeServerStream(Name, PipeDirection.Out, 1, PipeTransmissionMode.Byte,
                PipeOptions.Asynchronous, 0, 4096, security);
            connection = AcceptConnectionAsync();
        }

        public bool IsConnected
        {
            get { lock (gate) return !disposed && connection.Status == TaskStatus.RanToCompletion && pipe.IsConnected; }
        }

        private async Task AcceptConnectionAsync()
        {
            try { await pipe.WaitForConnectionAsync().ConfigureAwait(false); }
            catch (ObjectDisposedException) { }
            catch (IOException) { }
        }

        public bool Send(string command)
        {
            lock (gate)
            {
                if (!IsConnected) return false;
                try
                {
                    var message = Encoding.UTF8.GetBytes(command + "\n");
                    pipe.Write(message, 0, message.Length);
                    return true;
                }
                catch (IOException) { return false; }
            }
        }

        public void Dispose()
        {
            lock (gate)
            {
                disposed = true;
                pipe.Dispose();
            }
        }
    }

    [DataContract]
    internal sealed class InstalledApp
    {
        [DataMember] public string Id { get; set; }
        [DataMember] public string Status { get; set; }
        [DataMember] public string Version { get; set; }
    }

    [DataContract]
    internal sealed class PreviewStep : INotifyPropertyChanged
    {
        private string status;
        private string[] details;

        public event PropertyChangedEventHandler PropertyChanged;

        [DataMember(IsRequired = true)]
        public string Name { get; set; }

        [DataMember(IsRequired = true)]
        public string Status
        {
            get => status;
            set
            {
                status = value;
                PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(StatusLabel)));
            }
        }

        [DataMember(IsRequired = true)]
        public string[] Details
        {
            get => details;
            set
            {
                details = value;
                PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Detail)));
            }
        }

        public void AddDetail(string detail) =>
            Details = (Details ?? Array.Empty<string>()).Concat(new[] { detail }).ToArray();

        [DataMember] public bool IsConfiguration { get; set; }

        public string Detail => string.Join(Environment.NewLine, Details ?? Array.Empty<string>());

        public bool IsActive => Status == "Checking" || Status == "Installing" ||
                                Status == "Configuring" || Status == "Verifying";

        public string StatusLabel
        {
            get
            {
                switch (Status)
                {
                    case "Ready": return "Ready";
                    case "Completed": return "Completed";
                    case "Queued": return "Queued";
                    case "Checking": return "Checking";
                    case "Installing": return "Installing";
                    case "Configuring": return "Configuring";
                    case "Verifying": return "Verifying";
                    case "Planned": return "Changes planned";
                    case "Review": return "Review in Settings";
                    case "Restart": return "Awaiting restart";
                    case "Blocked": return "Skipped";
                    case "Skipped": return "Skipped";
                    case "Deferred": return "After restart";
                    case "Failed": return "Failed";
                    case "BitLockerSetup": return "Setup available";
                    case "Action": return "User action needed";
                    default: return "Unknown";
                }
            }
        }
    }
}
