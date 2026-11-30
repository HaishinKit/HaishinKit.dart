import CoreVideo
import Foundation
import HaishinKit
import VideoToolbox

enum NativeVideoCodecs {
    // Flutter capture/composition uses NV12/BGRA, not caller-prepared matching I420.
    static var supportsSoftwareInputConversion: Bool {
        if #available(iOS 16, *) { return true }
        return false
    }

    static func validateSoftwarePublishing(_ codec: String, mode: StreamSessionMode,
                                          inputConversionSupported: Bool = supportsSoftwareInputConversion) throws {
        guard mode == .publish, ["av1", "vp8", "vp9"].contains(codec), !inputConversionSupported else { return }
        throw NSError(domain: "HaishinKit", code: -1, userInfo: [NSLocalizedDescriptionKey:
            "Software video publishing requires iOS 16 or newer for input conversion."])
    }

    // Discovery must describe the exact factory identifiers selected by the bridge.
    static func softwareEncoding(in registry: VideoCodecRegistry = .shared) async -> Set<VideoCodecType> {
        let factories = await registry.factories
        var codecs: Set<VideoCodecType> = []
        for factory in factories {
            switch factory.identifier {
            case "aom": codecs.formUnion(factory.capabilities.encoding.intersection([.av1]))
            case "vpx": codecs.formUnion(factory.capabilities.encoding.intersection([.vp8, .vp9]))
            default: break
            }
        }
        return codecs
    }

    /// Lists system and registered software encoders, independent of transport support.
    static func supported(range: PluginDynamicRangeMode, registered: Set<VideoCodecType>, inputConversionSupported: Bool = supportsSoftwareInputConversion) throws -> [String] {
        guard range.isSupported else { return [] }
        if range == .hlg { return supportsMain10() ? ["hevc"] : [] }
        var list: CFArray?
        let status = VTCopyVideoEncoderList(nil, &list)
        guard status == noErr, let records = list as? [[String: Any]] else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: nil)
        }
        let types = Set(records.compactMap {
            ($0[kVTVideoEncoderList_CodecType as String] as? NSNumber)?.uint32Value
        })
        let system = [("h264", kCMVideoCodecType_H264), ("hevc", kCMVideoCodecType_HEVC)]
            .filter { types.contains($0.1) }.map(\.0)
        let software: [(String, VideoCodecType)] = [("av1", .av1), ("vp8", .vp8), ("vp9", .vp9)]
        return system + software.filter { inputConversionSupported && registered.contains($0.1) }.map(\.0)
    }

    private static func supportsMain10() -> Bool {
        var session: VTCompressionSession?
        let attributes = [
            kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange),
        ] as CFDictionary
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: 1280, height: 720,
            codecType: kCMVideoCodecType_HEVC, encoderSpecification: nil,
            imageBufferAttributes: attributes, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard status == noErr, let session else { return false }
        defer { VTCompressionSessionInvalidate(session) }
        guard VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel,
                                   value: kVTProfileLevel_HEVC_Main10_AutoLevel) == noErr else { return false }
        return VTCompressionSessionPrepareToEncodeFrames(session) == noErr
    }
}
