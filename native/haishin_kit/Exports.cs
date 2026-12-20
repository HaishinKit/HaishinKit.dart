using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using HaishinKit.Codecs;
using HaishinKit.Streaming;

internal static unsafe class Exports
{
    [UnmanagedCallersOnly(EntryPoint = "hk_alloc", CallConvs = [typeof(CallConvCdecl)])]
    public static byte* Allocate(int size)
    {
        if (size <= 0) return null;
        try { return (byte*)NativeMemory.Alloc((nuint)size); }
        catch (OutOfMemoryException) { return null; }
    }

    [UnmanagedCallersOnly(EntryPoint = "hk_free", CallConvs = [typeof(CallConvCdecl)])]
    public static void Free(byte* data) => NativeMemory.Free(data);

    [UnmanagedCallersOnly(EntryPoint = "hk_create", CallConvs = [typeof(CallConvCdecl)])]
    public static int Create(byte* data, int length, int mode, int hdr,
        delegate* unmanaged[Cdecl]<int, int, void> notify)
    {
        if (data == null || length is <= 0 or > 65536 || notify == null ||
            mode is not (0 or 1) || hdr is not (0 or 1)) return -1;
        try
        {
            var url = Encoding.UTF8.GetString(data, length);
            if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) || uri.Host.Length == 0)
                return -1;
            if (uri.Scheme is not ("rtmp" or "rtmps" or "srt" or "http" or "https") ||
                (hdr != 0 && uri.Scheme is not ("rtmp" or "rtmps")))
                return -2;
            return Session.Create(url, mode == 0, hdr != 0, (kind, value) => notify(kind, value));
        }
        catch (Exception) { return -3; }
    }

    [UnmanagedCallersOnly(EntryPoint = "hk_connect", CallConvs = [typeof(CallConvCdecl)])]
    public static int Connect(int id) => Post(id, Session.Connect);

    [UnmanagedCallersOnly(EntryPoint = "hk_close", CallConvs = [typeof(CallConvCdecl)])]
    public static int Close(int id) => Post(id, Session.Close);

    [UnmanagedCallersOnly(EntryPoint = "hk_dispose", CallConvs = [typeof(CallConvCdecl)])]
    public static int Dispose(int id) => Post(id, Session.Dispose);

    private static int Post(int id, int kind)
    {
        try { return Session.Find(id)?.Post(kind) ?? -1; }
        catch (Exception) { return -3; }
    }

    [UnmanagedCallersOnly(EntryPoint = "hk_video", CallConvs = [typeof(CallConvCdecl)])]
    public static int Video(int id, byte* data, int size) => Configure(id, data, size, true);

    [UnmanagedCallersOnly(EntryPoint = "hk_audio", CallConvs = [typeof(CallConvCdecl)])]
    public static int Audio(int id, byte* data, int size) => Configure(id, data, size, false);

    private static int Configure(int id, byte* data, int size, bool video)
    {
        if (data == null || size is <= 0 or > 65536) return -1;
        try
        {
            using var json = JsonDocument.Parse(new ReadOnlySpan<byte>(data, size).ToArray());
            return Session.Find(id)?.Configure(json.RootElement, video) ?? -1;
        }
        catch (Exception) { return -1; }
    }

    // Bits correspond to the public Dart VideoCodec order, not the .NET enum.
    internal static readonly VideoStreamCodec[] Codecs =
        [VideoStreamCodec.H264AnnexB, VideoStreamCodec.HevcAnnexB, VideoStreamCodec.Av1,
         VideoStreamCodec.Vp8, VideoStreamCodec.Vp9];

    [UnmanagedCallersOnly(EntryPoint = "hk_codecs", CallConvs = [typeof(CallConvCdecl)])]
    public static int AvailableCodecs(int hdr)
    {
        try { Session.Initialize(); }
        catch (Exception) { return 0; }
        int mask = 0;
        for (int i = 0; i < Codecs.Length; i++)
        {
            if (hdr != 0 && Codecs[i] is not (VideoStreamCodec.HevcAnnexB or VideoStreamCodec.Av1)) continue;
            try
            {
                if (CodecCapabilities.ProbePublishingEncoder(Codecs[i],
                    new VideoEncoderSettings(480, 272, 30, 160000), hdr != 0, out _).Available)
                    mask |= 1 << i;
            }
            catch (Exception) { /* Missing optional driver or encoder. */ }
        }
        return mask;
    }
}
