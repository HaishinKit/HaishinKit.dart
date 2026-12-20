using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text.Json;
using HaishinKit.Codecs;
using HaishinKit.Mixer;
using HaishinKit.Mixer.Devices;
using HaishinKit.Mixer.Screens;

internal static partial class Mixers
{
    [UnmanagedCallersOnly(EntryPoint = "hk_camera_frames", CallConvs = [typeof(CallConvCdecl)])]
    internal static long CameraFrames(int mixer) =>
        Active.TryGetValue(mixer, out var owner) ? Interlocked.Read(ref owner.CameraFrames) : -1;

    // A negative-free result encodes the implicit camera as track + 1.
    [UnmanagedCallersOnly(EntryPoint = "hk_scene_layers", CallConvs = [typeof(CallConvCdecl)])]
    internal static int SceneLayers(int mixer, int operation, int firstSlot)
    {
        try { return Find(mixer).SceneLayers(operation, firstSlot); }
        catch (Exception) { return -1; }
    }

    // Camera tracks occupy 0..255. Each screen child has an independent slot
    // above them, including when two children reference the same camera.
    [UnmanagedCallersOnly(EntryPoint = "hk_overlay", CallConvs = [typeof(CallConvCdecl)])]
    internal static unsafe int Overlay(int id, int slot, int source, int x, int y,
        int width, int height, byte* data, int length)
    {
        try
        {
            if (slot < 256 || source is < -3 or > 255) return -1;
            var capture = Find(id);
            if (source == -2)
            {
                capture.UpdateLayer(slot, null);
                return 0;
            }
            if (width is < 2 or > 4096 || height is < 2 or > 4096 || ((width | height) & 1) != 0)
                return -1;
            ScreenFrame? frame = null;
            if (source == -3 || source >= 0)
            {
                if (data == null || length is <= 0 or > 65536) return -1;
                using var json = JsonDocument.Parse(new ReadOnlySpan<byte>(data, length).ToArray());
                var properties = json.RootElement;
                string? path = null;
                var loop = false;
                if (source == -3)
                {
                    path = properties.GetProperty("path").GetString();
                    if (string.IsNullOrEmpty(path) || !Path.IsPathFullyQualified(path) || !File.Exists(path)) return -1;
                    loop = properties.GetProperty("loop").GetBoolean();
                }
                var gravity = properties.GetProperty("gravity").GetString();
                var radius = properties.GetProperty("radius").GetDouble();
                if (!double.IsFinite(radius) || radius < 0) return -1;
                var fill = gravity == "resizeAspectFill";
                var placement = fill ? ScreenPlacement.AspectFill(x, y, width, height)
                    : new ScreenPlacement(x, y, width, height, gravity == "resizeAspect");
                capture.UpdateLayer(slot, new Layer(source, placement, null, path, loop, Radius: radius, Fill: fill));
                return 0;
            }
            if (source == -1)
            {
                if (data == null || length != width * height * 4) return -1;
                var pixels = new Span<byte>(data, length);
                for (var i = 0; i < length; i += 4)
                    (pixels[i], pixels[i + 2]) = (pixels[i + 2], pixels[i]);
                frame = ScreenFrame.FromBgra32(pixels, width, height, width * 4);
            }
            capture.UpdateLayer(slot, new Layer(source, new ScreenPlacement(x, y, width, height), frame));
            return 0;
        }
        catch (ArgumentException) { return -1; }
        catch (Exception) { return -3; }
    }

    internal sealed record Layer(int Track, ScreenPlacement Placement, ScreenFrame? Frame,
        string? Path = null, bool Loop = false, AssetScreenObject? Asset = null,
        double Radius = 0, bool Fill = false);

    internal sealed partial class Capture
    {
        private readonly Dictionary<int, Layer> layers = new();

        internal long CameraFrames;

        // Upload a replacement graph outside the active slot range. Only its
        // explicit video nodes may request camera frames after the swap.
        private int firstActive;
        private int firstPending = int.MaxValue;

        // A restored scene can explicitly hide or omit the camera. In direct
        // mode only pass a track that has a visible, committed camera layer.
        private bool AllowsMainCamera
        {
            get
            {
                if (firstActive == 0) return true;
                if (!passthrough) return false;
                foreach (var (slot, layer) in layers)
                    if (slot >= firstActive && slot < firstPending && layer.Track == mainVideoTrack)
                        return true;
                return false;
            }
        }

        internal int SceneLayers(int operation, int firstSlot)
        {
            lock (gate)
            {
                ObjectDisposedException.ThrowIf(disposed, this);
                switch (operation)
                {
                    case 0: return firstActive == 0 ? mainVideoTrack + 1 : 0;
                    case 1 when firstPending == int.MaxValue && firstSlot >= 256 && firstSlot >= firstActive:
                        firstPending = firstSlot;
                        break;
                    case 2 when firstPending == firstSlot:
                        firstActive = firstSlot;
                        firstPending = int.MaxValue;
                        hasFrame = false;
                        break;
                    case 3 when firstPending == firstSlot:
                        firstPending = int.MaxValue;
                        break;
                    case 4 when firstPending == firstSlot:
                        // Opening an asset only starts the async reader. Do not
                        // commit until each staged reader has decoded video.
                        var ready = true;
                        foreach (var (slot, layer) in layers)
                        {
                            if (slot < firstSlot || layer.Asset is not { } asset) continue;
                            if (asset.Failed) return -1;
                            if (asset.Latest is not null) continue;
                            if (asset.Completion.IsCompleted) return -1;
                            ready = false;
                        }
                        return ready ? 1 : 0;
                    default: return -1;
                }
                return 0;
            }
        }

        private void AttachCamera(ManagedMediaMixer target, int track, MediaDevice camera, int fps)
        {
            var mixer = target.Mixer;
            target.AttachVideo(track, () =>
            {
                var device = new DeviceVideoSource(camera, mixer.Width, mixer.Height, fps);
                mixer.VideoTracks.AttachVideo(track, index =>
                {
                    var frame = device.GetVideo(index);
                    if (frame != null) Interlocked.Increment(ref CameraFrames);
                    return frame;
                });
                var source = mixer.VideoTracks.Source(track);
                // The default background displays the main camera. Additional
                // camera tracks are drawn only via explicit video children.
                return (index => track == mainVideoTrack && AllowsMainCamera ? source(index) : null, device);
            });
        }

        private void AttachLayer(ManagedMediaMixer target, int slot, Layer layer)
        {
            ScreenVideoSource source = layer.Track switch
            {
                -3 => layer.Asset!.GetFrame,
                -1 => _ => layer.Frame,
                _ => target.Mixer.VideoTracks.Source(layer.Track)
            };
            target.AttachVideo(slot, () =>
            {
                var binding = new LayerBinding(index =>
                    slot < firstActive || slot >= firstPending || passthrough
                        ? null : source(index), layer);
                return (binding.Read, binding);
            }, layer.Placement, zIndex: slot);
        }

        private sealed class LayerBinding(ScreenVideoSource source, Layer layer) : IDisposable
        {
            private ScreenVideoSource? current = source;
            private int maskWidth, maskHeight;
            private byte[]? mask;

            internal ScreenFrame? Read(long index)
            {
                var frame = current?.Invoke(index);
                // AspectFill expands the draw rectangle. Mask the excess even
                // for square corners, so overflow cannot cover adjacent layers.
                if (frame is null || (layer.Radius == 0 && !layer.Fill)) return frame;
                // A camera can feed multiple placements. Never modify the shared frame.
                if (mask is null || maskWidth != frame.Width || maskHeight != frame.Height)
                {
                    mask = CornerMask(frame.Width, frame.Height);
                    maskWidth = frame.Width;
                    maskHeight = frame.Height;
                }
                if (frame.Alpha.IsEmpty) return frame with { Alpha = mask };
                var alpha = frame.Alpha.ToArray();
                for (var i = 0; i < mask.Length; i++)
                    alpha[i] = (byte)((alpha[i] * mask[i] + 127) / 255);
                return frame with { Alpha = alpha };
            }

            // ScreenFrame alpha is indexed in source pixels; radii are in output
            // pixels. Map through the same centered fit/fill as ScreenPlacement.
            private byte[] CornerMask(int width, int height)
            {
                var box = layer.Placement;
                var sx = (double)box.Width / width;
                var sy = (double)box.Height / height;
                if (layer.Fill) sx = sy = Math.Max(sx, sy);
                else if (box.Fit) sx = sy = Math.Min(sx, sy);
                var halfWidth = Math.Min(box.Width, width * sx) / 2;
                var halfHeight = Math.Min(box.Height, height * sy) / 2;
                var radius = Math.Min(layer.Radius, Math.Min(halfWidth, halfHeight));
                var alpha = new byte[checked(width * height)];
                for (var y = 0; y < height; y++)
                {
                    var dy = Math.Abs(y + .5 - height / 2d) * sy - halfHeight + radius;
                    var row = alpha.AsSpan(y * width, width);
                    row.Fill(255);
                    for (var x = 0; x < (width + 1) / 2; x++)
                    {
                        var dx = (width / 2d - x - .5) * sx - halfWidth + radius;
                        var distance = dx > 0 && dy > 0 ? Math.Sqrt(dx * dx + dy * dy) : Math.Max(dx, dy);
                        var coverage = radius + .5 - distance;
                        if (coverage >= 1) break;
                        row[x] = row[width - 1 - x] = (byte)(255 * Math.Max(0, coverage));
                    }
                }
                return alpha;
            }

            public void Dispose()
            {
                current = null;
                mask = null;
            }
        }

        internal void UpdateLayer(int slot, Layer? layer)
        {
            lock (gate)
            {
                ObjectDisposedException.ThrowIf(disposed, this);
                layers.TryGetValue(slot, out var old);
                if (layer is null)
                {
                    capture.AttachVideo(slot, null);
                    layers.Remove(slot);
                    hasFrame = false;
                }
                else
                {
                    if (layer.Path is not null)
                    {
                        Session.Initialize();
                        var asset = old?.Path == layer.Path && old.Loop == layer.Loop
                            ? old.Asset : new AssetScreenObject(layer.Path, layer.Loop, VideoCodecRegistry.Shared);
                        layer = layer with { Asset = asset };
                    }
                    try
                    {
                        AttachLayer(capture, slot, layer);
                        layers[slot] = layer;
                    }
                    catch
                    {
                        if (layer.Asset != old?.Asset) layer.Asset?.Dispose();
                        throw;
                    }
                }
                // Windows keeps the MP4 locked until the decoder worker exits.
                // Dart removes the screen's temporary files after this returns.
                if (old?.Asset is { } retired && retired != layer?.Asset)
                    retired.DisposeAsync().AsTask().GetAwaiter().GetResult();
            }
        }
    }
}
