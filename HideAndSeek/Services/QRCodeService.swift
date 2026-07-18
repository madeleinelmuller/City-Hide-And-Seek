import UIKit
import CoreImage.CIFilterBuiltins

/// Stateless QR code generator. Cheap enough to call per render for
/// typical share-code payloads.
enum QRCodeService {
    private static let context = CIContext()

    /// Generate a crisp, scaled QR code `UIImage` for the given string.
    /// Returns nil only if CI fails to produce an image (shouldn't happen
    /// for non-empty input).
    static func image(from string: String, scale: CGFloat = 12) -> UIImage? {
        guard !string.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: .init(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
