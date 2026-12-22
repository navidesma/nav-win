using System;
using System.Windows;
using Microsoft.Win32;

namespace NavWin
{
    public partial class RecipeWindow : Window
    {
        internal RecipePreferences Preferences => (RecipePreferences)DataContext;

        internal RecipeWindow(RecipePreferences preferences)
        {
            InitializeComponent();
            DataContext = preferences;
        }

        private void Save_Click(object sender, RoutedEventArgs e) => DialogResult = true;

        private void Import_Click(object sender, RoutedEventArgs e)
        {
            var dialog = new OpenFileDialog { Filter = "nav-win profiles (*.json)|*.json" };
            if (dialog.ShowDialog(this) == true)
                UseProfile(() => DataContext = RecipePreferences.Import(dialog.FileName));
        }

        private void Export_Click(object sender, RoutedEventArgs e)
        {
            var dialog = new SaveFileDialog { Filter = "nav-win profiles (*.json)|*.json", DefaultExt = ".json" };
            if (dialog.ShowDialog(this) == true)
                UseProfile(() => Preferences.Export(dialog.FileName));
        }

        private void UseProfile(Action operation)
        {
            try { operation(); }
            catch (Exception error) when (error is System.IO.IOException ||
                                          error is UnauthorizedAccessException ||
                                          error is System.Runtime.Serialization.SerializationException)
            {
                MessageBox.Show(this, error.Message, "Configuration profile");
            }
        }
    }
}
