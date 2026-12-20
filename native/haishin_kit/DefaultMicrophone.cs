using System.Text.Json;
using System.Runtime.InteropServices;
using HaishinKit.Mixer.Devices;

internal static partial class DefaultMicrophone
{
    // Device order is unrelated to the OS default. Never substitute a
    // different endpoint for an explicitly requested or known default.
    internal static MediaDevice Resolve(IReadOnlyList<MediaDevice> devices, JsonElement source)
    {
        var inputs = devices.Where(d => d.Kind == MediaDeviceKind.Microphone).ToArray();
        if (inputs.Length == 0) throw new InvalidOperationException("No microphone available.");
        string? name;
        if (OperatingSystem.IsWindows())
        {
            name = WindowsEndpoint();
            if (name != null)
                return inputs.Single(d => string.Equals(d.Id, "mf:" + name, StringComparison.OrdinalIgnoreCase));
        }
        else
        {
            var pipeWire = inputs.Any(d => d.Id.StartsWith("pw:", StringComparison.Ordinal));
            name = pipeWire && source.TryGetProperty("pipeWireDefault", out var node)
                ? node.GetString()
                : source.TryGetProperty("pulseDefault", out var pulse) ? pulse.GetString() : null;
            if (!string.IsNullOrWhiteSpace(name))
                return inputs.Single(d => d.Id == "pulse:" + name || d.Id == "pw:" + name);
        }
        return inputs.Single();
    }

    // Native AOT has no built-in COM interop. The mixer worker uses the
    // IMMDeviceEnumerator and IMMDevice ABI directly and owns each reference.
    [LibraryImport("ole32.dll")]
    private static partial int CoInitializeEx(nint reserved, uint flags);

    [LibraryImport("ole32.dll")]
    private static partial void CoUninitialize();

    [LibraryImport("ole32.dll")]
    private static unsafe partial int CoCreateInstance(Guid* clsid, nint outer, uint context, Guid* iid, void*** result);

    private static unsafe string? WindowsEndpoint()
    {
        static void* Slot(void** instance, int index) => ((void**)*instance)[index];
        var clsid = new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E");
        var iid = new Guid("A95664D2-9614-4F35-A746-DE8DB63617E6");
        var initialized = CoInitializeEx(0, 0);
        if (initialized < 0 && initialized != unchecked((int)0x80010106)) return null; // RPC_E_CHANGED_MODE
        void** enumerator = null;
        void** endpoint = null;
        nint id = 0;
        try
        {
            if (CoCreateInstance(&clsid, 0, 1, &iid, &enumerator) < 0) return null;
            // GetDefaultAudioEndpoint(eCapture, eMultimedia)
            var getDefault = (delegate* unmanaged[Stdcall]<void**, int, int, void***, int>)Slot(enumerator, 4);
            if (getDefault(enumerator, 1, 1, &endpoint) < 0) return null;
            var getId = (delegate* unmanaged[Stdcall]<void**, nint*, int>)Slot(endpoint, 5);
            return getId(endpoint, &id) >= 0 ? Marshal.PtrToStringUni(id) : null;
        }
        finally
        {
            Marshal.FreeCoTaskMem(id);
            if (endpoint != null) ((delegate* unmanaged[Stdcall]<void**, uint>)Slot(endpoint, 2))(endpoint);
            if (enumerator != null) ((delegate* unmanaged[Stdcall]<void**, uint>)Slot(enumerator, 2))(enumerator);
            if (initialized >= 0) CoUninitialize();
        }
    }
}
