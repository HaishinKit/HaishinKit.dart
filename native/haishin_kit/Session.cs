using System.Collections.Concurrent;
using System.Text.Json;
using HaishinKit.Codecs;
using HaishinKit.Mixer;
using HaishinKit.Mixer.Graphics;
using HaishinKit.Mixer.Screens;
using HaishinKit.Streaming;

internal sealed class Session(string url, bool publish, bool hlg, Action<int, int> notify)
{
    // Callback kind 0 is terminal. The Dart listener may be freed immediately afterwards.
    internal const int Dispose = 0, State = 1, Connect = 2, Close = 3;
    private static readonly ConcurrentDictionary<int, Session> Sessions = new();
    private static int nextId;

    static Session()
    {
        StreamSessionRegistry.Default.UseRtmp();
        StreamSessionRegistry.Default.UseSrt();
        StreamSessionRegistry.Default.UseWebRtc();
        SoftwareCodecs.RegisterAll();
    }

    // Calling this method forces the static constructor before codec probing.
    internal static void Initialize() { }

    private readonly int id = Interlocked.Increment(ref nextId);
    private readonly object gate = new();
    private Task pending = Task.CompletedTask;
    private CancellationTokenSource? connect;
    private CancellationTokenSource? sending;
    private bool disposed;
    private bool stopping;
    private StreamSession? stream;
    private Playback? playback;
    private MediaMixerOutput? output;
    private HlgVideoOutput? hdrEncoder;
    private HlgCanvas.Output? hdrSink;
    private Mixers.Capture? acquired;
    private int width = 480, height = 272;
    private readonly bool webRtc = new Uri(url).Scheme is "http" or "https";
    private MediaMixerEncoding encoding = new(30, 160000, 80000, AudioStreamCodec.AacRaw)
    {
        GopSize = 60, H264Profile = 66, H264Level = 31
    };

    internal int? MixerId { get; } = publish ? Mixers.LatestId(hlg) : null;

    internal static Session? Find(int id) => Sessions.GetValueOrDefault(id);

    internal static int Create(string url, bool publish, bool hlg, Action<int, int> notify)
    {
        var session = new Session(url, publish, hlg, notify);
        return session.id > 0 && Sessions.TryAdd(session.id, session) ? session.id : -3;
    }

    internal ScreenFrame? GetVideo()
    {
        lock (gate) return !publish && !disposed && stream?.IsConnected == true
            ? playback?.Video.GetFrame(0) : null;
    }

    internal int Configure(JsonElement json, bool video)
    {
        Mixers.Capture? owner;
        lock (gate)
        {
            if (output == null) return Apply(json, video);
            owner = acquired;
        }
        int result = -1, claimed = 0;
        var task = owner!.Invoke(() =>
        {
            if (Interlocked.Exchange(ref claimed, 1) == 0) result = Apply(json, video);
        });
        // A queued update must not prevent a subsequent close from interrupting
        // a blocked send. A timed-out command must never touch the released JSON.
        if (!task.Wait(TimeSpan.FromSeconds(2)) && Interlocked.Exchange(ref claimed, 1) == 0)
            return -4;
        task.GetAwaiter().GetResult();
        return result;
    }

    private int Apply(JsonElement json, bool video)
    {
        lock (gate)
        {
            if (disposed) return -1;
            // WHEP negotiates the requested video codec when the offer is
            // created. RTMP and SRT instead discover it from incoming media.
            if (!publish && (!webRtc || !video || !json.TryGetProperty("codec", out _) ||
                json.GetPropertyCount() != 1))
                return -2;
            int Read(string key, int fallback) =>
                json.TryGetProperty(key, out var item) ? item.GetInt32() : fallback;

            int bitrate = Read("bitrate", video ? encoding.VideoBitrate : encoding.AudioBitrate);
            if (bitrate <= 0) return -1;
            if (!video)
            {
                if (connect != null || stream != null) return -2;
                encoding = encoding with { AudioBitrate = bitrate };
                return 0;
            }
            int w = Read("width", width), h = Read("height", height);
            int interval = Read("frameInterval", (int)(encoding.GopSize ?? 60) / encoding.FrameRate);
            if (w is <= 0 or > 8192 || h is <= 0 or > 8192 || ((w | h) & 1) != 0 ||
                interval is <= 0 or > 3600) return -1;
            var next = encoding with { VideoBitrate = bitrate, GopSize = (uint)(interval * encoding.FrameRate) };
            if (json.TryGetProperty("codec", out var codec))
            {
                int index = Array.IndexOf(new[] { "h264", "hevc", "av1", "vp8", "vp9" }, codec.GetString());
                if (index < 0) return -2;
                next = next with { VideoCodec = Exports.Codecs[index] };
            }
            if (json.TryGetProperty("profileLevel", out var profile))
            {
                var parts = profile.GetString()!.Split('_');
                if (parts.Length < 3 || parts[0] != "H264") return -1;
                int value = parts[1] switch { "Baseline" => 66, "Main" => 77, "High" => 100, _ => 0 };
                if (value == 0) return -2;
                next = next with { H264Profile = value, H264Level = parts[2] == "AutoLevel"
                    ? null : uint.Parse(parts[2] + parts[3]) };
            }
            if (url.StartsWith("srt:", StringComparison.OrdinalIgnoreCase) &&
                next.VideoCodec is not (VideoStreamCodec.H264AnnexB or VideoStreamCodec.HevcAnnexB)) return -2;
            if (webRtc && next.VideoCodec is not
                (VideoStreamCodec.H264AnnexB or VideoStreamCodec.Vp8 or VideoStreamCodec.Vp9)) return -2;
            // The bundled libvpx provider rejects all other GOP durations.
            if (publish && interval != 2 && next.VideoCodec is
                (VideoStreamCodec.Vp8 or VideoStreamCodec.Vp9)) return -2;
            if (hlg && json.TryGetProperty("codec", out _) &&
                next.VideoCodec is not (VideoStreamCodec.HevcAnnexB or VideoStreamCodec.Av1)) return -2;
            if (connect != null || stream != null)
            {
                if (output == null || width != w || height != h ||
                    next != (encoding with { VideoBitrate = bitrate })) return -2;
                output.SetTargetBitrate(bitrate);
            }
            (width, height, encoding) = (w, h, next);
            return 0;
        }
    }

    // Serialize operations per handle. Request cancellation immediately even when
    // the transport is still negotiating, without blocking the Dart isolate.
    internal int Post(int kind)
    {
        lock (gate)
        {
            if (disposed) return -1;
            if (kind == Dispose)
            {
                disposed = true;
                Sessions.TryRemove(id, out _);
            }
            CancellationTokenSource? request = null;
            if (kind == Connect)
            {
                if (connect != null) return -1;
                connect = request = new CancellationTokenSource(TimeSpan.FromSeconds(30));
            }
            else if (connect != null)
            {
                _ = connect.CancelAsync();
            }
            pending = pending.ContinueWith(_ => Run(kind, request),
                CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default).Unwrap();
            return 0;
        }
    }

    private async Task Run(int kind, CancellationTokenSource? request)
    {
        int result = 0;
        try
        {
            if (kind == Connect)
            {
                await Stop();
                await Start(request!.Token);
            }
            else await Stop();
        }
        catch (Exception error)
        {
            result = error switch
            {
                OperationCanceledException => -4,
                NotSupportedException or DllNotFoundException => -2,
                _ => -3
            };
            try { await Stop(); } catch (Exception) { /* Preserve the original failure. */ }
        }
        lock (gate)
        {
            if (request != null)
            {
                connect = null;
                if (result == 0 && output != null)
                {
                    // MediaMixerOutput uses this token for all subsequent sends.
                    request.CancelAfter(Timeout.InfiniteTimeSpan);
                    sending = request;
                }
                else request.Dispose();
            }
            notify(kind, result);
        }
    }

    private StreamSession Attach(StreamSession current)
    {
        lock (gate)
        {
            stream = current;
            current.ReadyStateChanged += OnState;
            return current;
        }
    }

    private void OnState(object? sender, StreamSessionReadyState state)
    {
        lock (gate)
        {
            if (sender != stream || stream == null) return;
            if (state == StreamSessionReadyState.Closed)
            {
                // A transport callback may run on the encoder thread. Queue
                // cleanup without waiting on that thread or on its callback.
                if (!stopping && !disposed)
                {
                    var ended = stream;
                    pending = pending.ContinueWith(_ => StopRemote(ended),
                        CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default).Unwrap();
                }
                return;
            }
            notify(State, state switch
            {
                StreamSessionReadyState.Connecting => 1,
                StreamSessionReadyState.Open => 2,
                StreamSessionReadyState.Closing => 3,
                _ => -1
            });
        }
    }

    private async Task StopRemote(StreamSession ended)
    {
        // Another queued operation may already have replaced this transport.
        lock (gate) if (stream != ended) return;
        try { await Stop(); }
        catch (Exception error)
        {
            Console.Error.WriteLine($"HaishinKit transport cleanup: {error.GetType().Name}");
        }
    }

    private async Task Start(CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        if (!publish)
        {
            var input = Attach(StreamSessionFactory.CreateManagedPlaybackSession(url,
                whepVideoCodec: encoding.VideoCodec, rtmpHlgPlayback: hlg));
            var sink = new Playback();
            lock (gate) playback = sink;
            input.RegisterPlaybackOutput(sink.Video);
            input.RegisterPlaybackOutput(sink);
            await input.ConnectAsync(token);
            await sink.StartAudio();
            return;
        }
        if (hlg && (MixerId == null || encoding.VideoCodec is not
            (VideoStreamCodec.HevcAnnexB or VideoStreamCodec.Av1))) throw new NotSupportedException();
        if (MixerId is int mixerId)
        {
            var owner = Mixers.Find(mixerId);
            await owner.Invoke(() =>
            {
                var mixer = owner.Acquire(width, height);
                acquired = owner;
                var options = encoding.VideoCodec == VideoStreamCodec.H264AnnexB ? encoding :
                    encoding with { H264Profile = null, H264Level = null };
                options = options with
                {
                    FrameRate = owner.FrameRate,
                    GopSize = (uint?)((long?)options.GopSize * owner.FrameRate / options.FrameRate)
                };
                if (webRtc) options = options with { AudioCodec = AudioStreamCodec.Opus };
                // Media Foundation does not accept Dart's default AAC rate.
                else if (OperatingSystem.IsWindows() && options.AudioBitrate == 80000)
                    options = options with { AudioBitrate = 96000 };
                if (hlg) hdrEncoder = new HlgVideoOutput(width, height, options.VideoCodec, VideoCompositorMode.Cpu);
                var publisher = MediaMixerOutput.StartPublishing(mixer,
                    format => Attach(StreamSessionFactory.CreatePublishingSession(url, format)), options, token,
                    hdrEncoder?.Registry);
                lock (gate) output = publisher;
                if (owner.Hlg is { } canvas)
                {
                    mixer.UnregisterOutput(publisher);
                    hdrSink = new HlgCanvas.Output(canvas, mixer, publisher);
                    mixer.RegisterOutput(hdrSink);
                }
            });
            return;
        }

        // A session created without a mixer can establish the transport only.
        var format = new StreamPublishFormat(
            new(encoding.VideoCodec, width, height, encoding.FrameRate, default),
            webRtc ? new(AudioStreamCodec.Opus, 48000, 2, default) :
                new(AudioStreamCodec.AacRaw, 48000, 2, new byte[] { 0x11, 0x90 }))
        {
            AudioBitrate = encoding.AudioBitrate, VideoBitrate = encoding.VideoBitrate
        };
        await Attach(StreamSessionFactory.CreatePublishingSession(url, format)).ConnectAsync(token);
    }

    private async Task Stop()
    {
        StreamSession? current;
        MediaMixerOutput? publisher;
        CancellationTokenSource? lifetime;
        lock (gate)
        {
            current = stream;
            stopping = true;
            publisher = output;
            output = null;
            lifetime = sending;
            sending = null;
            // Prefer a clean drain. If a send has the mixer thread blocked,
            // interrupt it from the timer thread so Dispose can run.
            lifetime?.CancelAfter(TimeSpan.FromSeconds(1));
        }
        try
        {
            if (publisher != null) await acquired!.Invoke(() =>
            {
                hdrSink?.Dispose();
                hdrSink = null;
                try { publisher.Dispose(); }
                catch (OperationCanceledException) when (lifetime?.IsCancellationRequested == true &&
                    current?.ReadyState == StreamSessionReadyState.Closed)
                {
                    // The peer did not accept the final drain. The requested
                    // local stop completed and the SDK has closed its transport.
                }
            });
            else if (current != null)
            {
                try { await current.CloseAsync(); }
                finally { await current.DisposeAsync(); }
            }
        }
        finally
        {
            lifetime?.Dispose();
            if (current != null) current.ReadyStateChanged -= OnState;
            Playback? sink;
            lock (gate)
            {
                stream = null;
                sink = playback;
                playback = null;
            }
            try
            {
                if (sink != null) await sink.DisposeAsync();
                if (acquired is { } owner)
                {
                    acquired = null;
                    await owner.Invoke(() =>
                    {
                        try { hdrEncoder?.Dispose(); }
                        finally { hdrEncoder = null; owner.Release(); }
                    });
                }
            }
            finally
            {
                lock (gate)
                {
                    stopping = false;
                    // Once closed is observable, the mixer can be resized.
                    if (current != null) notify(State, 4);
                }
            }
        }
    }
}
