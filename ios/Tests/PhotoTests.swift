// What becomes of a picture before it goes to T3.

import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import T3Voice

final class PhotoTests: XCTestCase {
    private func open(_ jpeg: Data?) throws -> (image: CGImage, properties: NSDictionary) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(XCTUnwrap(jpeg) as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
        return try (
            XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)),
            XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil))
        )
    }

    func testAPhotoGoesUprightSmallerAndWithoutItsPlaceAndDate() async throws {
        let taken = try picture(width: 4000, height: 3000, properties: [
            // Held upright: the sensor lies on its side.
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 46.5, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:30 10:00:00"],
        ])

        let (image, properties) = try open(await photoJPEG(from: taken))

        XCTAssertEqual([image.width, image.height], [1536, 2048])
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        XCTAssertNil((properties[kCGImagePropertyExifDictionary] as? NSDictionary)?[kCGImagePropertyExifDateTimeOriginal])
        XCTAssertEqual(properties[kCGImagePropertyOrientation] as? Int ?? 1, 1)
    }

    func testWhatIsTransparentBecomesWhite() async throws {
        let (image, _) = try open(await photoJPEG(from: picture(width: 8, height: 8, color: nil)))

        XCTAssertGreaterThan(try XCTUnwrap(image.dataProvider?.data as Data?)[0], 250)
    }

    func testAFileThatIsNoPictureGivesNothing() async {
        let photo = await photoJPEG(from: Data("Bonjour".utf8))
        XCTAssertNil(photo)
    }
}

/// A picture of one color, or transparent.
func picture(width: Int, height: Int, color: CGColor? = CGColor(red: 1, green: 0, blue: 0, alpha: 1), properties: NSDictionary = [:]) throws -> Data {
    let context = try XCTUnwrap(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    if let color {
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    let data = NSMutableData()
    let type = color == nil ? UTType.png : .jpeg
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), properties)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return data as Data
}
