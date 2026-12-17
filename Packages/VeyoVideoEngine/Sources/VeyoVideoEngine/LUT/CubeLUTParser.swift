import Foundation
import simd

/// Errors raised when parsing a `.cube` 3D LUT file.
public enum CubeLUTError: LocalizedError, Sendable, Equatable {
    case unreadableFile(String)
    case unsupported1DLUT
    case missing3DSize
    case invalid3DSize(Int)
    case invalidDomain
    case invalidDataLine(Int)
    case entryCountMismatch(expected: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let reason):
            "无法读取 .cube LUT 文件：\(reason)"
        case .unsupported1DLUT:
            "暂不支持 1D .cube LUT，请导入标准 3D .cube LUT。"
        case .missing3DSize:
            "无效的 .cube 文件：缺少 LUT_3D_SIZE 定义。"
        case .invalid3DSize(let size):
            "不支持的 3D LUT 网格尺寸（\(size)），有效范围为 2–129。"
        case .invalidDomain:
            "无效的 .cube 域定义（DOMAIN_MAX 必须大于 DOMAIN_MIN）。"
        case .invalidDataLine(let line):
            "无法解析 .cube 文件第 \(line) 行的 RGB 数值。"
        case .entryCountMismatch(let expected, let actual):
            ".cube 数据条目数量不匹配：预期 \(expected) 行，实际 \(actual) 行。"
        }
    }
}

/// Parsed Adobe `.cube` 3D LUT payload in canonical R-fastest, G-middle, B-slowest order.
public struct CubeLUT3D: Equatable, Sendable {
    public let title: String?
    public let size: Int
    public let domainMin: SIMD3<Float>
    public let domainMax: SIMD3<Float>
    public let rgbValues: [SIMD3<Float>]

    public init(
        title: String?,
        size: Int,
        domainMin: SIMD3<Float> = SIMD3<Float>(repeating: 0),
        domainMax: SIMD3<Float> = SIMD3<Float>(repeating: 1),
        rgbValues: [SIMD3<Float>]
    ) {
        self.title = title
        self.size = size
        self.domainMin = domainMin
        self.domainMax = domainMax
        self.rgbValues = rgbValues
    }

    /// Packs `(R, G, B, 1.0)` samples into IEEE-754 binary16 bit patterns for `.rgba16Float` 3D `MTLTexture`.
    public func makeRGBA16FloatBytes() -> [UInt16] {
        var result = [UInt16]()
        result.reserveCapacity(rgbValues.count * 4)
        let one = Self.float32ToFloat16Bits(1.0)
        for rgb in rgbValues {
            result.append(Self.float32ToFloat16Bits(rgb.x))
            result.append(Self.float32ToFloat16Bits(rgb.y))
            result.append(Self.float32ToFloat16Bits(rgb.z))
            result.append(one)
        }
        return result
    }

    @inline(__always)
    private static func float32ToFloat16Bits(_ value: Float) -> UInt16 {
        #if arch(arm64)
        return Float16(value).bitPattern
        #else
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exponent = Int((bits >> 23) & 0xFF) - 127
        let mantissa = bits & 0x007F_FFFF

        if exponent == 128 {
            // Inf or NaN
            if mantissa == 0 {
                return sign | 0x7C00
            }
            return sign | 0x7C00 | UInt16(max(1, mantissa >> 13))
        }
        if exponent > 15 {
            // Overflow to Inf
            return sign | 0x7C00
        }
        if exponent < -14 {
            // Subnormal or zero
            if exponent < -24 {
                return sign
            }
            let fullMantissa = mantissa | 0x0080_0000
            let shift = -14 - exponent + 13
            let subnormal = UInt16(fullMantissa >> shift)
            return sign | subnormal
        }
        let halfExp = UInt16((exponent + 15) << 10)
        let halfMantissa = UInt16(mantissa >> 13)
        return sign | halfExp | halfMantissa
        #endif
    }
}

/// Pure Swift parser for standard Adobe `.cube` 3D LUT files (zero AppKit/UIKit dependencies).
public enum CubeLUTParser {
    private static let minGridSize = 2
    private static let maxGridSize = 129

    public static func parse(url: URL) throws -> CubeLUT3D {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw CubeLUTError.unreadableFile(error.localizedDescription)
        }
        return try parse(data: data)
    }

    public static func parse(data: Data) throws -> CubeLUT3D {
        guard var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw CubeLUTError.unreadableFile("文件编码无法识别。")
        }

        // Strip UTF-8 BOM if present.
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }

        var title: String?
        var size3D: Int?
        var has1DSize = false
        var domainMin = SIMD3<Float>(repeating: 0)
        var domainMax = SIMD3<Float>(repeating: 1)
        var rgbValues: [SIMD3<Float>] = []

        var lineNumber = 0
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            lineNumber += 1

            // Strip inline or full-line '#' comments.
            let uncommented: Substring
            if let hashIdx = rawLine.firstIndex(of: "#") {
                uncommented = rawLine[..<hashIdx]
            } else {
                uncommented = rawLine
            }

            let trimmed = trimWhitespace(uncommented)
            if trimmed.isEmpty {
                continue
            }

            let tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let firstToken = tokens.first else {
                continue
            }

            let keyword = firstToken.uppercased()
            switch keyword {
            case "TITLE":
                title = parseTitle(from: trimmed)

            case "LUT_3D_SIZE":
                guard tokens.count >= 2, let parsedSize = Int(tokens[1]) else {
                    throw CubeLUTError.invalidDataLine(lineNumber)
                }
                guard (minGridSize...maxGridSize).contains(parsedSize) else {
                    throw CubeLUTError.invalid3DSize(parsedSize)
                }
                size3D = parsedSize
                rgbValues.reserveCapacity(parsedSize * parsedSize * parsedSize)

            case "LUT_1D_SIZE":
                has1DSize = true

            case "DOMAIN_MIN":
                domainMin = try parseVec3(tokens: tokens, startIndex: 1, lineNumber: lineNumber)

            case "DOMAIN_MAX":
                domainMax = try parseVec3(tokens: tokens, startIndex: 1, lineNumber: lineNumber)

            case "LUT_3D_INPUT_RANGE":
                guard tokens.count >= 3,
                      let minVal = Float(tokens[1]),
                      let maxVal = Float(tokens[2]),
                      minVal.isFinite,
                      maxVal.isFinite else {
                    throw CubeLUTError.invalidDataLine(lineNumber)
                }
                domainMin = SIMD3<Float>(repeating: minVal)
                domainMax = SIMD3<Float>(repeating: maxVal)

            case "LUT_1D_INPUT_RANGE":
                has1DSize = true

            default:
                // Numeric RGB triplet row.
                guard tokens.count >= 3,
                      let r = Float(tokens[0]),
                      let g = Float(tokens[1]),
                      let b = Float(tokens[2]),
                      r.isFinite, g.isFinite, b.isFinite else {
                    throw CubeLUTError.invalidDataLine(lineNumber)
                }
                rgbValues.append(SIMD3<Float>(r, g, b))
            }
        }

        guard let size3D else {
            if has1DSize {
                throw CubeLUTError.unsupported1DLUT
            }
            throw CubeLUTError.missing3DSize
        }

        guard domainMax.x > domainMin.x,
              domainMax.y > domainMin.y,
              domainMax.z > domainMin.z else {
            throw CubeLUTError.invalidDomain
        }

        let expectedCount = size3D * size3D * size3D
        guard rgbValues.count == expectedCount else {
            throw CubeLUTError.entryCountMismatch(expected: expectedCount, actual: rgbValues.count)
        }

        return CubeLUT3D(
            title: title,
            size: size3D,
            domainMin: domainMin,
            domainMax: domainMax,
            rgbValues: rgbValues
        )
    }

    private static func trimWhitespace(_ s: Substring) -> Substring {
        var slice = s
        while let first = slice.first, first == " " || first == "\t" {
            slice = slice.dropFirst()
        }
        while let last = slice.last, last == " " || last == "\t" {
            slice = slice.dropLast()
        }
        return slice
    }

    private static func parseTitle(from line: Substring) -> String? {
        let rest = trimWhitespace(line.dropFirst("TITLE".count))
        guard !rest.isEmpty else { return nil }
        if rest.first == "\"", rest.last == "\"", rest.count >= 2 {
            let unquoted = String(rest.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            return unquoted.isEmpty ? nil : unquoted
        }
        let plain = String(rest).trimmingCharacters(in: .whitespaces)
        return plain.isEmpty ? nil : plain
    }

    private static func parseVec3(tokens: [Substring], startIndex: Int, lineNumber: Int) throws -> SIMD3<Float> {
        guard tokens.count >= startIndex + 3,
              let x = Float(tokens[startIndex]),
              let y = Float(tokens[startIndex + 1]),
              let z = Float(tokens[startIndex + 2]),
              x.isFinite, y.isFinite, z.isFinite else {
            throw CubeLUTError.invalidDataLine(lineNumber)
        }
        return SIMD3<Float>(x, y, z)
    }
}
