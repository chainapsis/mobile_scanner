#ifndef MOBILE_SCANNER_QR_PAYLOAD_H_
#define MOBILE_SCANNER_QR_PAYLOAD_H_

#include <Barcode.h>
#include <ImageView.h>
#include <ReadBarcode.h>
#include <ReaderOptions.h>

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace mobile_scanner {

// Live desktop camera results. Populate only the requested representation.
// ZXing bytes() is the decoded content, unlike text() or padded QR codewords.
struct QrPayload {
  std::string text;
  std::vector<uint8_t> bytes;
};

inline std::optional<QrPayload> ReadQrFromImage(
    const ZXing::ImageView& image,
    const ZXing::ReaderOptions& options,
    bool binary) {
  for (const auto& barcode : ZXing::ReadBarcodes(image, options)) {
    if (!barcode.isValid()) {
      continue;
    }
    if (binary) {
      const auto& bytes = barcode.bytes();
      if (!bytes.empty()) {
        return QrPayload{{}, {bytes.begin(), bytes.end()}};
      }
    } else {
      return QrPayload{barcode.text(), {}};
    }
  }
  return std::nullopt;
}

}  // namespace mobile_scanner

#endif  // MOBILE_SCANNER_QR_PAYLOAD_H_
