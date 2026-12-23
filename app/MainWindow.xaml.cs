using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;

namespace NavWin
{
    public partial class MainWindow : Window
    {
        private static readonly string SelectionFile = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "nav-win", "pilot-selection.txt");
        private bool initialized;
        private bool applying;
        private RecipePreferences preferences = new RecipePreferences();
        private readonly Dictionary<string, CheckBox> componentChoices =
            new Dictionary<string, CheckBox>(StringComparer.OrdinalIgnoreCase);

        private string ComponentSelection => string.Join(",", componentChoices
            .Where(component => component.Value.IsChecked == true).Select(component => component.Key));

        [DataContract]
        private sealed class PackageEntry
        {
            [DataMember(Name = "name")] public string Name { get; set; }
        }

        private void LoadComponentChoices()
        {
            string path = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "pilot", "packages.json");
            var serializer = new DataContractJsonSerializer(typeof(Dictionary<string, PackageEntry>),
                new DataContractJsonSerializerSettings { UseSimpleDictionaryFormat = true });
            using (var stream = File.OpenRead(path))
            {
                var packages = (Dictionary<string, PackageEntry>)serializer.ReadObject(stream);
                foreach (var package in packages.Where(package => !string.IsNullOrEmpty(package.Value?.Name)))
                {
                    if (package.Key.Any(character => !char.IsLetterOrDigit(character)))
                        throw new InvalidDataException("Invalid package identifier in the bundle.");
                    bool required = package.Key.Equals("T3Code", StringComparison.OrdinalIgnoreCase);
                    var choice = new CheckBox
                    {
                        Content = required ? package.Value.Name + " (required)" : package.Value.Name,
                        IsEnabled = !required,
                        IsChecked = required,
                        Margin = new Thickness(0, 0, 22, 6)
                    };
                    choice.Checked += Selection_Changed;
                    choice.Unchecked += Selection_Changed;
                    componentChoices.Add(package.Key, choice);
                    SelectionPanel.Children.Add(choice);
                }
            }
        }

        private void SetComponentChoices(IEnumerable<string> selections)
        {
            var selected = new HashSet<string>(selections, StringComparer.OrdinalIgnoreCase);
            if (selected.Contains("Ubuntu") || selected.Contains("Docker")) selected.Add("WSL");
            foreach (var choice in componentChoices)
                choice.Value.IsChecked = !choice.Value.IsEnabled || selected.Contains(choice.Key);
        }

        public MainWindow()
        {
            InitializeComponent();
            Loaded += async (_, __) =>
            {
                if (initialized) return;
                try
                {
                    LoadComponentChoices();
                    var plan = SavedPlan.Read();
                    preferences = plan?.Preferences ?? preferences;
                    bool pending = plan?.Result?.RestartRequired == true;
                    bool afterRestart = pending && plan.Boot != SavedPlan.CurrentBoot();
                    if (Environment.GetCommandLineArgs().Contains("--resume") && !afterRestart)
                    {
                        Close();
                        return;
                    }
                    var saved = pending ? plan.Selection.Split(',') : File.Exists(SelectionFile)
                        ? File.ReadAllText(SelectionFile).Split(',')
                        : new[] { "WSL", "Ubuntu", "Docker", "PostgreSQL" };
                    SetComponentChoices(saved);
                    initialized = true;
                    UpdateButtons();
                    if (afterRestart)
                        await RunAsync(true, true);
                    else if (pending)
                        ShowResult(plan.Result, true);
                    else
                        await RunAsync(false);
                }
                catch (Exception error) when (IsRunError(error) || error is SerializationException)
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
            if (componentChoices.TryGetValue("wsl", out var wsl) &&
                componentChoices.TryGetValue("ubuntu", out var ubuntu) &&
                componentChoices.TryGetValue("docker", out var docker))
            {
                bool needsWsl = ubuntu.IsChecked == true || docker.IsChecked == true;
                if (needsWsl) wsl.IsChecked = true;
                wsl.IsEnabled = !needsWsl;
            }
            RefreshButton.IsEnabled = ApplyButton.IsEnabled = true;
        }

        private async void Configuration_Click(object sender, RoutedEventArgs e)
        {
            var copy = preferences.Copy();
            copy.Components = ComponentSelection;
            var dialog = new RecipeWindow(copy) { Owner = this };
            if (dialog.ShowDialog() != true) return;
            preferences = dialog.Preferences;
            initialized = false;
            SetComponentChoices((preferences.Components ?? ComponentSelection).Split(','));
            initialized = true;
            UpdateButtons();
            await RunAsync(false);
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

        private async Task RunAsync(bool apply, bool resuming = false)
        {
            string selection = ComponentSelection;
            if (selection.Length == 0) selection = "None";

            applying = apply;
            RestartActions.Visibility = Visibility.Collapsed;
            SelectionPanel.IsEnabled = false;
            ConfigurationButton.IsEnabled = false;
            RefreshButton.IsEnabled = false;
            ApplyButton.IsEnabled = false;
            Summary.Text = apply ? "Starting installation and verification…" : "Checking this PC and the local bundle…";
            Packages.ItemsSource = null;
            ProgressPanel.Visibility = Visibility.Collapsed;
            OperationProgress.Visibility = Visibility.Collapsed;
            try
            {
                string boot = apply ? SavedPlan.CurrentBoot() : null;
                var quiet = new Progress<string>(_ => { });
                var preview = await PilotPreview.RunAsync(AppDomain.CurrentDomain.BaseDirectory, selection, false, quiet, preferences);
                if (!apply)
                {
                    ShowResult(preview, false);
                    return;
                }
                if (!resuming && preview.Steps.Any(step => step.IsConfiguration))
                {
                    ShowResult(preview, false);
                    if (MessageBox.Show(this, "Apply the selected settings, including any replacements shown in the preview?",
                        "Confirm configuration", MessageBoxButton.OKCancel) != MessageBoxResult.OK) return;
                }
                SaveSelection(selection);
                var progressRows = preview.Steps.Select(step => new PreviewStep { Name = step.Name, Status = "Queued" })
                    .Concat(selection.Split(',').Where(name => name != "None")
                        .Select(name => new PreviewStep { Name = name + " verification", Status = "Queued" })).ToArray();
                ProgressPanel.Visibility = Visibility.Visible;
                ShowProgress(progressRows);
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
                var result = await PilotPreview.RunAsync(AppDomain.CurrentDomain.BaseDirectory, selection, true, progress, preferences, resuming);
                ShowResult(result, apply);
                if (apply)
                {
                    try
                    {
                        SavedPlan.Save(selection, boot, result, preferences);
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
                int bitLockerIndex = Array.FindIndex(result.Steps, step => step.Status == "BitLockerSetup");
                if (!result.RestartRequired && bitLockerIndex >= 0)
                {
                    var wizard = new BitLockerWindow { Owner = this };
                    wizard.ShowDialog();
                    if (wizard.SetupSubmitted)
                    {
                        var current = await PilotPreview.RunAsync(AppDomain.CurrentDomain.BaseDirectory, selection, false, quiet, preferences);
                        var bitLocker = current.Steps.FirstOrDefault(step => step.Name == result.Steps[bitLockerIndex].Name);
                        if (bitLocker != null)
                        {
                            result.Steps[bitLockerIndex] = bitLocker;
                            ShowResult(result, true);
                        }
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
                ConfigurationButton.IsEnabled = true;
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
