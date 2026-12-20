using HaishinKit.Codecs;
using HaishinKit.Streaming;

StreamSessionRegistry.Default.UseRtmp();
using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(2));
bool video = args.Contains("--video");
var codecs = new VideoCodecRegistry();
var sink = new H264Sink();
codecs.Register(sink);
await using var listener = StreamSessionFactory.CreateRtmpListenerSession(
    0, new StreamTrackSelection(AudioTrackId: 1, VideoTrackId: video ? (byte)0 : (byte)1), codecs);
await listener.ConnectAsync(timeout.Token);
var endpoint = await listener.WaitForLocalEndpointAsync(timeout.Token);
if (endpoint is null || !System.Net.IPAddress.IsLoopback(endpoint.Address))
    throw new InvalidOperationException("Expected a loopback RTMP listener.");
Console.WriteLine($"rtmp://127.0.0.1:{endpoint.Port}/live/test");
// Console.In can perform a synchronous read even via ReadLineAsync.
var stop = Task.WhenAny(Task.Run(Console.ReadLine), Task.Delay(TimeSpan.FromMinutes(1)));
if (video && await Task.WhenAny(sink.Received.Task, stop) == sink.Received.Task)
    Console.WriteLine("FRAME");
await stop;
await listener.CloseAsync(timeout.Token);
if (video && !sink.Received.Task.IsCompletedSuccessfully)
    throw new InvalidDataException("No H.264 access unit received.");

internal sealed class H264Sink : IVideoDecoderFactory
{
    public string Identifier => "desktop-test";
    public IReadOnlyCollection<VideoStreamCodec> Codecs => [VideoStreamCodec.H264AnnexB];
    public bool IsAvailable(VideoStreamCodec codec) => codec == VideoStreamCodec.H264AnnexB;
    public TaskCompletionSource Received { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
    public IVideoDecoder Create(VideoStreamCodec codec, VideoDecoderOutput output) => new Decoder(this);

    private sealed class Decoder(H264Sink owner) : IVideoDecoder
    {
        public void Push(ReadOnlySpan<byte> data, TimeSpan presentationTime, TimeSpan? decodeTime = null)
        {
            if (!data.IsEmpty) owner.Received.TrySetResult();
        }
        public void Drain() { }
        public void Reset() { }
        public void Dispose() { }
    }
}
