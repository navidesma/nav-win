using System;
using System.IO;
using System.Management;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Security.Principal;

namespace NavWin
{
    [DataContract]
    internal sealed class SavedPlan
    {
        private static readonly string PathName = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "nav-win", "pilot-plan.json");
        private static readonly DataContractJsonSerializer Serializer = new DataContractJsonSerializer(typeof(SavedPlan));
        private static string Executable => typeof(SavedPlan).Assembly.Location;

        [DataMember] public string Selection { get; set; }
        [DataMember] public string Boot { get; set; }
        [DataMember] public string AppPath { get; set; }
        [DataMember] public PilotPreview Result { get; set; }
        [DataMember] public RecipePreferences Preferences { get; set; }

        public static string CurrentBoot()
        {
            using (var query = new ManagementObjectSearcher("SELECT LastBootUpTime FROM Win32_OperatingSystem"))
            using (var systems = query.Get())
            {
                foreach (ManagementObject system in systems)
                using (system)
                    return ManagementDateTimeConverter.ToDateTime((string)system["LastBootUpTime"])
                        .ToUniversalTime().ToString("o");
            }
            throw new InvalidOperationException("Could not determine when Windows started.");
        }

        public static SavedPlan Read()
        {
            if (!File.Exists(PathName)) return null;
            using (var file = File.OpenRead(PathName))
            {
                var plan = (SavedPlan)Serializer.ReadObject(file);
                return plan != null && string.Equals(plan.AppPath, Executable, StringComparison.OrdinalIgnoreCase)
                    ? plan : null;
            }
        }

        public static void Save(string selection, string boot, PilotPreview result, RecipePreferences preferences)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(PathName));
            string temporary = PathName + "." + Guid.NewGuid().ToString("N");
            try
            {
                using (var file = File.Create(temporary))
                    Serializer.WriteObject(file, new SavedPlan { Selection = selection, Boot = boot, AppPath = Executable, Result = result, Preferences = preferences });
                if (File.Exists(PathName)) File.Replace(temporary, PathName, null);
                else File.Move(temporary, PathName);
            }
            finally
            {
                if (File.Exists(temporary)) File.Delete(temporary);
            }
        }

        public static void UpdateLogonTask(bool pending)
        {
            string user;
            using (var identity = WindowsIdentity.GetCurrent()) user = identity.User.Value;
            string taskName = "nav-win resume " + user;
            dynamic service = Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service", true));
            service.Connect();
            dynamic folder = service.GetFolder(@"\");
            if (!pending)
            {
                try { folder.DeleteTask(taskName, 0); }
                catch (Exception error) when (error.HResult == unchecked((int)0x80070002))
                {
                    // The task is already absent. COM can map this HRESULT to FileNotFoundException.
                }
                return;
            }

            const int logonTrigger = 9, executeAction = 0, createOrUpdate = 6, interactiveToken = 3, highest = 1;
            dynamic task = service.NewTask(0);
            task.Principal.UserId = user;
            task.Principal.LogonType = interactiveToken;
            task.Principal.RunLevel = highest;
            task.Settings.DisallowStartIfOnBatteries = false;
            task.Settings.StopIfGoingOnBatteries = false;
            task.Settings.ExecutionTimeLimit = "PT0S";
            task.Triggers.Create(logonTrigger).UserId = user;
            dynamic action = task.Actions.Create(executeAction);
            action.Path = Executable;
            action.Arguments = "--resume";
            action.WorkingDirectory = Path.GetDirectoryName(Executable);
            folder.RegisterTaskDefinition(taskName, task, createOrUpdate, user, null, interactiveToken, null);
        }
    }
}
