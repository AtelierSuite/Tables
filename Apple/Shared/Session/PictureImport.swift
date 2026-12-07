import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns a picked image into one a workbook can keep.
enum PictureImport {
    struct Picture {
        var data: Data
        var fileExtension: String
        /// In points, upright.
        var size: CGSize
    }

    private static let largestSide = 2400

    static func prepare(_ data: Data) -> Picture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        let kept: String? = type == .png ? "png" : type == .jpeg ? "jpeg" : type == .gif ? "gif" : nil
        if let kept, orientation == 1, max(width, height) <= largestSide {
            return Picture(data: data, fileExtension: kept, size: CGSize(width: width, height: height))
        }
        // Anything else is redrawn upright as a PNG or JPEG, which every reader shows.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(largestSide, max(width, height)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, (opaque ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Picture(
            data: output as Data, fileExtension: opaque ? "jpeg" : "png",
            size: CGSize(width: image.width, height: image.height))
    }
}
