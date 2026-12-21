// From the plugin root, run the standalone parser tests on macOS:
// swiftc darwin/mobile_scanner/Sources/mobile_scanner/BarcodePayloadParser.swift \
//   darwin/Tests/BinaryQRTests.swift -o /tmp/binary-qr-tests && /tmp/binary-qr-tests
import CoreImage
import Foundation

#if BINARY_QR_VISION_TEST
import FlutterMacOS
import Vision
#endif

@main
struct BinaryQRTests {
    static func main() throws {
        // Each fixture is the actual MSB-first QR codeword stream.
        func decode(_ codewords: [UInt8], _ version: Int = 1) -> Data? {
            BarcodePayloadParser.binaryQRPayload(Data(codewords), version: version)
        }

        let single: [UInt8] = [0x40, 0x30, 0x0f, 0xf8, 0x00]
        let bytes = Data([0, 255, 128])
        precondition(decode(single) == bytes)
        precondition(decode(single + [0xec, 0x11], 9) == bytes)
        precondition(decode(single, 10) == nil)
        precondition(decode(single, 0) == nil)
        precondition(decode([0x40, 0x00, 0x30, 0x0f, 0xf8, 0x00], 10) == bytes)
        precondition(decode([0x40, 0x00, 0x30, 0x0f, 0xf8, 0x00], 40) == bytes)
        precondition(decode([0x40, 0x00, 0x30, 0x0f, 0xf8, 0x00], 41) == nil)
        precondition(decode([], 1) == nil)
        precondition(decode(Array(repeating: 0, count: 2957), 40) == nil)
        for length in 1..<single.count {
            precondition(decode(Array(single.prefix(length))) == nil)
        }

        // Two one-byte segments exactly fill the final codeword.
        precondition(decode([0x40, 0x1a, 0xb4, 0x01, 0xcd]) == Data([0xab, 0xcd]))
        // ECI 26, 128 and 16384 precede the same invalid UTF-8 byte.
        for prefix: [UInt8] in [[0x71, 0xa4], [0x78, 0x08, 0x04], [0x7c, 0x04, 0x00, 0x04]] {
            precondition(decode(prefix + [1, 0xff, 0]) == Data([255]))
        }
        // A change of ECI between segments contributes no output bytes.
        precondition(decode([0x40, 0x1a, 0xb7, 0x1a, 0x40, 0x1c, 0xd0]) == Data([0xab, 0xcd]))
        for invalid: [UInt8] in [
            [0x40, 0], // Empty byte segment
            [0x40, 0x1a, 0xb4], // Missing second count
            [0x40, 0x1a, 0xb4, 2, 0xff], // Truncated second segment
            [0x40, 0x1a, 0xb7, 26], // Dangling ECI
            [0x40, 0x1a, 0xb7, 0xc0], // Truncated ECI
            [0x7e, 0x04, 1, 0xff], // Reserved ECI prefix
            [0x78, 0x00, 0x14, 1, 0xff], // Overlong assignment
            [0x7c, 0xf4, 0x24, 0x04, 1, 0xff], // Assignment 1000000
            [0x71, 0xa4, 1, 0xff, 1], // Nonzero terminator alignment bits
        ] {
            precondition(decode(invalid) == nil)
        }
        for mode: UInt8 in 1...15 where mode != 4 && mode != 7 {
            precondition(decode([0x40, 0x1a, 0xb0 | mode, 0, 0]) == nil)
        }

        // The existing default path still returns its best-effort prefix.
        let mixed = Data([0x40, 0x1a, 0xb1, 0, 0])
        guard let descriptor = CIQRCodeDescriptor(
            payload: mixed, symbolVersion: 1, maskPattern: 0, errorCorrectionLevel: .levelM
        ) else { fatalError("Could not construct QR descriptor") }
        precondition(BarcodePayloadParser.parseQRPayload(from: descriptor) == Data([0xab]))
        print("Binary QR parser tests passed")

        #if BINARY_QR_VISION_TEST
        try visionTest()
        #endif
    }

    #if BINARY_QR_VISION_TEST
    private static func visionTest() throws {
        let input = Data([0, 0xff, 0x80, 0x81, 0x1b, 0x0a, 0])
        let generator = CIFilter(name: "CIQRCodeGenerator")!
        generator.setValue(input, forKey: "inputMessage")
        let qr = generator.outputImage!
        let paper = CIImage(color: CIColor.white).cropped(to: qr.extent.insetBy(dx: -4, dy: -4))
        let image = qr.composited(over: paper).transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(ciImage: image).perform([request])
        guard let code = request.results?.first,
              let data = code.liveMap(imageWidth: 360, imageHeight: 360, scanWindow: nil, binary: true),
              let raw = data["rawBytes"] as? FlutterStandardTypedData else {
            fatalError("Missing binary QR descriptor")
        }
        precondition(raw.data == input)
        precondition(data["format"] as? Int == 256)
        precondition(Set(data.keys) == ["corners", "size", "format", "rawBytes"])
        let ordinary = code.liveMap(imageWidth: 360, imageHeight: 360, scanWindow: nil, binary: false)!
        precondition(Set(ordinary.keys).isSuperset(of: ["rawValue", "displayValue", "rawPayloadData", "type"]))
        print("Vision binary QR smoke test passed")
    }
    #endif
}
