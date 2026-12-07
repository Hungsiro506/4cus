import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/** Renders a text payload as a QR code. */
struct QRCodeView: View {
    var payload: String

    var body: some View {
        if let image = Self.image(for: payload) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .frame(width: 200, height: 200)
        }
    }

    /** Builds a crisp bitmap of the code, or nil when the payload cannot be encoded. */
    static func image(for payload: String, scale: CGFloat = 8) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
