import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// A photo that T3 has, as the companion gives it and wants it back.
struct PhotoAttachment: Codable, Equatable {
    let type: String
    let id: String
    let name: String
    let mimeType: String
    let sizeBytes: Int
}

enum PhotoError: Error {
    case unreadable
}

/// A photo the user adds to a message. It leaves as soon as it is chosen, so that the message
/// itself has little to carry.
@MainActor
@Observable
final class Photo: Identifiable {
    enum State {
        case leaving
        /// The companion does not answer: it tries again by itself.
        case waiting(Error)
        case arrived(PhotoAttachment)
        case refused(Error)
    }

    let id = UUID()
    private(set) var state = State.leaving
    /// How much of it has left, from 0 to 1.
    private(set) var sent = 0.0

    private var arrivedAt = Date.distantPast
    private var upload: Task<Void, Never>?
    /// One of the library can come from iCloud first.
    private let reading: Task<Data?, Never>
    private let client: CompanionClient
    private let sleep: (TimeInterval) async -> Void

    init(read: @escaping () async -> Data?, client: CompanionClient, sleep: @escaping (TimeInterval) async -> Void) {
        reading = Task {
            guard let data = await read() else { return nil }
            return await photoJPEG(from: data)
        }
        self.client = client
        self.sleep = sleep
        leave()
    }

    /// Nil when it could not be read.
    var jpeg: Data? {
        get async { await reading.value }
    }

    private func leave() {
        (state, sent) = (.leaving, 0)
        upload = Task {
            guard let jpeg = await jpeg else {
                state = .refused(PhotoError.unreadable)
                return
            }
            var delay = 1.0
            while !Task.isCancelled {
                do {
                    let attachment = try await client.upload(jpeg, name: "photo.jpg") { sent in
                        Task { @MainActor in
                            self.sent = sent
                            if case .waiting = self.state { self.state = .leaving }
                        }
                    }
                    (state, arrivedAt) = (.arrived(attachment), Date())
                    return
                } catch {
                    guard canWorkLater(error) else {
                        state = .refused(error)
                        return
                    }
                    state = .waiting(error)
                }
                await sleep(delay)
                delay = min(delay * 2, 4)
            }
        }
    }

    var hasArrived: Bool {
        if case .arrived = state { true } else { false }
    }

    /// Waits until T3 has it, while the companion answers.
    var attachment: PhotoAttachment {
        get async throws {
            // T3 deletes a photo that no message has after a day.
            if hasArrived, arrivedAt.timeIntervalSinceNow < -20 * 3600 { leave() }
            for await state in Observations({ self.state }) {
                switch state {
                case .leaving: continue
                case let .waiting(error), let .refused(error): throw error
                case let .arrived(attachment): return attachment
                }
            }
            throw CancellationError()
        }
    }

    /// The user took it out of the message.
    func discard() {
        upload?.cancel()
        if case let .arrived(attachment) = state { Task { try? await client.deleteUpload(attachment.id) } }
    }
}

extension Photo: Hashable {
    nonisolated static func == (one: Photo, other: Photo) -> Bool { one === other }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

extension [Photo] {
    @MainActor var attachments: [PhotoAttachment] {
        get async throws {
            var attachments: [PhotoAttachment] = []
            for photo in self { attachments.append(try await photo.attachment) }
            return attachments
        }
    }
}

/// The photo as it goes to T3: upright, no larger than an agent sees, and without its place and date.
/// Nil when it is not a picture.
func photoJPEG(from data: Data) async -> Data? {
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 2048,
    ]
    let jpeg = NSMutableData()
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
          let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, [
        kCGImageDestinationLossyCompressionQuality: 0.8,
        // Under what is transparent.
        kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1),
    ] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return jpeg as Data
}
