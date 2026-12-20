using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using HaishinKit.Codecs;
using HaishinKit.Streaming;

internal static class Probe
{
    // Keep this probe runnable with just the Dart SDK and the shared library.
    [UnmanagedCallersOnly(EntryPoint = "hk_probe_alloc", CallConvs = [typeof(CallConvCdecl)])]
    public static unsafe byte* Allocate(int size)
    {
        if (size is <= 0 or > 65536) return null;
        try { return (byte*)NativeMemory.Alloc((nuint)size); }
        catch (OutOfMemoryException) { return null; }
    }

    [UnmanagedCallersOnly(EntryPoint = "hk_probe_free", CallConvs = [typeof(CallConvCdecl)])]
    public static unsafe void Free(byte* data) => NativeMemory.Free(data);

    // Copy before returning to Dart. The worker only holds managed memory and
    // the callback, which Dart keeps alive until the final (0, result) event.
    [UnmanagedCallersOnly(EntryPoint = "hk_probe_rtmp", CallConvs = [typeof(CallConvCdecl)])]
    public static unsafe int Start(byte* frame, int size, delegate* unmanaged[Cdecl]<int, int, void> notify)
    {
        if (frame == null || size is <= 0 or > 65536 || notify == null) return -1;
        try
        {
            byte[] copy = new ReadOnlySpan<byte>(frame, size).ToArray();
            _ = Task.Run(() => RunAsync(copy, (kind, value) => notify(kind, value)));
            return 0;
        }
        catch (Exception) { return -1; }
    }

    private static async Task RunAsync(byte[] frame, Action<int, int> notify)
    {
        int result;
        try
        {
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
            await RoundTripAsync(frame, notify, timeout.Token);
            result = frame.Length;
        }
        catch (OperationCanceledException) { result = -1; }
        catch (Exception error)
        {
            Console.Error.WriteLine(error);
            result = -2;
        }
        notify(0, result);
    }

    private static async Task RoundTripAsync(byte[] frame, Action<int, int> notify, CancellationToken token)
    {
        StreamSessionRegistry.Default.UseRtmp();
        var codecs = new VideoCodecRegistry();
        var sink = new FrameSink();
        codecs.Register(sink);

        // The publisher declares AAC on track 0. Select an unused audio track
        // to avoid requiring an AAC decoder for a video-only transport check.
        await using var input = StreamSessionFactory.CreateRtmpListenerSession(
            0, new StreamTrackSelection(AudioTrackId: 1), codecs);
        await input.ConnectAsync(token);
        var endpoint = await input.WaitForLocalEndpointAsync(token);
        if (endpoint is null || !endpoint.Address.Equals(System.Net.IPAddress.Loopback))
            throw new InvalidOperationException("Expected an IPv4 loopback listener.");

        var format = new StreamPublishFormat(
            new(VideoStreamCodec.Vp8, 160, 96, 30, default),
            new(AudioStreamCodec.AacRaw, 48000, 2, new byte[] { 0x11, 0x90 }));
        await using var output = StreamSessionFactory.CreatePublishingSession(
            $"rtmp://127.0.0.1:{endpoint.Port}/live/probe", format);
        output.ReadyStateChanged += (_, state) => notify(1, state switch
        {
            StreamSessionReadyState.Connecting => 1,
            StreamSessionReadyState.Open => 2,
            StreamSessionReadyState.Closing => 3,
            StreamSessionReadyState.Closed => 4,
            _ => -1
        });

        await output.ConnectAsync(token);
        await output.SendVideoAsync(new(frame, TimeSpan.Zero) { IsKeyFrame = true }, token);
        var received = await sink.Frame.Task.WaitAsync(token);
        if (!received.SequenceEqual(frame))
            throw new InvalidDataException("Received VP8 payload differs from the Dart input.");
        await output.CloseAsync(token);
        await input.CloseAsync(token);
    }

    // Capture the compressed access unit at the decoder boundary. No pixels
    // are decoded, and the span is only valid for the duration of Push.
    private sealed class FrameSink : IVideoDecoderFactory
    {
        public string Identifier => "dart-probe";
        public IReadOnlyCollection<VideoStreamCodec> Codecs => [VideoStreamCodec.Vp8];
        public bool IsAvailable(VideoStreamCodec codec) => codec == VideoStreamCodec.Vp8;
        public TaskCompletionSource<byte[]> Frame { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public IVideoDecoder Create(VideoStreamCodec codec, VideoDecoderOutput output) => new Sink(this);

        private sealed class Sink(FrameSink owner) : IVideoDecoder
        {
            public void Push(ReadOnlySpan<byte> data, TimeSpan presentationTime, TimeSpan? decodeTime = null) =>
                owner.Frame.TrySetResult(data.ToArray());
            public void Drain() { }
            public void Reset() { }
            public void Dispose() { }
        }
    }
}
