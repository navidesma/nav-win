using System;
using System.Diagnostics;
using System.Runtime.InteropServices;

namespace NavWin
{
    internal sealed class TaskbarIcon : IDisposable
    {
        private const int SetIconMessage = 0x0080;
        private static readonly Guid AppModelPropertySet = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");
        private IntPtr largeIcon;
        private IntPtr smallIcon;

        internal void Apply(IntPtr window)
        {
            string executable = typeof(App).Assembly.Location;
            ExtractIconEx(executable, 0, out largeIcon, out smallIcon, 1);
            if (largeIcon != IntPtr.Zero) SendMessage(window, SetIconMessage, new IntPtr(1), largeIcon);
            if (smallIcon != IntPtr.Zero) SendMessage(window, SetIconMessage, IntPtr.Zero, smallIcon);

            var interfaceId = typeof(IPropertyStore).GUID;
            int result = SHGetPropertyStoreForWindow(window, ref interfaceId, out IPropertyStore store);
            if (result < 0) return;
            try
            {
                // Set relaunch properties before publishing the window's explicit AppUserModelID.
                SetProperty(store, 2, "\"" + executable + "\"");
                SetProperty(store, 3, executable + ",0");
                SetProperty(store, 4, "nav-win");
                SetProperty(store, 5, App.AppId);
            }
            catch (COMException error)
            {
                Trace.TraceWarning("Could not configure the nav-win taskbar entry: {0}", error.Message);
            }
            finally { Marshal.ReleaseComObject(store); }
        }

        private static void SetProperty(IPropertyStore store, uint id, string text)
        {
            var key = new PropertyKey { Format = AppModelPropertySet, Id = id };
            var value = new StringProperty { Type = 31, Text = Marshal.StringToCoTaskMemUni(text) }; // VT_LPWSTR
            try { store.SetValue(ref key, ref value); }
            finally { Marshal.FreeCoTaskMem(value.Text); }
        }

        public void Dispose()
        {
            if (largeIcon != IntPtr.Zero) DestroyIcon(largeIcon);
            if (smallIcon != IntPtr.Zero && smallIcon != largeIcon) DestroyIcon(smallIcon);
            largeIcon = smallIcon = IntPtr.Zero;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct PropertyKey
        {
            internal Guid Format;
            internal uint Id;
        }

        [StructLayout(LayoutKind.Explicit, Size = 24)]
        private struct StringProperty
        {
            [FieldOffset(0)] internal ushort Type;
            [FieldOffset(8)] internal IntPtr Text;
        }

        [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IPropertyStore
        {
            void GetCount(out uint count);
            void GetAt(uint index, out PropertyKey key);
            void GetValue(ref PropertyKey key, out StringProperty value);
            void SetValue(ref PropertyKey key, ref StringProperty value);
        }

        [DllImport("shell32.dll")]
        private static extern int SHGetPropertyStoreForWindow(IntPtr window, ref Guid interfaceId, out IPropertyStore store);

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        private static extern uint ExtractIconEx(string file, int index, out IntPtr large, out IntPtr small, uint count);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr SendMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll")]
        private static extern bool DestroyIcon(IntPtr icon);
    }
}
