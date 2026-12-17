import CoreVideo
import Metal
import simd
import VeyoMobileCore
import XCTest
@testable import VeyoVideoEngine

final class ColorScienceTests: XCTestCase {
    func testCanonLog3MiddleGreyAndRoundTrip() {
        let greyLog3 = ColorScience.CanonLog3.encode(0.18)
        XCTAssertEqual(greyLog3, 0.34339, accuracy: 0.001)

        let samples = [-0.03, 0.0, 0.01, 0.18, 0.9, 4.5]
        for s in samples {
            let encoded = ColorScience.CanonLog3.encode(s)
            let decoded = ColorScience.CanonLog3.decode(encoded)
            XCTAssertEqual(decoded, s, accuracy: 1e-6)
        }
    }

    func testCanonLog2MiddleGreyAndRoundTrip() {
        let greyLog2 = ColorScience.CanonLog2.encode(0.18)
        XCTAssertEqual(greyLog2, 0.39825, accuracy: 0.001)

        let samples = [-0.02, 0.0, 0.02, 0.18, 1.0, 6.0]
        for s in samples {
            let encoded = ColorScience.CanonLog2.encode(s)
            let decoded = ColorScience.CanonLog2.decode(encoded)
            XCTAssertEqual(decoded, s, accuracy: 1e-6)
        }
    }

    func testRec709TransferAndCinemaGamutWhitePoint() {
        for v in [0.0, 0.01, 0.18, 0.5, 1.0] {
            let e = ColorScience.Rec709Transfer.oetf(v)
            let l = ColorScience.Rec709Transfer.inverseOETF(e)
            XCTAssertEqual(l, v, accuracy: 1e-6)
        }

        let matrix = ColorScience.gamutMatrix(
            from: ColorScience.cinemaGamutPrimaries,
            to: ColorScience.rec709Primaries
        )
        let whiteOut = matrix * SIMD3<Double>(1.0, 1.0, 1.0)
        XCTAssertEqual(whiteOut.x, 1.0, accuracy: 1e-4)
        XCTAssertEqual(whiteOut.y, 1.0, accuracy: 1e-4)
        XCTAssertEqual(whiteOut.z, 1.0, accuracy: 1e-4)
    }

    func testYCbCr10BitQuantization() {
        let q = ColorScience.YCbCrQuantization.make(bitDepth: 10, storageBitDepth: 16, fullRange: false)
        XCTAssertEqual(q.lumaOffset, 64.0, accuracy: 1e-6)
        XCTAssertEqual(q.lumaRange, 876.0, accuracy: 1e-6)
        XCTAssertEqual(q.chromaOffset, 512.0, accuracy: 1e-6)
        XCTAssertEqual(q.chromaRange, 896.0, accuracy: 1e-6)
        XCTAssertEqual(q.codeScale, 65535.0 / 64.0, accuracy: 1e-6)
    }

    func testMetalOffscreenGradingParityWithCPUReference() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable in current environment.")
        }
        let renderer = try MobileVideoMetalRenderer(device: device)
        let greyCLog3 = ColorScience.CanonLog3.encode(0.18)
        let greyCLog2 = ColorScience.CanonLog2.encode(0.18)

        let pb3 = try make10Bit422PixelBuffer(lumaNormalized: greyCLog3)
        let grade3 = MobileGradeConfiguration(
            inputProfile: .canonLog3ToRec709,
            toneMapping: .softRollOff,
            basic: BasicGradeSettings(exposure: 0.4, contrast: 15, highlights: -10, shadows: 12, temperature: 8, tint: -4, saturation: 10)
        )
        let tex3 = try renderer.gradePixelBufferOffscreen(pb3, grade: grade3)
        let gpuRGB3 = readTopLeftRGBA16F(from: tex3)

        let q = VideoPixelFormatDescriptor.descriptor(for: kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange)!.quantization
        let yCode3 = ((Float(greyCLog3) * Float(1023)) - Float(q.lumaOffset)) / Float(q.lumaRange)
        let cpuRGB3 = ColorScience.evaluateGrade(
            rgbPrime: SIMD3<Double>(repeating: Double(yCode3)),
            quantization: q,
            grade: grade3
        )
        XCTAssertEqual(Double(gpuRGB3.x), cpuRGB3.x, accuracy: 0.005)
        XCTAssertEqual(Double(gpuRGB3.y), cpuRGB3.y, accuracy: 0.005)
        XCTAssertEqual(Double(gpuRGB3.z), cpuRGB3.z, accuracy: 0.005)

        let pb2 = try make10Bit422PixelBuffer(lumaNormalized: greyCLog2)
        let grade2 = MobileGradeConfiguration(
            inputProfile: .canonLog2ToRec709,
            toneMapping: .softRollOff,
            basic: BasicGradeSettings(exposure: -0.25, contrast: 10, saturation: 5)
        )
        let tex2 = try renderer.gradePixelBufferOffscreen(pb2, grade: grade2)
        let gpuRGB2 = readTopLeftRGBA16F(from: tex2)
        let yCode2 = ((Float(greyCLog2) * Float(1023)) - Float(q.lumaOffset)) / Float(q.lumaRange)
        let cpuRGB2 = ColorScience.evaluateGrade(
            rgbPrime: SIMD3<Double>(repeating: Double(yCode2)),
            quantization: q,
            grade: grade2
        )
        XCTAssertEqual(Double(gpuRGB2.x), cpuRGB2.x, accuracy: 0.005)
        XCTAssertEqual(Double(gpuRGB2.y), cpuRGB2.y, accuracy: 0.005)
        XCTAssertEqual(Double(gpuRGB2.z), cpuRGB2.z, accuracy: 0.005)
    }

    // MARK: - Helpers

    private func make10Bit422PixelBuffer(lumaNormalized: Double) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            4,
            4,
            kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
            attrs as CFDictionary,
            &pb
        )
        guard status == kCVReturnSuccess, let pb else {
            throw NSError(domain: "ColorScienceTests", code: Int(status))
        }
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        let code10 = UInt16(min(1023, max(0, Int((lumaNormalized * 1023.0).rounded()))))
        let msbY = code10 << 6
        let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        for row in 0..<4 {
            let ptr = yBase.advanced(by: row * yStride).assumingMemoryBound(to: UInt16.self)
            for col in 0..<4 {
                ptr[col] = msbY
            }
        }

        let chromaMSB: UInt16 = 512 << 6
        let uvBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        for row in 0..<4 {
            let ptr = uvBase.advanced(by: row * uvStride).assumingMemoryBound(to: UInt16.self)
            for col in 0..<4 {
                ptr[col] = chromaMSB
            }
        }
        return pb
    }

    private func readTopLeftRGBA16F(from texture: MTLTexture) -> SIMD3<Float> {
        var pixel: [UInt16] = [0, 0, 0, 0]
        texture.getBytes(
            &pixel,
            bytesPerRow: 8,
            from: MTLRegionMake2D(0, 0, 1, 1),
            mipmapLevel: 0
        )
        return SIMD3(
            Float(Float16(bitPattern: pixel[0])),
            Float(Float16(bitPattern: pixel[1])),
            Float(Float16(bitPattern: pixel[2]))
        )
    }
}
