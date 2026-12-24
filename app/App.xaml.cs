using System.Runtime.InteropServices;
using System.Windows;

namespace NavWin
{
    public partial class App : Application
    {
        internal const string AppId = "NavWin.Provisioning";

        [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern int SetCurrentProcessExplicitAppUserModelID(string appId);

        protected override void OnStartup(StartupEventArgs e)
        {
            SetCurrentProcessExplicitAppUserModelID(AppId);
            base.OnStartup(e);
        }
    }
}
