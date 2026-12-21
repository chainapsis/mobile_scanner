import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'switch_camera_test.dart' show FakeMobileScannerPlatform;

class _Camera extends FakeMobileScannerPlatform {
  final captures = StreamController<BarcodeCapture>.broadcast();
  late StartOptions options;

  @override
  Stream<BarcodeCapture> get barcodesStream => captures.stream;

  @override
  Future<MobileScannerViewAttributes> start(StartOptions startOptions) {
    options = startOptions;
    return super.start(startOptions);
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() => captures.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Camera camera;

  setUp(() {
    final previous = MobileScannerPlatform.instance;
    camera = _Camera();
    MobileScannerPlatform.instance = camera;
    addTearDown(() => MobileScannerPlatform.instance = previous);
  });

  test('default mode preserves text and the native duplicate filter', () async {
    final controller = MobileScannerController(
      detectionSpeed: DetectionSpeed.noDuplicates,
    )..attach();
    addTearDown(controller.dispose);
    await controller.start();
    expect(camera.options.toMap(), isNot(contains('binary')));
    expect(camera.options.detectionSpeed, DetectionSpeed.noDuplicates);
    final result = controller.barcodes.first;
    camera.captures.add(
      const BarcodeCapture(barcodes: [Barcode(rawValue: 'text')]),
    );
    expect((await result).barcodes.single.rawValue, 'text');
  });

  test('binary QR mode compares owned bytes and resets on restart', () async {
    final controller = MobileScannerController(
      payloadMode: BarcodePayloadMode.binary,
      detectionSpeed: DetectionSpeed.noDuplicates,
      detectionTimeoutMs: 50,
    )..attach();
    addTearDown(controller.dispose);
    await controller.start();
    expect(camera.options.toMap(), containsPair('binary', true));
    expect(camera.options.formats, [BarcodeFormat.qrCode]);
    expect(camera.options.detectionSpeed, DetectionSpeed.normal);
    expect(camera.options.detectionTimeoutMs, 50);
    final values = <int>[];
    final sub = controller.barcodes.listen((capture) {
      final code = capture.barcodes.single;
      expect(code.rawValue, isNull);
      expect(code.displayValue, isNull);
      expect(capture.raw, isNull);
      final decoded = code.rawDecodedBytes! as DecodedBarcodeBytes;
      values.add(decoded.bytes.last);
      decoded.bytes.fillRange(0, decoded.bytes.length, 0);
    });
    addTearDown(sub.cancel);

    void send(int byte) {
      camera.captures.add(
        BarcodeCapture(
          barcodes: [
            Barcode(
              format: BarcodeFormat.qrCode,
              rawValue: 'same',
              rawDecodedBytes: DecodedBarcodeBytes(
                bytes: Uint8List.fromList([0, 128, byte]),
              ),
            ),
          ],
        ),
      );
    }

    camera.captures.add(
      BarcodeCapture(
        barcodes: [
          const Barcode(format: BarcodeFormat.qrCode, rawValue: 'text'),
          Barcode(
            format: BarcodeFormat.qrCode,
            rawDecodedBytes: DecodedVisionBarcodeBytes(rawBytes: Uint8List(4)),
          ),
          Barcode(
            format: BarcodeFormat.qrCode,
            rawDecodedBytes: DecodedBarcodeBytes(bytes: Uint8List(0)),
          ),
          Barcode(rawDecodedBytes: DecodedBarcodeBytes(bytes: Uint8List(3))),
        ],
      ),
    );
    [255, 255, 0, 255].forEach(send);
    await pumpEventQueue();
    expect(values, [255, 0, 255]);
    await controller.stop();
    await controller.start();
    send(255);
    await pumpEventQueue();
    expect(values, [255, 0, 255, 255]);
  });
}
