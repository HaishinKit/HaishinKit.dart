using HaishinKit.Mixer;
using HaishinKit.Mixer.Audio;
using HaishinKit.Mixer.Screens;
using HaishinKit.Mixer.Video;

// ManagedMediaMixer requests an NV12 preview. Compose into full precision
// first and give the synchronous encoder the same frame before the next tick.
internal sealed class HlgCanvas : IVideoCompositor
{
    private byte[] p010 = [];
    // Read only within the mixer's synchronous Preview callback.
    internal ReadOnlySpan<byte> Pixels => p010;

    public void Compose(int width, int height, ReadOnlySpan<VideoLayer> layers, Span<byte> destination)
    {
        if (p010.Length != destination.Length * 2) p010 = new byte[destination.Length * 2];
        P010HlgCompositor.Compose(width, height, layers, p010);
        var frame = new ScreenFrame(p010, width, height) { Format = VideoLayerFormat.P010HlgBt2020 };
        HlgSdrConverter.Convert(frame).Pixels.Span.CopyTo(destination);
    }

    internal sealed class Output(HlgCanvas canvas, MediaMixer mixer, IFormattedMediaMixerOutput encoder)
        : IFormattedMediaMixerOutput, IDisposable
    {
        public void OnAudio(TimeSpan time, ReadOnlySpan<short> samples, MixerAudioFormat format) =>
            encoder.OnAudio(time, samples, format);

        public void OnVideo(TimeSpan time, ReadOnlySpan<byte> preview, int width, int height) =>
            encoder.OnVideo(time, canvas.p010, width, height);

        public void Dispose() => mixer.UnregisterOutput(this);
    }
}
