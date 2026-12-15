import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Volisle

private func screenshot(_ type: UTType, width: Int = 128, height: Int = 64, frames: Int = 1,
                        metadata: [CFString: Any] = [:], noise: Bool = false) throws -> Data {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    if noise {
        // Deterministic, hard-to-compress RGB pixels exercise the byte budget.
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt32.self)
        var state: UInt32 = 42
        for row in 0..<height {
            for column in 0..<width {
                state = state &* 1_664_525 &+ 1_013_904_223
                pixels[row * context.bytesPerRow / 4 + column] = (state | 0xff).bigEndian
            }
        }
    } else {
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    }
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, frames, nil))
    if frames > 1 {
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]
        ] as CFDictionary)
    }
    for _ in 0..<frames {
        CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
    }
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
}

private func prepareScreenshot(_ input: Data) throws -> Data {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("private-\(UUID()).png")
    try input.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    return try FeedbackScreenshot.prepare(from: url)
}

private func decodedScreenshot(_ data: Data) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
    #expect(CGImageSourceGetCount(source) == 1)
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
}

private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
    let sample = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    return [bytes[0], bytes[1], bytes[2]]
}

@Test(arguments: [UTType.jpeg, .heic])
func screenshotAppliesOrientationAndStripsMetadata(_ type: UTType) throws {
    let input = try screenshot(type, metadata: [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:15 12:30:00"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "private-camera",
                                        kCGImagePropertyTIFFImageDescription: "~/Documents/test.png"],
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 31.1, kCGImagePropertyGPSLatitudeRef: "N",
                                       kCGImagePropertyGPSLongitude: 121.1, kCGImagePropertyGPSLongitudeRef: "E"] as [CFString: Any]
    ])
    let source = try #require(CGImageSourceCreateWithData(input as CFData, nil))
    let original = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    try #require(original[kCGImagePropertyGPSDictionary] != nil)
    let exif = original[kCGImagePropertyExifDictionary] as? [CFString: Any]
    try #require(exif?[kCGImagePropertyExifDateTimeOriginal] != nil)
    try #require(input.range(of: Data("private-camera".utf8)) != nil)
    try #require(input.range(of: Data("private-name".utf8)) != nil)

    let data = try prepareScreenshot(input)
    let image = try decodedScreenshot(data)
    #expect(image.width == 64 && image.height == 128)
    let top = try pixel(image, x: 32, y: 16)
    #expect(top[0] > 220 && top[1] < 30 && top[2] < 30)
    let output = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(output, 0, nil) as? [CFString: Any])
    #expect(properties[kCGImagePropertyGPSDictionary] == nil)
    // ImageIO can generate a new EXIF dictionary containing sRGB and dimensions.
    let outputExif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
    #expect(outputExif?[kCGImagePropertyExifDateTimeOriginal] == nil)
    #expect(properties[kCGImagePropertyOrientation] == nil)
    #expect(data.range(of: Data("private-camera".utf8)) == nil)
    #expect(data.range(of: Data("private-name".utf8)) == nil)
}

@Test func screenshotFlattensTransparencyAndPreservesAspectRatio() throws {
    let data = try prepareScreenshot(screenshot(.png, width: 3200, height: 1600))
    let image = try decodedScreenshot(data)
    #expect(image.width == 2560 && image.height == 1280)
    let white = try pixel(image, x: 2000, y: 640)
    #expect(white.allSatisfy { $0 > 245 })
}

@Test func screenshotFitsNoisyImageIntoByteBudget() throws {
    let input = try screenshot(.png, width: 2048, height: 1536, noise: true)
    let data = try prepareScreenshot(input)
    #expect(data.count <= 1024 * 1024)
    let image = try decodedScreenshot(data)
    #expect(image.width >= 1024 && image.width <= 2048)
}

@Test func screenshotRejectsUnsupportedFilesAndAnimation() throws {
    let animated = try screenshot(.png, frames: 2, metadata: [
        kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.3]
    ])
    let source = try #require(CGImageSourceCreateWithData(animated as CFData, nil))
    try #require(CGImageSourceGetCount(source) == 2)
    for input in [Data(), Data("private-data".utf8), try screenshot(.tiff), animated,
                  try screenshot(.jpeg).dropLast(2), try screenshot(.png).dropLast(8)] {
        #expect(throws: FeedbackScreenshot.Failure.invalid) { try prepareScreenshot(input) }
    }
    for url in [URL(string: "https://example.com/private.png")!, URL(string: "file://example.com/private.png")!,
                FileManager.default.temporaryDirectory, FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)] {
        #expect(throws: FeedbackScreenshot.Failure.invalid) { try FeedbackScreenshot.prepare(from: url) }
    }
}

@Test func screenshotRejectsOversizedFilesAndDimensionsBeforeDecode() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data().write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let file = try FileHandle(forWritingTo: url)
    try file.truncate(atOffset: 32 * 1024 * 1024 + 1)
    try file.close()
    #expect(throws: FeedbackScreenshot.Failure.tooLarge) { try FeedbackScreenshot.prepare(from: url) }

    // Change only the JPEG frame header. No huge bitmap allocation is needed.
    var input = try screenshot(.jpeg)
    let frame = try #require(input.range(of: Data([0xff, 0xc0])))
    let start = frame.lowerBound + 5
    for dimensions: [UInt8] in [[0x20, 0, 0x20, 0], [0, 8, 0x40, 1]] {
        input.replaceSubrange(start..<(start + 4), with: dimensions)
        #expect(throws: FeedbackScreenshot.Failure.tooLarge) { try prepareScreenshot(input) }
    }
}
