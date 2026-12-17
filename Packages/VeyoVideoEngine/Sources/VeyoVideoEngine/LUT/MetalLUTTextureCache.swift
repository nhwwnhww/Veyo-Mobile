import Foundation
import Metal
import os
import simd
import VeyoMobileCore

/// Thread-safe GPU 3D LUT texture cache mapping custom `.cube` preset IDs to `.rgba16Float` `.type3D` Metal textures.
public final class MetalLUTTextureCache: @unchecked Sendable {
    public struct ResolvedLUT3D: @unchecked Sendable {
        public let texture: MTLTexture
        public let size: UInt32
        public let domainMin: SIMD3<Float>
        public let domainMax: SIMD3<Float>
    }

    private enum CacheEntry: @unchecked Sendable {
        case loaded(ResolvedLUT3D)
        case failed
    }

    public let device: MTLDevice
    public let dummyTexture: MTLTexture

    private let lock = OSAllocatedUnfairLock<[String: CacheEntry]>(initialState: [:])

    public init(device: MTLDevice) throws {
        self.device = device
        self.dummyTexture = try Self.makeDummyTexture(device: device)
    }

    /// Resolves and caches the 3D Metal texture for a custom `.cube` preset ID.
    /// Returns `nil` for built-in looks, empty IDs, or unavailable/invalid `.cube` files.
    public func resolve(presetID: String?) -> ResolvedLUT3D? {
        guard let presetID, !presetID.isEmpty else {
            return nil
        }
        if VideoBuiltInLook.from(presetID: presetID) != nil {
            return nil
        }

        if let cached = lock.withLockUnchecked({ $0[presetID] }) {
            switch cached {
            case .loaded(let resolved): return resolved
            case .failed: return nil
            }
        }

        guard let lutEntry = VideoLUTStore.lut(withID: presetID) else {
            lock.withLockUnchecked { $0[presetID] = .failed }
            return nil
        }

        do {
            let parsed = try CubeLUTParser.parse(url: VideoLUTStore.fileURL(for: lutEntry))
            let texture = try upload3DTexture(from: parsed, label: lutEntry.name)
            let resolved = ResolvedLUT3D(
                texture: texture,
                size: UInt32(parsed.size),
                domainMin: parsed.domainMin,
                domainMax: parsed.domainMax
            )
            lock.withLockUnchecked { $0[presetID] = .loaded(resolved) }
            return resolved
        } catch {
            lock.withLockUnchecked { $0[presetID] = .failed }
            return nil
        }
    }

    public func preload(presetID: String) {
        _ = resolve(presetID: presetID)
    }

    public func evict(presetID: String) {
        lock.withLockUnchecked {
            _ = $0.removeValue(forKey: presetID)
        }
    }

    public func evictAll() {
        lock.withLockUnchecked {
            $0.removeAll()
        }
    }

    private func upload3DTexture(from cube: CubeLUT3D, label: String) throws -> MTLTexture {
        let size = cube.size
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba16Float
        desc.width = size
        desc.height = size
        desc.depth = size
        desc.mipmapLevelCount = 1
        desc.usage = [.shaderRead]
        desc.storageMode = .shared

        guard let texture = device.makeTexture(descriptor: desc) else {
            throw VideoEngineError.pipelineCreationFailed("无法分配 \(size)³ 3D LUT Metal 纹理。")
        }
        texture.label = "VeyoMobile.LUT3D.\(label)"

        let bytes = cube.makeRGBA16FloatBytes()
        let bytesPerRow = size * MemoryLayout<UInt16>.stride * 4
        let bytesPerImage = bytesPerRow * size
        bytes.withUnsafeBytes { rawBuf in
            guard let baseAddress = rawBuf.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake3D(0, 0, 0, size, size, size),
                mipmapLevel: 0,
                slice: 0,
                withBytes: baseAddress,
                bytesPerRow: bytesPerRow,
                bytesPerImage: bytesPerImage
            )
        }
        return texture
    }

    private static func makeDummyTexture(device: MTLDevice) throws -> MTLTexture {
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba16Float
        desc.width = 1
        desc.height = 1
        desc.depth = 1
        desc.mipmapLevelCount = 1
        desc.usage = [.shaderRead]
        desc.storageMode = .shared

        guard let texture = device.makeTexture(descriptor: desc) else {
            throw VideoEngineError.pipelineCreationFailed("Failed to allocate dummy 3D LUT texture.")
        }
        texture.label = "VeyoMobile.DummyLUT3D"
        var identityPixel: [UInt16] = [0, 0, 0, 0x3C00] // (0, 0, 0, 1.0) in float16
        texture.replace(
            region: MTLRegionMake3D(0, 0, 0, 1, 1, 1),
            mipmapLevel: 0,
            slice: 0,
            withBytes: &identityPixel,
            bytesPerRow: MemoryLayout<UInt16>.stride * 4,
            bytesPerImage: MemoryLayout<UInt16>.stride * 4
        )
        return texture
    }
}
