using HaishinKit.Mixer.Audio;
using HaishinKit.Mixer.Devices;
using HaishinKit.Mixer.Screens;
using HaishinKit.Streaming;

// Managed playback owns the audio clock even while no Flutter view is mounted.
internal sealed class Playback : IStreamPlaybackOutput, IAsyncDisposable
{
    internal readonly MediaOutputScreenObject Video = new();
    private readonly AudioMonitorOutput monitor = new();

    internal async Task StartAudio()
    {
        try
        {
            var speaker = MediaDevices.GetDefaultSpeaker(MediaDevices.ListDevices());
            if (speaker != null) await monitor.SetAsync(speaker);
        }
        catch (Exception error)
        {
            // Video playback remains useful on a host without an audio backend.
            Console.Error.WriteLine($"HaishinKit audio unavailable: {error.GetType().Name}");
        }
    }

    public void OnVideo(ScreenFrame frame) { }

    public void OnAudio(long firstSample, ScreenAudioFrame frame)
    {
        if (!monitor.Enabled) return;
        var samples = frame.Samples.Span;
        if (frame.Channels == 2) monitor.Push(samples);
        else if (frame.Channels == 1 && samples.Length <= 1024)
        {
            Span<short> stereo = stackalloc short[samples.Length * 2];
            for (int i = 0; i < samples.Length; i++)
                stereo[2 * i] = stereo[2 * i + 1] = samples[i];
            monitor.Push(stereo);
        }
    }

    public async ValueTask DisposeAsync()
    {
        Video.Dispose();
        await monitor.DisposeAsync();
    }
}
