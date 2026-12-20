/// The capture, composition, and display range selected before creating a session.
///
/// HLG publishing uses RTMP(S) with HEVC Main10 or, on compatible Android
/// and desktop hosts, AV1 Main10. Desktop previews are tone mapped to SDR.
enum DynamicRangeMode { sdr, hlg }
