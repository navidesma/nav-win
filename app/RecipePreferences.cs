using System;
using System.IO;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;

namespace NavWin
{
    [DataContract]
    internal sealed class RecipePreferences
    {
        [DataMember] public string GitName { get; set; }
        [DataMember] public string GitEmail { get; set; }
        [DataMember] public string Distribution { get; set; }
        [DataMember] public string LinuxUser { get; set; }
        [DataMember] public string VsCodeSettings { get; set; }
        [DataMember] public string VsCodeExtensions { get; set; }
        [DataMember] public string PostgreSqlBin { get; set; }
        [DataMember] public string Fonts { get; set; }
        [DataMember] public bool Chrome { get; set; }
        [DataMember] public bool Greenshot { get; set; }
        [DataMember] public bool T3Code { get; set; }
        [DataMember] public bool Sandbox { get; set; }
        [DataMember] public bool DeviceEncryption { get; set; }
        [DataMember] public bool BitLocker { get; set; }
        [DataMember] public bool Uac { get; set; }
        [DataMember] public bool PowerShell { get; set; }
        [DataMember] public string Components { get; set; }
        public RecipePreferences Copy() => (RecipePreferences)MemberwiseClone();

        public string Encode()
        {
            using (var stream = new MemoryStream())
            {
                new DataContractJsonSerializer(typeof(RecipePreferences)).WriteObject(stream, this);
                return Convert.ToBase64String(stream.ToArray());
            }
        }

        public void Export(string path)
        {
            using (var stream = File.Create(path))
                new DataContractJsonSerializer(typeof(RecipePreferences)).WriteObject(stream, this);
        }

        public static RecipePreferences Import(string path)
        {
            using (var stream = File.OpenRead(path))
                return (RecipePreferences)new DataContractJsonSerializer(typeof(RecipePreferences)).ReadObject(stream)
                    ?? throw new SerializationException("The profile does not contain any preferences.");
        }
    }
}
