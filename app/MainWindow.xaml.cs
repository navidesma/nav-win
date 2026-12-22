using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;

namespace NavWin
{
    public partial class MainWindow : Window
    {
        private static readonly string SelectionFile = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "nav-win", "pilot-selection.txt");
        private bool initialized;
        private bool applying;

        public MainWindow()
        {
            InitializeComponent();
            Loaded += async (_, __) =>
            {
                if (initialized) return;
                try
                {
                    var plan = SavedPlan.Read();
                    bool pending = plan?.Result?.RestartRequired == true;
                    bool afterRestart = pending && plan.Boot != SavedPlan.CurrentBoot();
                    if (Environment.GetCommandLineArgs().Contains("--resume") && !afterRestart)
                    {
                        Close();
                        return;
                    }
                    var saved = pending ? plan.Selection.Split(',') : File.Exists(SelectionFile)
                        ? File.ReadAllText(SelectionFile).Split(',')
                        : new[] { "WSL", "Ubuntu", "Docker" };
                    WslChoice.IsChecked = saved.Contains("WSL");
                    UbuntuChoice.IsChecked = saved.Contains("Ubuntu");
                    DockerChoice.IsChecked = saved.Contains("Docker");
                    initialized = true;
                    UpdateButtons();
                    if (afterRestart)
                        await RunAsync(true);
                    else if (pending)
                        ShowResult(plan.Result, true);
                    else
                        await RunAsync(false);
                }
                catch (Exception error) when (IsRunError(error))
                {
                    initialized = true;
                    UpdateButtons();
                    Summary.Text = "Could not load the saved plan. " + error.Message;
                }
            };
            Closing += (_, e) => { if (applying) e.Cancel = true; };
        }

        private void Selection_Changed(object sender, RoutedEventArgs e)
        {
            if (!initialized) return;
            UpdateButtons();
            Packages.ItemsSource = null;
            ProgressPanel.Visibility = Visibility.Collapsed;
            Summary.Text = "Selection changed. Preview it or apply the selected components.";
        }

        private void UpdateButtons()
        {
            bool needsWsl = UbuntuChoice.IsChecked == true || DockerChoice.IsChecked == true;
            if (needsWsl) WslChoice.IsChecked = true;
            WslChoice.IsEnabled = !needsWsl;
            RefreshButton.IsEnabled = ApplyButton.IsEnabled = WslChoice.IsChecked == true;
        }

        private async void Refresh_Click(object sender, RoutedEventArgs e) => await RunAsync(false);
        private async void Apply_Click(object sender, RoutedEventArgs e) => await RunAsync(true);

        private async void Restart_Click(object sender, RoutedEventArgs e)
        {
            RestartActions.IsEnabled = false;
            SelectionPanel.IsEnabled = false;
            RefreshButton.IsEnabled = ApplyButton.IsEnabled = false;
            try
            {
                using (var process = Process.Start(new ProcessStartInfo
                {
                    FileName = Path.Combine(Environment.SystemDirectory, "shutdown.exe"),
                    Arguments = "/r /t 0",
                    UseShellExecute = false,
                    CreateNoWindow = true
                }))
                {
                    await Task.Run(() => process.WaitForExit());
                    if (process.ExitCode != 0)
                        throw new InvalidOperationException("Windows returned exit code " + process.ExitCode + ".");
                }
                RestartActions.Visibility = Visibility.Collapsed;
                Summary.Text = "Windows accepted the restart request. If the restart is canceled, use the Windows Start menu to restart.";
            }
            catch (Exception error) when (error is System.ComponentModel.Win32Exception || error is InvalidOperationException)
            {
                Summary.Text = "Could not restart Windows. " + error.Message;
            }
            finally
            {
                RestartActions.IsEnabled = true;
                SelectionPanel.IsEnabled = true;
                UpdateButtons();
            }
        }

        private void RestartLater_Click(object sender, RoutedEventArgs e)
        {
            RestartActions.Visibility = Visibility.Collapsed;
            Summary.Text += " You can restart later from the Windows Start menu.";
        }

        private async Task RunAsync(bool apply)
        {
            string selection = string.Join(",", new[]
            {
                WslChoice.IsChecked == true ? "WSL" : null,
                UbuntuChoice.IsChecked == true ? "Ubuntu" : null,
                DockerChoice.IsChecked == true ? "Docker" : null
            }.Where(name => name != null));
            if (selection.Length == 0)
            {
                Summary.Text = "Select at least one component.";
                return;
            }

            applying = apply;
            RestartActions.Visibility = Visibility.Collapsed;
            SelectionPanel.IsEnabled = false;
            RefreshButton.IsEnabled = false;
            ApplyButton.IsEnabled = false;
            Summary.Text = apply ? "Starting installation and verification…" : "Checking this PC and the local bundle…";
            Packages.ItemsSource = null;
            ProgressPanel.Visibility = apply ? Visibility.Visible : Visibility.Collapsed;
            OperationProgress.Visibility = Visibility.Collapsed;
            try
            {
                string boot = apply ? SavedPlan.CurrentBoot() : null;
                if (apply) SaveSelection(selection);
                var steps = selection.Split(',');
                var progressRows = steps.Concat(steps.Select(step => step + " verification"))
                    .Select(name => new PreviewStep { Name = name, Status = "Queued" }).ToArray();
                if (apply) ShowProgress(progressRows);
                var progress = new Progress<string>(message =>
                {
                    var fields = message.Split(new[] { '\t' }, 2);
                    if (fields.Length != 2) return;
                    var row = progressRows.FirstOrDefault(step => step.Name == fields[1]);
                    if (row == null) return;
                    row.Status = fields[0] == "Ready" ? "Completed" : fields[0];
                    if (row.IsActive) Summary.Text = row.Name + " — " + row.StatusLabel;
                    ShowProgress(progressRows);
                });
                var result = await PilotPreview.RunAsync(AppDomain.CurrentDomain.BaseDirectory, selection, apply, progress);
                ShowResult(result, apply);
                if (apply)
                {
                    try
                    {
                        SavedPlan.Save(selection, boot, result);
                        SavedPlan.UpdateLogonTask(result.RestartRequired);
                        if (result.RestartRequired)
                            Summary.Text = "Restart needed for " + result.RestartSteps +
                                ". nav-win will continue at your next sign-in after restarting.";
                    }
                    catch (Exception error) when (IsRunError(error))
                    {
                        Summary.Text += " Could not update automatic resume. " + error.Message;
                    }
                }
            }
            catch (Exception error) when (IsRunError(error))
            {
                Summary.Text = "Could not complete the run. " + error.Message + " Click Apply and verify to retry.";
            }
            finally
            {
                applying = false;
                OperationProgress.Visibility = Visibility.Collapsed;
                SelectionPanel.IsEnabled = true;
                UpdateButtons();
            }
        }

        private void ShowResult(PilotPreview result, bool applied)
        {
            if (applied)
            {
                foreach (var step in result.Steps.Where(step => step.Status == "Ready"))
                    step.Status = "Completed";
                ProgressPanel.Visibility = Visibility.Visible;
                ShowProgress(result.Steps);
            }
            else Packages.ItemsSource = result.Steps;
            Summary.Text = result.Summary;
            RestartActions.Visibility = result.RestartRequired ? Visibility.Visible : Visibility.Collapsed;
        }

        private void ShowProgress(PreviewStep[] steps)
        {
            int reviewed = steps.Count(step => !step.IsActive && step.Status != "Queued");
            OverallProgress.Maximum = steps.Length;
            OverallProgress.Value = reviewed;
            ProgressText.Text = reviewed + " of " + steps.Length + " steps processed";
            OperationProgress.Visibility = steps.Any(step => step.IsActive) ? Visibility.Visible : Visibility.Collapsed;
            Packages.ItemsSource = null;
            Packages.ItemsSource = steps;
        }

        private static bool IsRunError(Exception error) =>
            error is InvalidOperationException || error is IOException || error is UnauthorizedAccessException ||
            error is System.ComponentModel.Win32Exception || error is System.Runtime.Serialization.SerializationException ||
            error is System.Management.ManagementException || error is COMException;

        private static void SaveSelection(string selection)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(SelectionFile));
            string temporary = SelectionFile + "." + Guid.NewGuid().ToString("N");
            try
            {
                File.WriteAllText(temporary, selection);
                if (File.Exists(SelectionFile)) File.Replace(temporary, SelectionFile, null);
                else File.Move(temporary, SelectionFile);
            }
            finally
            {
                if (File.Exists(temporary)) File.Delete(temporary);
            }
        }
    }
}
