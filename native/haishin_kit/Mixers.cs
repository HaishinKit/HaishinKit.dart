using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text.Json;
using HaishinKit.Mixer;
using HaishinKit.Mixer.Audio;
using HaishinKit.Mixer.Devices;
using HaishinKit.Mixer.Video;
using HaishinKit.Mixer.Screens;

internal static partial class Mixers
{
    private static readonly ConcurrentDictionary<int, Capture> Active = new();
    private static int next;
    internal static int? LatestId(bool hlg) =>
        Active.Where(pair => (pair.Value.Hlg != null) == hlg).Select(pair => (int?)pair.Key).Max();

    internal static Capture Find(int id) => Active.TryGetValue(id, out var capture)
        ? capture : throw new ArgumentException("Invalid mixer handle");

    // null means the producer is updating its buffer; keep the displayed frame.
    internal static bool? Preview(int id, Action<byte[], int, int> consume) =>
        Active.TryGetValue(id, out var capture) ? capture.Preview(consume) : false;

    [UnmanagedCallersOnly(EntryPoint = "hk_cameras", CallConvs = [typeof(CallConvCdecl)])]
    internal static unsafe int Cameras(byte* data, int capacity)
    {
        try
        {
            if (data == null || capacity <= 0) return -1;
            using var stream = new MemoryStream();
            using (var writer = new Utf8JsonWriter(stream))
            {
                writer.WriteStartArray();
                foreach (var d in MediaDevices.ListDevices().Where(d => d.Kind == MediaDeviceKind.Camera))
                {
                    writer.WriteStartObject();
                    writer.WriteString("id", d.Id);
                    writer.WriteString("name", d.Name);
                    writer.WriteEndObject();
                }
                writer.WriteEndArray();
            }
            var size = checked((int)stream.Length);
            if (size > capacity) return -3;
            stream.GetBuffer().AsSpan(0, size).CopyTo(new Span<byte>(data, capacity));
            return size;
        }
        catch (Exception) { return -3; }
    }

    [UnmanagedCallersOnly(EntryPoint = "hk_mixer", CallConvs = [typeof(CallConvCdecl)])]
    internal static unsafe int Command(byte* data, int length)
    {
        try
        {
            if (data == null || length <= 0 || length > 1024 * 1024) return -1;
            using var document = JsonDocument.Parse(new ReadOnlySpan<byte>(data, length).ToArray());
            var request = document.RootElement;
            var operation = request.GetProperty("operation").GetString();
            if (operation == "create")
            {
                var handle = Interlocked.Increment(ref next);
                Active[handle] = new Capture(
                    request.TryGetProperty("hlg", out var hlg) && hlg.GetBoolean(),
                    request.TryGetProperty("multiTrackAudio", out var multi) && multi.GetBoolean());
                return handle;
            }
            var id = request.GetProperty("memory").GetInt32();
            if (operation == "dispose")
            {
                if (Active.TryRemove(id, out var capture)) capture.Dispose();
                return 0;
            }
            var owner = Find(id);
            owner.Invoke(() => owner.Apply(operation, request)).GetAwaiter().GetResult();
            return 0;
        }
        catch (ArgumentException) { return -1; }
        catch (JsonException) { return -1; }
        catch (NotSupportedException) { return -2; }
        catch (Exception) { return -3; }
    }

    // ManagedMediaMixer opens devices on StartRunning, but output delivery is
    // pull-based. Use one clock for both tracks, independent of Flutter paints.
    internal sealed partial class Capture : IDisposable
    {
        private readonly object gate = new();
        private readonly Dictionary<int, MediaDevice> cameras = new();
        private readonly Dictionary<int, MediaDevice> microphones = new();
        private readonly Stopwatch clock = new();
        private ManagedMediaMixer capture;
        internal HlgCanvas? Hlg { get; }
        private readonly IVideoCompositor compositor;
        private bool running;
        private readonly BlockingCollection<Action> commands = new();

        // MediaMixerOutput requires a stable thread for encoding, bitrate
        // updates and disposal. A pool timer can switch threads between ticks.
        internal Capture(bool hlg, bool multiTrackAudio)
        {
            this.multiTrackAudio = multiTrackAudio;
            if (hlg) Hlg = new HlgCanvas();
            compositor = (IVideoCompositor?)Hlg ?? new Nv12Compositor();
            capture = new(480, 272, compositor, new MixerAudioFormat(48000, 2));
            new Thread(RenderLoop) { IsBackground = true, Name = "HaishinKit mixer" }.Start();
        }

        private void RenderLoop()
        {
            while (!commands.IsCompleted)
            {
                if (commands.TryTake(out var command, running ? 5 : Timeout.Infinite))
                    command();
                if (running) Tick();
            }
        }

        internal Task Invoke(Action action)
        {
            var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            commands.Add(() =>
            {
                try { action(); done.SetResult(); }
                catch (Exception error) { done.SetException(error); }
            });
            return done.Task;
        }

        internal int FrameRate => frameRate;
        private long audioBlock, videoFrame;
        private int frameRate = 30;
        private int outputs;

        internal MediaMixer Acquire(int width, int height)
        {
            lock (gate)
            {
                Resize(width, height);
                outputs++;
                return Mixer;
            }
        }

        internal void Release()
        {
            lock (gate)
            {
                outputs--;
                if (outputs == 0 && disposed) Finish();
            }
        }
        private bool muted, hasFrame, disposed;
        private int mainVideoTrack, mainAudioTrack;
        private bool passthrough;
        private readonly bool multiTrackAudio;
        private bool Excluded(int track) => !multiTrackAudio && track != mainAudioTrack;

        private static int Track(int track) => track is >= 0 and <= 255
            ? track : throw new ArgumentOutOfRangeException(nameof(track));
        private byte[] video = [];
        private short[] audio = [];

        internal MediaMixer Mixer
        {
            get { lock (gate) { ObjectDisposedException.ThrowIf(disposed, this); return capture.Mixer; } }
        }

        internal bool? Preview(Action<byte[], int, int> consume)
        {
            if (!Monitor.TryEnter(gate)) return null;
            try
            {
                if (!hasFrame || disposed) return false;
                consume(video, Mixer.Width, Mixer.Height);
                return true;
            }
            finally { Monitor.Exit(gate); }
        }

        internal void Apply(string? operation, JsonElement request)
        {
            lock (gate)
            {
                ObjectDisposedException.ThrowIf(disposed, this);
                var track = request.TryGetProperty("track", out var index) ? Track(index.GetInt32()) : 0;
                request.TryGetProperty("value", out var value);
                switch (operation)
                {
                    case "start":
                        if (!running)
                        {
                            capture.StartRunning();
                            audioBlock = videoFrame = 0;
                            clock.Restart();
                            running = true;
                        }
                        break;
                    case "stop":
                        Stop();
                        break;
                    case "resize":
                        Resize(value.GetProperty("width").GetInt32(), value.GetProperty("height").GetInt32());
                        break;
                    case "frameRate":
                        var fps = value.GetInt32();
                        if (fps is < 1 or > 120) throw new ArgumentOutOfRangeException();
                        if (fps != frameRate) Recreate(Mixer.Width, Mixer.Height, fps, Mixer.AudioFormat!);
                        break;
                    case "videoSettings":
                        var primary = Track(value.GetProperty("mainTrack").GetInt32());
                        var direct = value.GetProperty("mode").GetString() switch
                        {
                            "offscreen" => false,
                            "passthrough" => true,
                            _ => throw new ArgumentException()
                        };
                        muted = value.GetProperty("isMuted").GetBoolean();
                        if (muted || primary != mainVideoTrack || direct != passthrough) hasFrame = false;
                        mainVideoTrack = primary;
                        passthrough = direct;
                        break;
                    case "audioSettings":
                        var selected = Track(value.GetProperty("mainTrack").GetInt32());
                        var rate = value.GetProperty("sampleRate").GetDouble();
                        var channels = value.GetProperty("channels").GetInt32();
                        var format = Mixer.AudioFormat!;
                        if (rate != Math.Truncate(rate)) throw new ArgumentException();
                        if (rate != 0 && rate != format.SampleRate || channels != 0 && channels != format.Channels)
                        {
                            var updated = new MixerAudioFormat(rate == 0 ? format.SampleRate : checked((int)rate),
                                channels == 0 ? format.Channels : channels);
                            Recreate(Mixer.Width, Mixer.Height, frameRate, updated);
                        }
                        if (mainAudioTrack != selected)
                        {
                            mainAudioTrack = selected;
                            foreach (var input in microphones.Keys)
                                capture.TrySetAudioTrackMix(input, muted: Excluded(input));
                        }
                        Mixer.IsAudioMuted = value.GetProperty("isMuted").GetBoolean();
                        break;
                    case "attachVideo":
                        if (value.ValueKind == JsonValueKind.Null)
                        {
                            capture.AttachVideo(track, null);
                            capture.Mixer.VideoTracks.AttachVideo(track, null);
                            cameras.Remove(track);
                            hasFrame = false;
                            break;
                        }
                        var camera = MediaDevices.ListDevices().First(d => d.Kind == MediaDeviceKind.Camera &&
                            d.Id == value.GetProperty("id").GetString());
                        AttachCamera(capture, track, camera, frameRate);
                        cameras[track] = camera;
                        break;
                    case "attachAudio":
                        var source = request.GetProperty("source");
                        if (source.ValueKind == JsonValueKind.Null)
                        {
                            capture.AttachAudio(track, null);
                            microphones.Remove(track);
                            break;
                        }
                        var mic = DefaultMicrophone.Resolve(MediaDevices.ListDevices(), source);
                        if (source.TryGetProperty("sampleRate", out var sr) && sr.GetInt32() != Mixer.AudioFormat!.SampleRate)
                            throw new ArgumentException("Set the mixer sample rate before attaching a microphone.");
                        capture.AttachMicrophone(track, mic, muted: Excluded(track));
                        microphones[track] = mic;
                        break;
                    default: throw new NotSupportedException();
                }
            }
        }

        internal void Resize(int width, int height)
        {
            lock (gate)
            {
                if (width is < 2 or > 8192 || height is < 2 or > 8192 || (width | height) % 2 != 0)
                    throw new ArgumentException("Expected even NV12 dimensions");
                if (width != Mixer.Width || height != Mixer.Height)
                    Recreate(width, height, frameRate, Mixer.AudioFormat!);
            }
        }

        // Size and PCM format are immutable in the NuGet mixer.
        private void Recreate(int width, int height, int fps, MixerAudioFormat format)
        {
            if (outputs > 0) throw new InvalidOperationException("Stop publishing before reconfiguration.");
            var replacement = new ManagedMediaMixer(width, height, compositor, format);
            var running = capture.IsRunning;
            try
            {
                replacement.Mixer.IsAudioMuted = Mixer.IsAudioMuted;
                foreach (var (track, camera) in cameras)
                    AttachCamera(replacement, track, camera, fps);
                foreach (var (slot, layer) in layers) AttachLayer(replacement, slot, layer);
                foreach (var (track, mic) in microphones)
                    replacement.AttachMicrophone(track, mic, muted: Excluded(track));
                if (running)
                {
                    capture.StopRunning();
                    replacement.StartRunning();
                }
            }
            catch
            {
                replacement.Dispose();
                if (running && !capture.IsRunning) capture.StartRunning();
                throw;
            }
            capture.Dispose();
            capture = replacement;
            frameRate = fps;
            hasFrame = false;
            video = [];
            audio = [];
            audioBlock = videoFrame = 0;
            clock.Restart();
        }

        private void Tick()
        {
            if (!Monitor.TryEnter(gate)) return;
            try
            {
                if (disposed || !running) return;
                var elapsed = clock.Elapsed;
                var mixer = capture.Mixer;
                var block = (long)elapsed.TotalMilliseconds / 10;
                // Publishing announces an audio track even for a silent canvas.
                // Keep its clock moving when no microphone has been attached.
                if (outputs > 0 || mixer.HasAudio)
                {
                    var format = mixer.AudioFormat!;
                    // Catch up short scheduling delays, bound the work after sleep.
                    for (audioBlock = Math.Max(block - 4, audioBlock); audioBlock <= block; audioBlock++)
                    {
                        var start = audioBlock * format.SampleRate / 100;
                        var end = (audioBlock + 1) * format.SampleRate / 100;
                        var count = (int)(end - start) * format.Channels;
                        if (audio.Length < count) audio = new short[count];
                        mixer.TryMixAttachedAudio(start, audio.AsSpan(0, count), TimeSpan.FromMilliseconds(audioBlock * 10));
                    }
                }
                var frame = (long)(elapsed.TotalSeconds * frameRate);
                if (mixer.HasVideo && !muted &&
                    (!passthrough || (cameras.ContainsKey(mainVideoTrack) && AllowsMainCamera)) &&
                    frame >= videoFrame)
                {
                    if (video.Length != mixer.VideoFrameBytes) video = new byte[mixer.VideoFrameBytes];
                    hasFrame = mixer.TryMixAttachedVideo(frame, video, elapsed);
                    videoFrame = frame + 1;
                }
            }
            catch (OperationCanceledException) when (outputs > 0)
            {
                // A closing publisher interrupted a blocked send. Its disposal
                // is queued on this thread. Keep preview and other outputs alive.
            }
            catch (Exception error)
            {
                // Never let a worker exception terminate Flutter.
                Console.Error.WriteLine($"HaishinKit mixer stopped: {error.Message}");
                running = false;
                hasFrame = false;
            }
            finally { Monitor.Exit(gate); }
        }

        private void Stop()
        {
            running = false;
            hasFrame = false;
            capture.StopRunning();
            capture.Mixer.VideoTracks.Clear();
        }

        public void Dispose()
        {
            Invoke(() =>
            {
                lock (gate)
                {
                    disposed = true;
                    try { Stop(); }
                    finally { if (outputs == 0) Finish(); }
                }
            }).GetAwaiter().GetResult();
        }

        private void Finish()
        {
            commands.CompleteAdding();
            try { capture.Dispose(); }
            finally
            {
                foreach (var layer in layers.Values) layer.Asset?.Dispose();
                layers.Clear();
            }
        }
    }
}
