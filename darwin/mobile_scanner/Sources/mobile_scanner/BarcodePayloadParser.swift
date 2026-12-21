import CoreImage
import Foundation
import Vision

/// Extracts raw content bytes from a QR code's error-corrected payload.
///
/// Apple's Vision framework does not expose the decoded payload bytes directly
/// for most barcode formats. This parser reads the QR bit stream from
/// `CIQRCodeDescriptor.errorCorrectedPayload` and extracts bytes from
/// Byte-mode (0x04) segments.
///
/// In the default mode, when this parser returns `nil` (e.g. for Numeric or Alphanumeric mode QR
/// codes), the caller falls back to the ISO-Latin-1 round-trip on
/// `payloadStringValue`, which correctly recovers ASCII bytes for those modes.
///
/// **Limitations, see README for full details:**
/// - Kanji mode (0x08) is not yet supported and will cause this parser to
///   return `nil`, falling through to the Latin-1 fallback which cannot
///   round-trip Japanese characters.
/// - Aztec, DataMatrix, and PDF417 are handled separately via the ISO-Latin-1
///   round-trip in the plugin, which has its own constraints.
enum BarcodePayloadParser {

    static func parseQRPayload(from descriptor: CIQRCodeDescriptor) -> Data? {
        let payload = descriptor.errorCorrectedPayload
        let version = descriptor.symbolVersion

        // Character count indicator size for Byte mode:
        //   QR version  1–9:  8 bits
        //   QR version 10–40: 16 bits
        let countBits = version > 9 ? 16 : 8

        var stream = BitStream(data: payload)
        var result = Data()

        while stream.bitsRemaining >= 4 {
            guard let mode = stream.readBits(4) else { break }

            switch mode {
            case 0x0: // Terminator
                return result.isEmpty ? nil : result

            case 0x4: // Byte mode
                guard let count = stream.readBits(countBits),
                      let bytes = stream.readBytes(count) else { return nil }
                result.append(bytes)

            default:
                // Numeric (0x1), Alphanumeric (0x2), Kanji (0x8), ECI (0x7),
                // Structured Append (0x3), etc. are not supported.
                // Return whatever Byte-mode bytes were collected so far.
                return result.isEmpty ? nil : result
            }
        }

        return result.isEmpty ? nil : result
    }

    /// The binary scanner accepts complete Byte-mode segments only. ECI
    /// changes their text interpretation, never the original octets.
    static func binaryQRPayload(_ payload: Data, version: Int) -> Data? {
        // Version 40-L has the largest data block (2956 codewords).
        guard (1...40).contains(version), (1...2956).contains(payload.count) else {
            return nil
        }
        var stream = BitStream(data: payload)
        var bytes = Data()
        var needsSegment = false
        var accepted = false
        defer {
            if !accepted { bytes.resetBytes(in: 0..<bytes.count) }
        }

        while stream.bitsRemaining > 0 {
            guard let mode = stream.readBits(4) else { return nil }
            switch mode {
            case 0: // Terminator followed by alignment zeros and pad codewords.
                let alignment = stream.bitsRemaining % 8
                guard alignment == 0 || stream.readBits(alignment) == 0 else { return nil }
            case 4: // Byte segment
                guard let count = stream.readBits(version < 10 ? 8 : 16),
                      count > 0, count <= stream.bitsRemaining / 8 else { return nil }
                for _ in 0..<count {
                    guard let byte = stream.readBits(8) else { return nil }
                    bytes.append(UInt8(byte))
                }
                needsSegment = false
                continue
            case 7: // Extended Channel Interpretation
                guard !needsSegment, stream.consumeECI() else { return nil }
                needsSegment = true
                continue
            default:
                // Never return just the initial bytes of a mixed-mode QR.
                return nil
            }
            break
        }
        guard !bytes.isEmpty, !needsSegment else { return nil }
        accepted = true
        return bytes
    }

    // MARK: - BitStream

    private struct BitStream {
        private let data: Data
        private var bitOffset: Int = 0

        init(data: Data) {
            self.data = data
        }

        var bitsRemaining: Int {
            return data.count * 8 - bitOffset
        }

        mutating func readBits(_ count: Int) -> Int? {
            guard count > 0, bitsRemaining >= count else { return nil }
            var value = 0
            for _ in 0..<count {
                let byteIndex = bitOffset / 8
                let bitIndex = 7 - (bitOffset % 8)
                if (data[data.startIndex + byteIndex] >> bitIndex) & 1 == 1 {
                    value = (value << 1) | 1
                } else {
                    value = value << 1
                }
                bitOffset += 1
            }
            return value
        }

        /// QR ECI assignments use 0+7, 10+14 or 110+21 bits.
        mutating func consumeECI() -> Bool {
            guard let first = readBits(8) else { return false }
            switch first {
            case 0x00...0x7f:
                return true
            case 0x80...0xbf:
                guard let rest = readBits(8) else { return false }
                return ((first & 0x3f) << 8 | rest) >= 128
            case 0xc0...0xdf:
                guard let rest = readBits(16) else { return false }
                return (16384...999999).contains((first & 0x1f) << 16 | rest)
            default:
                return false
            }
        }

        mutating func readBytes(_ count: Int) -> Data? {
            guard bitsRemaining >= count * 8 else { return nil }
            var result = Data(capacity: count)
            for _ in 0..<count {
                guard let byte = readBits(8) else { return nil }
                result.append(UInt8(byte))
            }
            return result
        }
    }
}
