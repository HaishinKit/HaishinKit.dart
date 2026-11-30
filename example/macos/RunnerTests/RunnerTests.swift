import AOMHaishinKit
import FlutterMacOS
import HaishinKit
import RTMPHaishinKit
import VPXHaishinKit
import XCTest
@testable import haishin_kit

final class RunnerTests: XCTestCase {
    func testPreviouslyRegisteredCodecsRemainUsable() async throws {
        let registry = VideoCodecRegistry()
        try await registry.register(AOMVideoCodecFactory())
        try await registry.register(VPXVideoCodecFactory())
        try await HaishinKitPlugin.registerCodec(AOMVideoCodecFactory(), in: registry)
        try await HaishinKitPlugin.registerCodec(VPXVideoCodecFactory(), in: registry)
        let factories = await registry.factories
        XCTAssertEqual(factories.map(\.identifier), ["aom", "vpx"])
        let encoding = await NativeVideoCodecs.softwareEncoding(in: registry)
        XCTAssertEqual(encoding, [.av1, .vp8, .vp9])
    }

    func testConcurrentRegistrationIsIdempotent() async throws {
        let registry = VideoCodecRegistry()
        async let first: Void = HaishinKitPlugin.registerCodec(AOMVideoCodecFactory(), in: registry)
        async let second: Void = HaishinKitPlugin.registerCodec(AOMVideoCodecFactory(), in: registry)
        _ = try await (first, second)
        let factories = await registry.factories
        XCTAssertEqual(factories.count, 1)
    }

    func testPartialHostFactoriesDoNotBlockSystemEncoding() async throws {
        let registry = VideoCodecRegistry()
        try await registry.register(HostFactory(identifier: "aom", capabilities: .init(encoding: [.h264])))
        try await registry.register(HostFactory(identifier: "vpx", capabilities: .init(decoding: [.vp8, .vp9])))
        // A different identifier cannot supply an encoder selected through "vpx".
        try await registry.register(HostFactory(identifier: "other", capabilities: .init(encoding: [.vp9])))
        try await HaishinKitPlugin.registerCodec(AOMVideoCodecFactory(), in: registry)
        try await HaishinKitPlugin.registerCodec(VPXVideoCodecFactory(), in: registry)
        let factories = await registry.factories
        XCTAssertEqual(factories.count, 3)
        XCTAssertEqual(factories[0].capabilities.encoding, [.h264])
        XCTAssertEqual(factories[1].capabilities.encoding, [])
        let encoding = await NativeVideoCodecs.softwareEncoding(in: registry)
        XCTAssertTrue(encoding.isEmpty)
        let catalog = try NativeVideoCodecs.supported(range: .sdr, registered: encoding)
        XCTAssertTrue(catalog.contains("h264"))
        XCTAssertFalse(catalog.contains("av1"))
        XCTAssertFalse(catalog.contains("vp8"))
        XCTAssertFalse(catalog.contains("vp9"))
        do {
            _ = try await registry.make(.vp9, operation: .encode, factoryIdentifier: "vpx")
            XCTFail("A decode-only factory must not encode")
        } catch {
            XCTAssertEqual(error as? VideoCodecError, .notRegistered)
        }
    }

    func testUnsupportedInputConversionDisablesPublishingWithoutRemovingDecoders() async throws {
        let registry = VideoCodecRegistry()
        try await HaishinKitPlugin.registerCodec(AOMVideoCodecFactory(), in: registry)
        try await HaishinKitPlugin.registerCodec(VPXVideoCodecFactory(), in: registry)
        let encoding = await NativeVideoCodecs.softwareEncoding(in: registry)
        let catalog = try NativeVideoCodecs.supported(range: .sdr, registered: encoding, inputConversionSupported: false)
        XCTAssertTrue(catalog.contains("h264"))
        for codec in ["av1", "vp8", "vp9"] {
            XCTAssertFalse(catalog.contains(codec))
            XCTAssertThrowsError(try NativeVideoCodecs.validateSoftwarePublishing(codec, mode: .publish, inputConversionSupported: false))
            XCTAssertNoThrow(try NativeVideoCodecs.validateSoftwarePublishing(codec, mode: .playback, inputConversionSupported: false))
        }
        XCTAssertNoThrow(try NativeVideoCodecs.validateSoftwarePublishing("h264", mode: .publish, inputConversionSupported: false))
        XCTAssertNoThrow(try NativeVideoCodecs.validateSoftwarePublishing("hevc", mode: .publish, inputConversionSupported: false))
        let capabilities = await registry.capabilities
        XCTAssertTrue(capabilities.decoding.isSuperset(of: [.av1, .vp8, .vp9]))
    }

    @MainActor
    func testCustomSessionSchemeRetainsH264Settings() async {
        await StreamSessionBuilderFactory.shared.register(CustomSessionFactory())
        let plugin = HaishinKitPlugin()
        let created = await invoke(plugin, "newSession", ["url": "hostrtmp://127.0.0.1/live/test", "mode": "publish"])
        guard let memory = created as? NSNumber else {
            XCTFail("Custom factory must create a session: \(String(describing: created))")
            return
        }
        let configured = await invoke(plugin, "StreamSession#setVideoSettings", [
            "memory": memory, "settings": ["codec": "h264", "width": 320, "height": 180, "bitrate": 400000]
        ])
        XCTAssertNil(configured)
        let unsupported = await invoke(plugin, "StreamSession#setVideoSettings", [
            "memory": memory, "settings": ["codec": "vp9"]
        ])
        XCTAssertTrue(unsupported is FlutterError)
        _ = await invoke(plugin, "StreamSession#dispose", ["memory": memory])
    }

    @MainActor
    private func invoke(_ plugin: HaishinKitPlugin, _ method: String, _ arguments: [String: Any]) async -> Any? {
        await withCheckedContinuation { continuation in
            plugin.handle(FlutterMethodCall(methodName: method, arguments: arguments)) {
                continuation.resume(returning: $0)
            }
        }
    }
}

private struct HostFactory: VideoCodecFactory {
    let identifier: String
    let capabilities: VideoCodecCapabilities
    func make(_ codec: VideoCodecType, operation: VideoCodecOperation,
              configuration: VideoCodecConfiguration) throws -> any VideoCodecConvertible {
        throw VideoCodecError.unsupportedCodec
    }
}

private struct CustomSessionFactory: StreamSessionFactory {
    let supportedProtocols: Set<String> = ["hostrtmp"]
    func make(_ uri: URL, mode: StreamSessionMode, configuration: (any StreamSessionConfiguration)?) -> any StreamSession {
        var components = URLComponents(url: uri, resolvingAgainstBaseURL: false)!
        components.scheme = "rtmp"
        return RTMPSessionFactory().make(components.url!, mode: mode, configuration: configuration)
    }
}
