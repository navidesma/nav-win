using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;

namespace NavWin
{
    public partial class MainWindow : Window
    {
        private static readonly string SelectionFile = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "nav-win", "pilot-selection.txt");
        private bool initialized;
        private bool applying;
        private bool busy;
        private InstallControls installControls;
        private PreviewStep activeApp;
        private readonly Stopwatch appElapsed = new Stopwatch();
        private readonly DispatcherTimer skipTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        private bool pauseRequested;
        private bool runPaused;
        private bool skipRequested;
        private bool editingPausedRun;
        private readonly TaskbarIcon taskbarIcon = new TaskbarIcon();
        private RecipePreferences preferences = new RecipePreferences();
        private enum WizardPage { Apps, Configuration, Install }
        private WizardPage page;
        private readonly Dictionary<string, CheckBox> componentChoices =
            new Dictionary<string, CheckBox>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, ContentControl> appStatusLabels =
            new Dictionary<string, ContentControl>(StringComparer.OrdinalIgnoreCase);
        private static string AppDirectory => AppDomain.CurrentDomain.BaseDirectory;

        private string ComponentSelection => string.Join(",", componentChoices
            .Where(component => component.Value.IsChecked == true).Select(component => component.Key));

        [DataContract]
        private sealed class PackageEntry
        {
            [DataMember(Name = "name")] public string Name { get; set; }
        }

        private void LoadComponentChoices()
        {
            string path = Path.Combine(AppDirectory, "pilot", "packages.json");
            var serializer = new DataContractJsonSerializer(typeof(Dictionary<string, PackageEntry>),
                new DataContractJsonSerializerSettings { UseSimpleDictionaryFormat = true });
            using (var stream = File.OpenRead(path))
            {
                var packages = (Dictionary<string, PackageEntry>)serializer.ReadObject(stream);
                if (packages == null || !packages.Values.Any(package => !string.IsNullOrEmpty(package?.Name)))
                    throw new InvalidDataException("The bundle does not list any apps.");
                foreach (var package in packages.Where(package => !string.IsNullOrEmpty(package.Value?.Name) &&
                    !package.Key.Equals("sandbox", StringComparison.OrdinalIgnoreCase))
                    .OrderBy(package => package.Key.Equals("postgresql", StringComparison.OrdinalIgnoreCase)))
                {
                    if (package.Key.Any(character => !char.IsLetterOrDigit(character)))
                        throw new InvalidDataException("Invalid package identifier in the bundle.");
                    var icon = new Image
                    {
                        Source = LoadAppIcon(package.Key),
                        Width = 32, Height = 32, Margin = new Thickness(0, 0, 11, 0)
                    };
                    DockPanel.SetDock(icon, Dock.Left);
                    var status = new ContentControl
                    {
                        Content = "Checking installation",
                        ContentTemplate = (DataTemplate)FindResource("AppStatusText"),
                        HorizontalContentAlignment = HorizontalAlignment.Stretch,
                        Focusable = false
                    };
                    var labels = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
                    labels.Children.Add(new TextBlock
                    {
                        Text = package.Value.Name, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap
                    });
                    labels.Children.Add(status);
                    var content = new DockPanel();
                    content.Children.Add(icon);
                    content.Children.Add(labels);
                    var choice = new CheckBox
                    {
                        Content = content,
                        Style = (Style)FindResource("AppChoice")
                    };
                    System.Windows.Automation.AutomationProperties.SetName(choice, package.Value.Name);
                    choice.Checked += Selection_Changed;
                    choice.Unchecked += Selection_Changed;
                    componentChoices.Add(package.Key, choice);
                    appStatusLabels.Add(package.Key, status);
                    SelectionPanel.Children.Add(choice);
                }
            }
        }

        private ImageSource LoadAppIcon(string id)
        {
            try { return new BitmapImage(new Uri("pack://application:,,,/Assets/Apps/" + id.ToLowerInvariant() + ".png")); }
            catch (IOException) { return Icon; }
        }

        private void SetComponentChoices(IEnumerable<string> selections)
        {
            var selected = new HashSet<string>(selections, StringComparer.OrdinalIgnoreCase);
            bool wasInitialized = initialized;
            initialized = false;
            try
            {
                foreach (var choice in componentChoices)
                    choice.Value.IsChecked = selected.Contains(choice.Key);
            }
            finally { initialized = wasInitialized; }
        }

        public MainWindow()
        {
            InitializeComponent();
            skipTimer.Tick += (_, __) => UpdateInstallControls();
            ShowPage(WizardPage.Apps);
            Loaded += async (_, __) =>
            {
                if (initialized) return;
                try
                {
                    LoadComponentChoices();
                    SavedPlan plan = null;
                    string stateError = null;
                    bool pending = false;
                    bool afterRestart = false;
                    try
                    {
                        plan = SavedPlan.Read();
                        pending = plan?.Result?.RestartRequired == true;
                        if (pending && (string.IsNullOrEmpty(plan.Selection) || plan.Result.Steps == null))
                            throw new InvalidDataException("The pending plan is incomplete.");
                        afterRestart = pending && plan.Boot != SavedPlan.CurrentBoot();
                        if (afterRestart && plan.Result.Paused) pending = afterRestart = false;
                    }
                    catch (Exception error) when (IsRunError(error))
                    {
                        stateError = "Could not load the saved plan. " + error.Message;
                        plan = null;
                        pending = false;
                    }
                    preferences = plan?.Preferences ?? preferences;
                    ConfigurationPage.DataContext = preferences;
                    if (Environment.GetCommandLineArgs().Contains("--resume") && !afterRestart && stateError == null)
                    {
                        Close();
                        return;
                    }
                    var saved = Array.Empty<string>();
                    try
                    {
                        if (pending) saved = plan.Selection.Split(',');
                        else if (File.Exists(SelectionFile)) saved = File.ReadAllText(SelectionFile).Split(',');
                    }
                    catch (Exception error) when (IsRunError(error))
                    {
                        stateError = "Could not load the saved app selection. " + error.Message;
                    }
                    if (pending && saved.Contains("sandbox", StringComparer.OrdinalIgnoreCase)) preferences.Sandbox = true;
                    SetComponentChoices(saved);
                    initialized = true;
                    ShowPage(afterRestart || pending ? WizardPage.Install : WizardPage.Apps);
                    if (stateError != null) Summary.Text = stateError;
                    if (afterRestart)
                        await RunAsync(true, true);
                    else if (pending)
                        ShowResult(plan.Result, true);
                    await RefreshInventoryAsync();
                }
                catch (Exception error) when (IsRunError(error))
                {
                    SelectionPanel.IsEnabled = false;
                    UpdateButtons();
                    Summary.Text = "Could not open the provisioning wizard. " + error.Message;
                }
            };
            Closing += (_, e) => { if (applying) e.Cancel = true; };
        }

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            taskbarIcon.Apply(new System.Windows.Interop.WindowInteropHelper(this).Handle);
        }

        protected override void OnClosed(EventArgs e)
        {
            base.OnClosed(e);
            taskbarIcon.Dispose();
        }

        private void Selection_Changed(object sender, RoutedEventArgs e)
        {
            if (!initialized) return;
            UpdateButtons();
            if (page == WizardPage.Apps) UpdateAppSummary();
        }

        private void UpdateButtons()
        {
            if (componentChoices.TryGetValue("wsl", out var wsl) &&
                componentChoices.TryGetValue("ubuntu", out var ubuntu) &&
                componentChoices.TryGetValue("docker", out var docker))
            {
                bool required = ubuntu.IsChecked == true || docker.IsChecked == true;
                if (required) wsl.IsChecked = true;
                wsl.IsEnabled = !required;
            }
            NextButton.IsEnabled = ApplyButton.IsEnabled = initialized && !busy;
            BackButton.IsEnabled = initialized && (!busy || (runPaused && pauseRequested && !editingPausedRun));
            RestartActions.IsEnabled = !busy;
            UpdateInstallControls();
        }

        private void UpdateInstallControls()
        {
            InstallActions.Visibility = installControls != null ? Visibility.Visible : Visibility.Collapsed;
            PauseButton.Content = runPaused ? "_Resume" : "_Pause";
            PauseButton.IsEnabled = installControls?.IsConnected == true && pauseRequested == runPaused && !editingPausedRun;
            SkipButton.Visibility = activeApp != null && !runPaused && appElapsed.Elapsed.TotalSeconds >= 30
                ? Visibility.Visible : Visibility.Collapsed;
            SkipButton.IsEnabled = !skipRequested;
            SkipButton.Content = skipRequested ? "Skip requested…" : "_Skip " + activeApp?.Name;
        }

        private void ShowPage(WizardPage target)
        {
            page = target;
            AppsPage.Visibility = target == WizardPage.Apps ? Visibility.Visible : Visibility.Collapsed;
            ConfigurationPage.Visibility = target == WizardPage.Configuration ? Visibility.Visible : Visibility.Collapsed;
            InstallPage.Visibility = target == WizardPage.Install ? Visibility.Visible : Visibility.Collapsed;
            NextButton.Visibility = target == WizardPage.Install ? Visibility.Collapsed : Visibility.Visible;
            ApplyButton.Visibility = target == WizardPage.Install ? Visibility.Visible : Visibility.Collapsed;
            BackButton.Visibility = target == WizardPage.Apps ? Visibility.Collapsed : Visibility.Visible;
            RestartActions.Visibility = Visibility.Collapsed;
            var labels = new[] { AppsStep, ConfigurationStep, InstallStep };
            foreach (var label in labels) label.ClearValue(TextBlock.ForegroundProperty);
            labels[(int)target].Foreground = Brushes.White;
            if (target == WizardPage.Apps) UpdateAppSummary();
            else Summary.Text = target == WizardPage.Configuration ? "Review the selected settings." : "Preparing the installation plan.";
            UpdateButtons();
        }

        private void UpdateAppSummary()
        {
            int count = componentChoices.Values.Count(choice => choice.IsChecked == true);
            Summary.Text = count == 1 ? "1 app selected" : count + " apps selected";
        }

        private async Task RefreshInventoryAsync()
        {
            var installedApps = new Dictionary<string, InstalledApp>(StringComparer.OrdinalIgnoreCase);
            PilotPreview.SettingsInventory settings = null;
            try
            {
                var inventory = await PilotPreview.ReadInventoryAsync(AppDirectory);
                foreach (var app in inventory.Apps) installedApps[app.Id] = app;
                settings = inventory.Settings;
                AppsPage.ToolTip = null;
            }
            catch (Exception error) when (IsRunError(error))
            {
                AppsPage.ToolTip = error.Message;
            }
            var statusText = (DataTemplate)FindResource("AppStatusText");
            var existingStatus = (DataTemplate)FindResource("ExistingAppStatus");
            foreach (var app in appStatusLabels)
            {
                installedApps.TryGetValue(app.Key, out var installed);
                string status = installed?.Status;
                string text;
                switch (status)
                {
                    case "NavWin": text = "Installed by nav-win"; break;
                    case "Existing": text = "Already installed"; break;
                    case "PendingRestart": text = "Setup awaiting restart"; break;
                    case "PendingVerification": text = "Installed · restart verification pending"; break;
                    case "Absent": text = "Not installed"; break;
                    default: text = "Installation status unavailable"; break;
                }
                if (!string.IsNullOrWhiteSpace(installed?.Version))
                    text += " · " + installed.Version;
                bool existing = status == "Existing";
                app.Value.Content = text;
                app.Value.ContentTemplate = existing ? existingStatus : statusText;
                string existingHelp = text + ". No matching nav-win installation record.";
                var choice = componentChoices[app.Key];
                choice.ToolTip = existing ? existingHelp : null;
                System.Windows.Automation.AutomationProperties.SetHelpText(choice, existing ? existingHelp : text);
            }
            installedApps.TryGetValue("sandbox", out var sandboxApp);
            string sandbox = sandboxApp?.Status;
            SandboxStatus.Text = sandbox == "NavWin" ? "Enabled by nav-win" :
                sandbox == "Existing" ? "Enabled outside nav-win or untracked" :
                sandbox == "PendingRestart" ? "Setup awaiting restart" :
                sandbox == "PendingVerification" ? "Enabled · restart verification pending" :
                sandbox == "Absent" ? "Disabled" : "Feature status unavailable";
            GitNameStatus.Text = settings?.Git == null ? "Current name unavailable" :
                "Current: " + (string.IsNullOrEmpty(settings.Git.Name) ? "Not set" : settings.Git.Name);
            GitEmailStatus.Text = settings?.Git == null ? "Current email unavailable" :
                "Current: " + (string.IsNullOrEmpty(settings.Git.Email) ? "Not set" : settings.Git.Email);
            UacStatus.Text = settings?.Uac == null ? "UAC status unavailable" : "Current: " + settings.Uac;
            PowerShellStatus.Text = settings?.PowerShell ?? "Script policy status unavailable";
        }

        private void Back_Click(object sender, RoutedEventArgs e)
        {
            if (runPaused)
            {
                if (installControls?.Send("Edit") != true) return;
                editingPausedRun = true;
                Summary.Text = "Opening the plan for changes…";
                UpdateButtons();
                return;
            }
            ShowPage(page == WizardPage.Install ? WizardPage.Configuration : WizardPage.Apps);
        }

        private void Pause_Click(object sender, RoutedEventArgs e)
        {
            bool resume = runPaused;
            if (installControls?.Send(resume ? "Resume" : "Pause") != true) return;
            pauseRequested = !resume;
            Summary.Text = resume ? "Continuing installation…" : "Pausing after the current step.";
            UpdateButtons();
        }

        private void Skip_Click(object sender, RoutedEventArgs e)
        {
            if (activeApp == null || installControls?.Send("Skip\t" + activeApp.Name) != true) return;
            skipRequested = true;
            Summary.Text = "Skip requested. Windows may need time to finish a setup operation already in progress.";
            UpdateInstallControls();
        }

        private async void Next_Click(object sender, RoutedEventArgs e)
        {
            if (page == WizardPage.Apps) ShowPage(WizardPage.Configuration);
            else
            {
                ShowPage(WizardPage.Install);
                await RunAsync(false);
            }
        }

        private void Import_Click(object sender, RoutedEventArgs e)
        {
            var dialog = new OpenFileDialog { Filter = "nav-win profiles (*.json)|*.json" };
            if (dialog.ShowDialog(this) != true) return;
            try
            {
                var imported = RecipePreferences.Import(dialog.FileName);
                if (imported.Components != null)
                {
                    var selected = imported.Components.Split(',');
                    if (selected.Contains("sandbox", StringComparer.OrdinalIgnoreCase)) imported.Sandbox = true;
                    SetComponentChoices(selected);
                }
                preferences = imported;
                ConfigurationPage.DataContext = preferences;
                Summary.Text = "Profile loaded. Use Back to review its app selection.";
                UpdateButtons();
            }
            catch (Exception error) when (IsRunError(error))
            {
                MessageBox.Show(this, error.Message, "Configuration profile");
            }
        }

        private void Export_Click(object sender, RoutedEventArgs e)
        {
            var dialog = new SaveFileDialog { Filter = "nav-win profiles (*.json)|*.json", DefaultExt = ".json" };
            if (dialog.ShowDialog(this) != true) return;
            try
            {
                var profile = preferences.Copy();
                profile.Components = ComponentSelection;
                profile.Export(dialog.FileName);
                Summary.Text = "Profile exported.";
            }
            catch (Exception error) when (IsRunError(error))
            {
                MessageBox.Show(this, error.Message, "Configuration profile");
            }
        }

        private async void Apply_Click(object sender, RoutedEventArgs e) => await RunAsync(true);

        private async void Restart_Click(object sender, RoutedEventArgs e)
        {
            busy = true;
            UpdateButtons();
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
                busy = false;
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
            busy = true;
            RestartActions.Visibility = Visibility.Collapsed;
            UpdateButtons();
            Summary.Text = apply ? "Starting installation and verification…" : "Checking this PC and the local bundle…";
            Packages.ItemsSource = null;
            OverallProgress.Value = 0;
            ProgressText.Text = "Preparing the installation plan…";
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
                var names = preview.Steps.Select(step => step.Name).ToList();
                bool postgres = names.Remove("PostgreSQL");
                foreach (var name in new[] { "WSL", "Ubuntu", "Docker", "Git" }.Where(names.Contains).ToArray())
                    names.Add(name + " verification");
                if (postgres) names.Add("PostgreSQL");
                var progressRows = new ObservableCollection<PreviewStep>(
                    names.Select(name => new PreviewStep { Name = name, Status = "Queued" }));
                Packages.ItemsSource = progressRows;
                ShowProgress(progressRows);
                var controls = new InstallControls();
                installControls = controls;
                Summary.Text = "";
                skipTimer.Start();
                UpdateButtons();
                var progress = new Progress<string>(message =>
                {
                    if (installControls != controls) return;
                    var fields = message.Split(new[] { '\t' }, 3);
                    if (fields.Length < 2) return;
                    string status = fields[0];
                    if (status == "Paused" || status == "Resumed")
                    {
                        runPaused = pauseRequested = status == "Paused";
                        Summary.Text = runPaused ? "Paused. Resume here or go back to change the plan." : "";
                        ShowProgress(progressRows);
                        UpdateButtons();
                        return;
                    }
                    var row = progressRows.FirstOrDefault(step => step.Name == fields[1]);
                    if (row == null)
                    {
                        row = new PreviewStep { Name = fields[1], Status = "Queued" };
                        progressRows.Add(row);
                    }
                    string detail = fields.Length == 3 ? fields[2] : "";
                    if (status == "Detail")
                    {
                        row.AddDetail(detail);
                        return;
                    }
                    row.Status = status == "Ready" ? "Completed" : status;
                    if (detail == "App")
                    {
                        activeApp = row;
                        skipRequested = false;
                        appElapsed.Restart();
                    }
                    else if (activeApp == row && !row.IsActive)
                    {
                        activeApp = null;
                        if (skipRequested && !pauseRequested) Summary.Text = "";
                        skipRequested = false;
                    }
                    ShowProgress(progressRows);
                    UpdateInstallControls();
                });
                var appliedPreferences = preferences.Copy();
                if (!resuming) appliedPreferences.MachinePowerShellPolicyApproved = appliedPreferences.PowerShell;
                var result = await PilotPreview.RunAsync(AppDirectory, selection, true, progress, appliedPreferences, resuming, controls);
                ClearInstallControls();
                try
                {
                    KeepPendingRestarts(result, boot);
                    ShowResult(result, true);
                    SavedPlan.Save(selection, boot, result, appliedPreferences);
                    SavedPlan.UpdateLogonTask(result.RestartRequired && !result.Paused);
                    if (result.RestartRequired && !result.Paused)
                        Summary.Text = "Restart needed for " + result.RestartSteps +
                            ". nav-win will continue at your next sign-in after restarting.";
                }
                catch (Exception error) when (IsRunError(error))
                {
                    ShowResult(result, true);
                    Summary.Text += " Could not update automatic resume. " + error.Message;
                }
                int bitLockerIndex = Array.FindIndex(result.Steps, step => step.Status == "BitLockerSetup");
                if (!result.Paused && !result.RestartRequired && bitLockerIndex >= 0)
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
                if (!resuming) await RefreshInventoryAsync();
            }
            catch (Exception error) when (IsRunError(error))
            {
                Summary.Text = "Could not complete the run. " + error.Message + " Click Apply and verify to retry.";
            }
            finally
            {
                ClearInstallControls();
                applying = false;
                busy = false;
                OperationProgress.Visibility = Visibility.Collapsed;
                bool openConfiguration = editingPausedRun;
                editingPausedRun = false;
                if (openConfiguration) ShowPage(WizardPage.Configuration);
                else UpdateButtons();
            }
        }

        private void ClearInstallControls()
        {
            installControls = null;
            activeApp = null;
            pauseRequested = runPaused = skipRequested = false;
            skipTimer.Stop();
            UpdateButtons();
        }

        private static void KeepPendingRestarts(PilotPreview result, string boot)
        {
            SavedPlan previous;
            try { previous = SavedPlan.Read(); }
            catch (Exception error) when (IsRunError(error)) { return; }
            if (previous?.Boot != boot || previous.Result?.RestartRequired != true) return;
            var currentRestarts = result.Steps.Where(step => step.Status == "Restart").Select(step => step.Name);
            var pending = (previous.Result.Steps ?? Array.Empty<PreviewStep>()).Where(step =>
                step?.Status == "Restart" && !currentRestarts.Contains(step.Name)).ToArray();
            var names = pending.Select(step => step.Name);
            result.Steps = result.Steps.Where(step => !names.Contains(step.Name)).Concat(pending).ToArray();
            result.RestartRequired |= pending.Length > 0;
        }

        private void ShowResult(PilotPreview result, bool applied)
        {
            if (applied)
            {
                foreach (var step in result.Steps.Where(step => step.Status == "Ready"))
                    step.Status = "Completed";
                ShowProgress(result.Steps);
            }
            else
            {
                OverallProgress.Maximum = Math.Max(1, result.Steps.Length);
                OverallProgress.Value = 0;
                ProgressText.Text = result.Steps.Length == 0 ? "No steps selected" : result.Steps.Length + " steps in the plan";
            }
            Packages.ItemsSource = result.Steps;
            Summary.Text = result.Summary;
            RestartActions.Visibility = result.RestartRequired ? Visibility.Visible : Visibility.Collapsed;
        }

        private void ShowProgress(ICollection<PreviewStep> steps)
        {
            int reviewed = steps.Count(step => !step.IsActive && step.Status != "Queued");
            OverallProgress.Maximum = Math.Max(1, steps.Count);
            OverallProgress.Value = reviewed;
            var active = steps.FirstOrDefault(step => step.IsActive);
            ProgressText.Text = reviewed + " of " + steps.Count + " steps processed" +
                (active == null ? "" : " · " + active.Name + " · " + active.StatusLabel);
            OperationProgress.Visibility = active != null ? Visibility.Visible : Visibility.Collapsed;
        }

        private static bool IsRunError(Exception error) =>
            error is InvalidOperationException || error is IOException || error is UnauthorizedAccessException ||
            error is InvalidDataException ||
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
