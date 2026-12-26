import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO

public enum QrImage {
    private static let maximumPixels = 4096

    public static func payloads(in data: Data) -> [String] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maximumPixels
              ] as CFDictionary)
        else { return [] }
        return payloads(in: image)
    }

    static func payloads(in image: CGImage) -> [String] {
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let features = detector?.features(in: CIImage(cgImage: image)) ?? []
        return features.compactMap { ($0 as? CIQRCodeFeature)?.messageString }.filter { !$0.isEmpty }
    }

    public static func encode(_ text: String, moduleSize: Int = 8) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = text.utf8.count > 1200 ? "L" : "M"
        guard let code = filter.outputImage else { return nil }
        let quiet: CGFloat = 4
        let framed = code.composited(over: CIImage(color: .white).cropped(to: code.extent.insetBy(dx: -quiet, dy: -quiet)))
        let scaled = framed.samplingNearest().transformed(by: CGAffineTransform(scaleX: CGFloat(moduleSize), y: CGFloat(moduleSize)))
        return CIContext(options: [.useSoftwareRenderer: true]).createCGImage(scaled, from: scaled.extent)
    }
}
