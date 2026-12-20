using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using HaishinKit.Mixer.Video;

internal static unsafe class Frames
{
    // Report the decoded format before any SDR preview conversion.
    [UnmanagedCallersOnly(EntryPoint = "hk_frame_depth", CallConvs = [typeof(CallConvCdecl)])]
    public static int Depth(int id)
    {
        try
        {
            if (Session.Find(id)?.GetVideo() is not { } frame) return 0;
            return frame.Format == VideoLayerFormat.P010HlgBt2020 ? 10 : 8;
        }
        catch (Exception) { return -1; }
    }

    // The caller owns the RGBA copy and releases it with hk_free. Capture and
    // decoder storage must never escape the lifetime of their respective reads.
    [UnmanagedCallersOnly(EntryPoint = "hk_frame", CallConvs = [typeof(CallConvCdecl)])]
    public static byte* Read(int id, int* width, int* height)
    {
        byte* result = null;
        int capacity = 0;
        int state = Render(id, 0, &result, &capacity, width, height);
        if (state > 0) return result;
        // A null result with width -1 clears the Dart image. Width 0 retries.
        if (width != null) *width = state;
        if (height != null) *height = 0;
        NativeMemory.Free(result);
        return null;
    }

    // Each native texture owns one reusable buffer allocated here, released
    // with hk_free after unregistration. 0 = RGBA8, 1 = BGRA8, 2 = P010 HLG.
    // Return 1 for a new frame, 0 for a busy mixer, -1 for an empty source.
    [UnmanagedCallersOnly(EntryPoint = "hk_render", CallConvs = [typeof(CallConvCdecl)])]
    public static int RenderTexture(int id, int format, byte** output, int* capacity, int* width, int* height)
        => Render(id, format, output, capacity, width, height);

    private static int Render(int id, int format, byte** output, int* capacity, int* width, int* height)
    {
        if (width == null || height == null || output == null || capacity == null ||
            format is < 0 or > 2) return -1;
        try
        {
            int Write(ReadOnlySpan<byte> source, int w, int h, bool bt709)
            {
                if (w <= 0 || h <= 0 || ((w | h) & 1) != 0) return -1;
                var count = checked(w * h);
                var size = checked(count * (format == 2 ? 3 : 4));
                if (source.Length < (format == 2 ? size : count + count / 2)) return -1;
                if (*output == null || *capacity < size)
                {
                    *output = (byte*)NativeMemory.Realloc(*output, (nuint)size);
                    *capacity = size;
                }
                if (format == 2) source[..size].CopyTo(new Span<byte>(*output, size));
                else Convert(source, w, h, bt709, format == 1, *output);
                *width = w;
                *height = h;
                return 1;
            }

            var session = Session.Find(id);
            if (session?.MixerId is int mixer)
            {
                var canvas = format == 2 ? Mixers.Find(mixer).Hlg : null;
                if (format == 2 && canvas == null) return -1;
                int written = -1;
                var available = Mixers.Preview(mixer, (pixels, w, h) =>
                {
                    written = Write(canvas == null ? pixels : canvas.Pixels, w, h, false);
                });
                return available == null ? 0 : written;
            }
            else if (session?.GetVideo() is { } frame)
            {
                if (format == 2)
                    return frame.Format == VideoLayerFormat.P010HlgBt2020
                        ? Write(frame.Pixels.Span, frame.Width, frame.Height, true) : -1;
                if (frame.Format == VideoLayerFormat.P010HlgBt2020)
                    frame = HlgSdrConverter.Convert(frame);
                return Write(frame.Pixels.Span, frame.Width, frame.Height,
                    frame.Format == VideoLayerFormat.Nv12Bt709);
            }
            return -1;
        }
        catch (Exception) { return -1; }
    }

    // Limited-range NV12, interleaved chroma shared by each 2x2 block.
    private static void Convert(ReadOnlySpan<byte> source, int w, int h, bool bt709, bool bgra, byte* p)
    {
        int red = bgra ? 2 : 0, blue = 2 - red;
        for (int y = 0; y < h; y++)
        {
            int uv = w * (h + y / 2);
            for (int x = 0; x < w; x++)
            {
                int luma = 298 * (source[y * w + x] - 16) + 128;
                int u = source[uv + (x & ~1)] - 128;
                int v = source[uv + (x & ~1) + 1] - 128;
                p[red] = Channel(luma + (bt709 ? 459 : 409) * v);
                p[1] = Channel(luma - (bt709 ? 55 : 100) * u - (bt709 ? 136 : 208) * v);
                p[blue] = Channel(luma + (bt709 ? 541 : 516) * u);
                p[3] = 255;
                p += 4;
            }
        }
    }

    private static byte Channel(int value) => (byte)Math.Clamp(value >> 8, 0, 255);
}
