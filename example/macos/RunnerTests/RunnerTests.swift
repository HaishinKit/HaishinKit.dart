import AOMHaishinKit
import HaishinKit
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
        XCTAssertTrue(factories[0].capabilities.supports(.av1, operation: .encode))
        XCTAssertTrue(factories[1].capabilities.supports(.vp9, operation: .decode))
    }

    func testConcurrentRegistrationIsIdempotent() async throws {
        let registry = VideoCodecRegistry()
        async let first: Void = HaishinKitPlugin.registerCodec(AOMVideoCodecFactory(), in: registry)
        async let second: Void = HaishinKitPlugin.registerCodec(AOMVideoCodecFactory(), in: registry)
        _ = try await (first, second)
        let factories = await registry.factories
        XCTAssertEqual(factories.count, 1)
    }

    func testConflictingCapabilitiesAreNotSilentlyAccepted() async throws {
        let registry = VideoCodecRegistry()
        try await registry.register(ConflictingFactory())
        do {
            try await HaishinKitPlugin.registerCodec(AOMVideoCodecFactory(), in: registry)
            XCTFail("A conflicting identifier must fail")
        } catch {
            XCTAssertEqual(error as? VideoCodecError, .duplicateFactory("aom"))
        }
        let factories = await registry.factories
        XCTAssertEqual(factories.count, 1)
        XCTAssertEqual(factories[0].capabilities.encoding, [.h264])
    }
}

private struct ConflictingFactory: VideoCodecFactory {
    let identifier = "aom"
    let capabilities = VideoCodecCapabilities(encoding: [.h264])
    func make(_ codec: VideoCodecType, operation: VideoCodecOperation,
              configuration: VideoCodecConfiguration) throws -> any VideoCodecConvertible {
        throw VideoCodecError.unsupportedCodec
    }
}
