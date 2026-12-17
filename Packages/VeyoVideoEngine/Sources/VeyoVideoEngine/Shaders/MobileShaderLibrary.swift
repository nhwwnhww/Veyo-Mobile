import Foundation
import Metal
import os

/// Thread-safe runtime compiler and pipeline state cache for mobile grading & display shaders.
public final class MobileShaderLibrary: @unchecked Sendable {
    public let device: MTLDevice
    public let gradingPipeline: MTLComputePipelineState
    public let displayPipeline: MTLRenderPipelineState

    private static let cacheLock = OSAllocatedUnfairLock<[UInt64: MobileShaderLibrary]>(initialState: [:])

    public static func shared(for device: MTLDevice) throws -> MobileShaderLibrary {
        let registryID = device.registryID
        if let cached = cacheLock.withLock({ $0[registryID] }) {
            return cached
        }
        let created = try MobileShaderLibrary(device: device)
        return cacheLock.withLock { cache in
            if let existing = cache[registryID] {
                return existing
            }
            cache[registryID] = created
            return created
        }
    }

    public init(device: MTLDevice, displayPixelFormat: MTLPixelFormat = .rgba16Float) throws {
        self.device = device
        let options = MTLCompileOptions()
        if #available(iOS 18.0, macOS 15.0, *) {
            options.mathMode = .safe
            options.mathFloatingPointFunctions = .precise
        }

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: MobileGradingShaderSource.source, options: options)
        } catch {
            throw VideoEngineError.shaderCompilationFailed(error.localizedDescription)
        }

        guard let gradeFn = library.makeFunction(name: MobileGradingShaderSource.gradeKernelName),
              let displayVert = library.makeFunction(name: MobileGradingShaderSource.displayVertexName),
              let displayFrag = library.makeFunction(name: MobileGradingShaderSource.displayFragmentName) else {
            throw VideoEngineError.pipelineCreationFailed("Missing mobile shader entry point function.")
        }

        do {
            self.gradingPipeline = try device.makeComputePipelineState(function: gradeFn)

            let displayDesc = MTLRenderPipelineDescriptor()
            displayDesc.vertexFunction = displayVert
            displayDesc.fragmentFunction = displayFrag
            displayDesc.colorAttachments[0].pixelFormat = displayPixelFormat
            self.displayPipeline = try device.makeRenderPipelineState(descriptor: displayDesc)
        } catch {
            throw VideoEngineError.pipelineCreationFailed(error.localizedDescription)
        }
    }
}
