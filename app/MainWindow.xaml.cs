using System;
using System.IO;
using System.Linq;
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
                    var saved = File.Exists(SelectionFile)
                        ? File.ReadAllText(SelectionFile).Split(',')
                        : new[] { "WSL", "Ubuntu", "Docker" };
                    WslChoice.IsChecked = saved.Contains("WSL");
                    UbuntuChoice.IsChecked = saved.Contains("Ubuntu");
                    DockerChoice.IsChecked = saved.Contains("Docker");
                    initialized = true;
                    UpdateButtons();
                    await RunAsync(false);
                }
                catch (Exception error) when (error is IOException || error is UnauthorizedAccessException)
                {
                    initialized = true;
                    UpdateButtons();
                    Summary.Text = "Could not read the saved selection. " + error.Message;
                }
            };
            Closing += (_, e) => { if (applying) e.Cancel = true; };
        }

        private void Selection_Changed(object sender, RoutedEventArgs e)
        {
            if (!initialized) return;
            UpdateButtons();
            Packages.ItemsSource = null;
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
            SelectionPanel.IsEnabled = false;
            RefreshButton.IsEnabled = false;
            ApplyButton.IsEnabled = false;
            Summary.Text = apply ? "Starting installation and verification…" : "Checking this PC and the local bundle…";
            Packages.ItemsSource = null;
            try
            {
                if (apply) SaveSelection(selection);
                var progress = new Progress<string>(step => Summary.Text = "Running " + step + "…");
                var result = await PilotPreview.RunAsync(AppDomain.CurrentDomain.BaseDirectory, selection, apply, progress);
                Packages.ItemsSource = result.Steps;
                Summary.Text = result.Summary;
            }
            catch (Exception error) when (error is InvalidOperationException ||
                                          error is IOException ||
                                          error is UnauthorizedAccessException ||
                                          error is System.ComponentModel.Win32Exception ||
                                          error is System.Runtime.Serialization.SerializationException)
            {
                Summary.Text = "Could not complete the run. " + error.Message;
            }
            finally
            {
                applying = false;
                SelectionPanel.IsEnabled = true;
                UpdateButtons();
            }
        }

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
