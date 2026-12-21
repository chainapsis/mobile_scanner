/// How the native live camera returns decoded barcodes.
enum BarcodePayloadMode {
  /// Preserve the platform's usual text, metadata and byte fields.
  standard,

  /// QR only. Deliver decoded content via Barcode.rawDecodedBytes.
  /// No text conversion or fallback to padded QR codewords.
  binary,
}
