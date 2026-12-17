import CoreVideo
import Foundation

public enum VideoEngineError: LocalizedError, Sendable {
    case metalUnavailable
    case shaderCompilationFailed(String)
    case pipelineCreationFailed(String)
    case textureCacheCreationFailed(CVReturn)
    case unsupportedPixelFormat(OSType)
    case unreadableAsset(String)
    case missingVideoTrack
    case crmDecoderUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .metalUnavailable:
            "当前设备不支持 Metal GPU 加速。"
        case .shaderCompilationFailed(let reason):
            "Metal 着色器编译失败：\(reason)"
        case .pipelineCreationFailed(let reason):
            "Metal 渲染管线创建失败：\(reason)"
        case .textureCacheCreationFailed(let status):
            "CVMetalTextureCache 初始化失败（错误码：\(status)）。"
        case .unsupportedPixelFormat(let format):
            "不支持的像素格式：0x\(String(format, radix: 16))。"
        case .unreadableAsset(let reason):
            "无法读取视频文件：\(reason)"
        case .missingVideoTrack:
            "文件中未找到有效视频轨道。"
        case .crmDecoderUnavailable(let reason):
            reason
        }
    }
}
