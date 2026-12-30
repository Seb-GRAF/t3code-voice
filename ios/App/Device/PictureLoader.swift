import ImageIO
import UIKit

/// Loads the pictures of the threads. They can show anything of the user's work: they stay in
/// this app's own cache folder, and "Oublier" deletes them.
@MainActor
final class PictureLoader {
    private let client: CompanionClient
    private let decoded = NSCache<NSString, UIImage>()
    private static let files = URLCache(memoryCapacity: 0, diskCapacity: 200_000_000, directory: .cachesDirectory.appending(path: "Pictures"))
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = files
        return URLSession(configuration: configuration)
    }()

    init(client: CompanionClient) {
        self.client = client
        decoded.totalCostLimit = 120_000_000
    }

    /// The picture, no larger than the pixels given: a screenshot of a big screen would fill the
    /// memory of a long conversation. Nil when it cannot be read.
    func picture(_ source: PictureSource, maxPixels: CGFloat) async -> UIImage? {
        if let picture = ready(source, maxPixels: maxPixels) { return picture }
        guard let data = await data(of: source), let picture = await Self.decode(data, maxPixels: maxPixels) else { return nil }
        decoded.setObject(picture, forKey: key(source, maxPixels), cost: Int(picture.size.width * picture.size.height * 4))
        return picture
    }

    /// The picture, when it was shown a short while ago.
    func ready(_ source: PictureSource, maxPixels: CGFloat) -> UIImage? {
        decoded.object(forKey: key(source, maxPixels))
    }

    private func key(_ source: PictureSource, _ maxPixels: CGFloat) -> NSString {
        let name = if case let .photo(photo) = source { photo.id.uuidString } else { "\(source)" }
        return "\(name) \(Int(maxPixels))" as NSString
    }

    private func data(of source: PictureSource) async -> Data? {
        if case let .photo(photo) = source { return await photo.jpeg }
        guard let connection = try? client.storedConnection(), let request = try? client.request(for: source),
              let (data, response) = try? await Self.session.data(for: request),
              let answer = response as? HTTPURLResponse, answer.statusCode == 200
        else { return nil }
        if source.isPrivate, let token = answer.value(forHTTPHeaderField: "t3voice-token") {
            try? client.storeNewToken(["t3voice-token": token], of: connection)
        }
        return data
    }

    func forget() {
        decoded.removeAllObjects()
        Self.files.removeAllCachedResponses()
    }

    private nonisolated static func decode(_ data: Data, maxPixels: CGFloat) async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }
}

private extension PictureSource {
    /// On the Mac, behind the companion's token.
    var isPrivate: Bool {
        if case .web = self { return false }
        return true
    }
}
