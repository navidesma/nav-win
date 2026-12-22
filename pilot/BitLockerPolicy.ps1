$bitLockerPolicyKey = 'SOFTWARE\Policies\Microsoft\FVE'
$bitLockerStartupPolicy = @{
    UseAdvancedStartup = 1
    EnableBDEWithNoTPM = 1
    UseTPM = 2
    UseTPMPIN = 2
    UseTPMKey = 2
    UseTPMKeyPIN = 2
}

function Test-PasswordStartupPolicy {
    $policy = Get-ItemProperty -LiteralPath "HKLM:\$bitLockerPolicyKey" -ErrorAction SilentlyContinue
    foreach ($name in $bitLockerStartupPolicy.Keys) {
        if ($policy.$name -ne $bitLockerStartupPolicy[$name]) { return $false }
    }
    return $true
}

function Set-PasswordStartupPolicy {
    if (!('NavWin.BitLockerLocalPolicy' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;

namespace NavWin
{
    [ComImport, Guid("EA502723-A23D-11D1-A7D3-0000F87571E3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IGroupPolicyObject
    {
        void New([MarshalAs(UnmanagedType.LPWStr)] string domain, [MarshalAs(UnmanagedType.LPWStr)] string name, uint flags);
        void OpenDSGPO([MarshalAs(UnmanagedType.LPWStr)] string path, uint flags);
        void OpenLocalMachineGPO(uint flags);
        void OpenRemoteMachineGPO([MarshalAs(UnmanagedType.LPWStr)] string computer, uint flags);
        void Save([MarshalAs(UnmanagedType.Bool)] bool machine, [MarshalAs(UnmanagedType.Bool)] bool add, ref Guid extension, ref Guid tool);
        void Delete();
        void GetName([MarshalAs(UnmanagedType.LPWStr)] StringBuilder name, int length);
        void GetDisplayName([MarshalAs(UnmanagedType.LPWStr)] StringBuilder name, int length);
        void SetDisplayName([MarshalAs(UnmanagedType.LPWStr)] string name);
        void GetPath([MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int length);
        void GetDSPath(uint section, [MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int length);
        void GetFileSysPath(uint section, [MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int length);
        void GetRegistryKey(uint section, out IntPtr key);
        void GetOptions(out uint options);
        void SetOptions(uint options, uint mask);
        void GetType(out int type);
        void GetMachineName([MarshalAs(UnmanagedType.LPWStr)] StringBuilder name, int length);
        void GetPropertySheetPages(out IntPtr pages, out uint pageCount);
    }

    public static class BitLockerLocalPolicy
    {
        public static void Save(string path, string[] names, int[] values)
        {
            const uint loadRegistry = 1, machineSection = 2;
            var classId = new Guid("EA502722-A23D-11D1-A7D3-0000F87571E3");
            var extension = new Guid("35378EAC-683F-11D2-A89A-00C04FBBCFA2");
            var tool = new Guid("D02B1F72-3407-48AE-BA88-E8213C6761F1");
            var gpo = (IGroupPolicyObject)Activator.CreateInstance(Type.GetTypeFromCLSID(classId, true));
            try
            {
                gpo.OpenLocalMachineGPO(loadRegistry);
                IntPtr key;
                gpo.GetRegistryKey(machineSection, out key);
                using (var handle = new SafeRegistryHandle(key, true))
                using (var root = RegistryKey.FromHandle(handle))
                using (var policy = root.CreateSubKey(path))
                {
                    for (int index = 0; index < names.Length; index++)
                        policy.SetValue(names[index], values[index], RegistryValueKind.DWord);
                }
                gpo.Save(true, true, ref extension, ref tool);
            }
            finally
            {
                Marshal.FinalReleaseComObject(gpo);
            }
        }
    }
}
'@
    }
    $names = [string[]]@($bitLockerStartupPolicy.Keys)
    $values = [int[]]@($names | ForEach-Object { $bitLockerStartupPolicy[$_] })
    [NavWin.BitLockerLocalPolicy]::Save($bitLockerPolicyKey, $names, $values)
    $gpupdate = Join-Path $env:SystemRoot 'System32\gpupdate.exe'
    Invoke-RecipeCommand $gpupdate @('/target:computer', '/force', '/wait:60') | Out-Null
    if (!(Test-PasswordStartupPolicy)) { throw 'The desired BitLocker startup policy is not effective after policy refresh.' }
}
