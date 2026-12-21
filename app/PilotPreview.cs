using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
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

        public string Summary
        {
            get
            {
                if (RestartRequired)
                    return "Restart Windows, then reopen nav-win and click Apply and verify.";
                if (Steps.Any(step => step.Status == "Failed" || step.Status == "Action"))
                    return "Review the items that need attention, then retry.";
                if (Steps.All(step => step.Status == "Ready"))
                    return Steps.Any(step => step.Name.EndsWith(" verification", StringComparison.Ordinal))
                        ? "All selected components passed verification."
                        : "All selected components are ready.";
                return "Preview complete. No changes were made.";
            }
        }

        public static async Task<PilotPreview> RunAsync(string appDirectory, string selection, bool apply, IProgress<string> progress)
        {
            string script = Path.Combine(appDirectory, "pilot", "Invoke-OfflinePilot.ps1");
            if (!File.Exists(script))
                throw new FileNotFoundException("Keep the pilot folder next to nav-win.exe.");

            var startInfo = new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                Arguments = "-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File \"" + script + "\" -Selected " + selection +
                            (apply ? " -Apply -Verify -ResultJson" : " -PreviewJson"),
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
                process.StandardInput.Close();
                var output = process.StandardOutput.ReadToEndAsync();
                var error = ReadErrorsAsync(process.StandardError, progress);
                await Task.WhenAll(output, error).ConfigureAwait(false);
                process.WaitForExit();

                if ((process.ExitCode != 0 && process.ExitCode != 1 && process.ExitCode != 2 && process.ExitCode != 3010) ||
                    string.IsNullOrWhiteSpace(output.Result))
                {
                    var reason = error.Result.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries)
                        .FirstOrDefault();
                    throw new InvalidOperationException(reason ?? "The runner did not return a preview.");
                }

                var serializer = new DataContractJsonSerializer(typeof(PilotPreview));
                using (var json = new MemoryStream(Encoding.UTF8.GetBytes(output.Result)))
                {
                    var preview = (PilotPreview)serializer.ReadObject(json);
                    if (preview?.Steps == null || preview.Steps.Length == 0 || preview.Steps.Any(step => step == null))
                        throw new InvalidOperationException("The runner returned an incomplete result.");
                    return preview;
                }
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
                    progress.Report(line.Substring(prefix.Length));
                else
                    errors.AppendLine(line);
            }
            return errors.ToString();
        }
    }

    [DataContract]
    internal sealed class PreviewStep
    {
        [DataMember(IsRequired = true)]
        public string Name { get; set; }

        [DataMember(IsRequired = true)]
        public string Status { get; set; }

        [DataMember(IsRequired = true)]
        public string[] Details { get; set; }

        public string Detail => string.Join(Environment.NewLine, Details ?? Array.Empty<string>());

        public string StatusLabel
        {
            get
            {
                switch (Status)
                {
                    case "Ready": return "Ready";
                    case "Planned": return "Changes planned";
                    case "Restart": return "Restart needed";
                    case "Blocked": return "Blocked";
                    case "Failed": return "Needs attention";
                    case "Action": return "User action needed";
                    default: return "Unknown";
                }
            }
        }
    }
}
