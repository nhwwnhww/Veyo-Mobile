import XCTest
@testable import VeyoMobileCore

final class VeyoMobileCoreTests: XCTestCase {
    func testBasicGradeSettingsClampingAndDefaults() {
        let defaults = BasicGradeSettings.default
        XCTAssertTrue(defaults.isDefault)
        XCTAssertEqual(defaults.exposure, 0)

        var clamped = BasicGradeSettings(
            exposure: 9.0,
            contrast: -250.0,
            highlights: .nan,
            shadows: .infinity,
            temperature: 45.0,
            tint: -15.0,
            saturation: 120.0
        )
        XCTAssertEqual(clamped.exposure, 4.0)
        XCTAssertEqual(clamped.contrast, -100.0)
        XCTAssertEqual(clamped.highlights, 0.0)
        XCTAssertEqual(clamped.shadows, 0.0)
        XCTAssertEqual(clamped.temperature, 45.0)
        XCTAssertEqual(clamped.tint, -15.0)
        XCTAssertEqual(clamped.saturation, 100.0)
        XCTAssertFalse(clamped.isDefault)

        clamped.reset(parameter: .exposure)
        XCTAssertEqual(clamped.exposure, 0.0)
        clamped.reset()
        XCTAssertTrue(clamped.isDefault)
    }

    func testBasicGradeSettingsCodableResilience() throws {
        let json = #"{"exposure": 1.25, "saturation": 200}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let decoded = try JSONDecoder().decode(BasicGradeSettings.self, from: data)
        XCTAssertEqual(decoded.exposure, 1.25)
        XCTAssertEqual(decoded.saturation, 100.0)
        XCTAssertEqual(decoded.contrast, 0.0)
    }

    func testGradeParameterFormatting() {
        XCTAssertEqual(GradeParameter.exposure.formattedValue(0.0), "0.00 EV")
        XCTAssertEqual(GradeParameter.exposure.formattedValue(1.5), "+1.50 EV")
        XCTAssertEqual(GradeParameter.contrast.formattedValue(-24.4), "-24")
        XCTAssertEqual(GradeParameter.saturation.formattedValue(0.0), "0")
    }

    func testExportResolutionDimensionsEvenAndAspectPreserving() {
        let orig = ExportResolution.original.resolvedDimensions(sourceWidth: 3841, sourceHeight: 2161)
        XCTAssertEqual(orig.width, 3840)
        XCTAssertEqual(orig.height, 2160)

        let hd = ExportResolution.hd1080p.resolvedDimensions(sourceWidth: 3840, sourceHeight: 2160)
        XCTAssertEqual(hd.width, 1920)
        XCTAssertEqual(hd.height, 1080)

        let portrait = ExportResolution.hd1080p.resolvedDimensions(sourceWidth: 2160, sourceHeight: 3840)
        XCTAssertEqual(portrait.width, 1080)
        XCTAssertEqual(portrait.height, 1920)
    }

    func testVideoClipMetadataBadgesAndTimecode() {
        let meta = VideoClipMetadata(
            filename: "C0012.MP4",
            containerKind: .standardVideo,
            durationSeconds: 65.5,
            nominalFrameRate: 24.0,
            pixelWidth: 3840,
            pixelHeight: 2160,
            codecFourCC: "hvc1",
            codecDisplayName: "HEVC",
            bitDepth: 10,
            chromaSubsampling: .yuv422,
            logProfileHint: .canonLog3Probable
        )
        XCTAssertEqual(meta.compactBadgeText, "4K 10-bit 4:2:2 C-Log3")
        XCTAssertEqual(VideoClipMetadata.formatDuration(65.5), "01:05")
        XCTAssertEqual(VideoClipMetadata.formatTimecode(seconds: 65.5, fps: 24.0), "00:01:05:12")
    }
}
