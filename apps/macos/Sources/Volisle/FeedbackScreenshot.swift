import Foundation
import ImageIO
import UniformTypeIdentifiers

enum FeedbackScreenshot {
    enum Failure: Error { case invalid, tooLarge }

    private static let maxInputBytes = 32 * 1024 * 1024
    private static let maxOutputBytes = 1024 * 1024

    static func prepare(from url: URL) throws -> Data {
        let data = try readFile(url)
        let formats = [UTType.png.identifier, UTType.jpeg.identifier, UTType.heic.identifier]
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source) as String?, formats.contains(type),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0 else { throw Failure.invalid }
        guard max(width, height) <= 16_384, width * height <= 48_000_000 else { throw Failure.tooLarge }
        // ImageIO can report a complete frame for truncated JPEGs and PNGs.
        if type == UTType.jpeg.identifier, !data.suffix(2).elementsEqual([0xff, 0xd9]) { throw Failure.invalid }
        if type == UTType.png.identifier, !data.suffix(8).elementsEqual([0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82]) {
            throw Failure.invalid
        }

        let thumbnail: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(2560, max(width, height)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw Failure.invalid }

        // Preserve text at the original resolution when possible. Always resize
        // from the decoded pixels, never from an earlier JPEG attempt.
        var edge = min(2560, max(image.width, image.height))
        while edge > 0 {
            if let data = try encode(image, edge: edge) { return data }
            edge = edge * 4 / 5
        }
        throw Failure.tooLarge
    }

    private static func readFile(_ url: URL) throws -> Data {
        guard url.isFileURL, (url.host() ?? "").isEmpty else { throw Failure.invalid }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .volumeIsLocalKey, .fileSizeKey]),
              values.isRegularFile == true, values.volumeIsLocal == true,
              let size = values.fileSize, size > 0 else { throw Failure.invalid }
        guard size <= maxInputBytes else { throw Failure.tooLarge }
        // Bound the read even if the file grows after the resource lookup.
        guard let file = try? FileHandle(forReadingFrom: url) else { throw Failure.invalid }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: size + 1), data.count == size else { throw Failure.invalid }
        return data
    }

    private static func encode(_ image: CGImage, edge: Int) throws -> Data? {
        let longest = max(image.width, image.height)
        let width = max(1, image.width * edge / longest)
        let height = max(1, image.height * edge / longest)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        // A fresh sRGB bitmap drops the source profile, EXIF, GPS, and any
        // embedded thumbnails. Composite transparent areas onto white.
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw Failure.invalid }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        guard let flattened = context.makeImage() else { throw Failure.invalid }
        for quality in [0.9, 0.8, 0.7] {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw Failure.invalid }
            CGImageDestinationAddImage(destination, flattened, [
                kCGImageDestinationLossyCompressionQuality: quality
            ] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw Failure.invalid }
            if data.length <= maxOutputBytes { return data as Data }
        }
        return nil
    }
}
